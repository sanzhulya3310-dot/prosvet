-- Таблицы. Правила доступа лежат в следующей миграции, проверки сервера в третьей.
--
-- public  : то, что видит приложение (через RLS).
-- private : то, чего приложение не видит никогда: пути к файлам, коды, прочтения, время входа.

create extension if not exists pgcrypto with schema extensions;

create schema private;
revoke all on schema private from public;

-- ---------------------------------------------------------------- люди

create table public.profiles (
  id           uuid primary key references auth.users (id) on delete cascade,
  username     text not null unique check (username ~ '^[a-z0-9_.]{3,24}$'),
  display_name text not null default '' check (char_length(display_name) <= 40),
  bio          text not null default '' check (char_length(bio) <= 300),
  created_at   timestamptz not null default now()
);

create table public.follows (
  follower_id uuid not null references public.profiles (id) on delete cascade,
  followee_id uuid not null references public.profiles (id) on delete cascade,
  created_at  timestamptz not null default now(),
  primary key (follower_id, followee_id),
  check (follower_id <> followee_id)
);
create index follows_followee_idx on public.follows (followee_id);

create table public.blocks (
  blocker_id uuid not null references public.profiles (id) on delete cascade,
  blocked_id uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  check (blocker_id <> blocked_id)
);
create index blocks_blocked_idx on public.blocks (blocked_id);

-- Режим призрака: общий переключатель и по одному на каждый вид следов.
create table public.privacy_settings (
  user_id            uuid primary key references public.profiles (id) on delete cascade,
  ghost_all          boolean not null default false,
  hide_story_views   boolean not null default false,
  hide_profile_views boolean not null default false,
  hide_online        boolean not null default false,
  hide_typing        boolean not null default false,
  hide_read          boolean not null default false
);

-- ---------------------------------------------------------------- видео

create table public.videos (
  id             uuid primary key default gen_random_uuid(),
  author_id      uuid not null references public.profiles (id) on delete cascade,
  caption        text not null default '' check (char_length(caption) <= 500),
  duration_ms    integer not null check (duration_ms between 1 and 600000),
  allow_download boolean not null default false,
  like_count     integer not null default 0,
  comment_count  integer not null default 0,
  created_at     timestamptz not null default now()
);
create index videos_feed_idx on public.videos (created_at desc, id);
create index videos_author_idx on public.videos (author_id, created_at desc);

create table public.video_likes (
  video_id   uuid not null references public.videos (id) on delete cascade,
  user_id    uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (video_id, user_id)
);
create index video_likes_user_idx on public.video_likes (user_id);

create table public.comments (
  id         uuid primary key default gen_random_uuid(),
  video_id   uuid not null references public.videos (id) on delete cascade,
  author_id  uuid not null references public.profiles (id) on delete cascade,
  parent_id  uuid,
  body       text not null check (char_length(btrim(body)) between 1 and 1000),
  created_at timestamptz not null default now(),
  unique (id, video_id),
  -- Ответ всегда под тем же видео, что и исходный комментарий.
  foreign key (parent_id, video_id) references public.comments (id, video_id) on delete cascade
);
create index comments_video_idx on public.comments (video_id, created_at);
create index comments_parent_idx on public.comments (parent_id);
create index comments_author_idx on public.comments (author_id);

-- ---------------------------------------------------------------- истории и просмотры

create table public.stories (
  id             uuid primary key default gen_random_uuid(),
  author_id      uuid not null references public.profiles (id) on delete cascade,
  allow_download boolean not null default false,
  created_at     timestamptz not null default now(),
  expires_at     timestamptz not null default now() + interval '24 hours'
);
create index stories_author_idx on public.stories (author_id, expires_at);
create index stories_expires_idx on public.stories (expires_at);

create table public.story_views (
  story_id  uuid not null references public.stories (id) on delete cascade,
  viewer_id uuid not null references public.profiles (id) on delete cascade,
  viewed_at timestamptz not null default now(),
  primary key (story_id, viewer_id)
);
create index story_views_viewer_idx on public.story_views (viewer_id);

create table public.profile_views (
  profile_id uuid not null references public.profiles (id) on delete cascade,
  viewer_id  uuid not null references public.profiles (id) on delete cascade,
  viewed_at  timestamptz not null default now(),
  primary key (profile_id, viewer_id),
  check (profile_id <> viewer_id)
);
create index profile_views_viewer_idx on public.profile_views (viewer_id);

-- ---------------------------------------------------------------- чаты

-- Личный чат на двоих. Порядок участников фиксирован, поэтому второй такой же чат не создать.
create table public.chats (
  id         uuid primary key default gen_random_uuid(),
  user_low   uuid not null references public.profiles (id) on delete cascade,
  user_high  uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (user_low, user_high),
  check (user_low < user_high)
);
create index chats_user_high_idx on public.chats (user_high);

create table public.messages (
  id         uuid primary key default gen_random_uuid(),
  chat_id    uuid not null references public.chats (id) on delete cascade,
  author_id  uuid not null references public.profiles (id) on delete cascade,
  body       text not null default '' check (char_length(body) <= 4000),
  video_id   uuid references public.videos (id) on delete set null,
  created_at timestamptz not null default now()
);
create index messages_chat_idx on public.messages (chat_id, created_at desc);
create index messages_author_idx on public.messages (author_id);
create index messages_video_idx on public.messages (video_id);

-- ---------------------------------------------------------------- жалобы

create table public.reports (
  id          uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references public.profiles (id) on delete cascade,
  target_kind text not null check (target_kind in ('profile', 'video', 'comment', 'story', 'message')),
  target_id   uuid not null,
  reason      text not null check (reason in ('spam', 'abuse', 'violence', 'sexual', 'illegal', 'other')),
  details     text not null default '' check (char_length(details) <= 1000),
  status      text not null default 'open' check (status in ('open', 'accepted', 'rejected')),
  created_at  timestamptz not null default now(),
  unique (reporter_id, target_kind, target_id)
);
create index reports_status_idx on public.reports (status, created_at);

-- ================================================================ private

create table private.moderators (
  user_id  uuid primary key references public.profiles (id) on delete cascade,
  added_at timestamptz not null default now()
);

-- Хранится только отпечаток кода. Прочитать сам код из базы нельзя.
create table private.invites (
  code_hash  bytea primary key,
  note       text not null default '',
  created_by uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  used_by    uuid,
  used_at    timestamptz
);
create index invites_created_by_idx on private.invites (created_by);

create table private.password_resets (
  code_hash  bytea primary key,
  user_id    uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  used_at    timestamptz
);
create index password_resets_user_idx on private.password_resets (user_id);

create table private.presence (
  user_id      uuid primary key references public.profiles (id) on delete cascade,
  last_seen_at timestamptz not null default now()
);

-- upto        : докуда дочитал сам, нужно для счётчика непрочитанных.
-- upto_shared : докуда дочитал и согласен показать собеседнику.
create table private.chat_reads (
  chat_id     uuid not null references public.chats (id) on delete cascade,
  user_id     uuid not null references public.profiles (id) on delete cascade,
  upto        timestamptz not null,
  upto_shared timestamptz,
  primary key (chat_id, user_id)
);
create index chat_reads_user_idx on private.chat_reads (user_id);

-- Одна строка с настройками хранилища.
create table private.storage_settings (
  only_row         boolean primary key default true check (only_row),
  total_bytes      bigint not null default 1000000000 check (total_bytes > 0),
  user_bytes       bigint not null default 100000000 check (user_bytes > 0),
  max_file_bytes   bigint not null default 50000000 check (max_file_bytes > 0),
  warn_ratio       numeric not null default 0.8 check (warn_ratio > 0 and warn_ratio <= 1)
);
insert into private.storage_settings default values;

-- Свой лимит для отдельного человека, если общий не подходит.
create table private.storage_overrides (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  bytes   bigint not null check (bytes >= 0)
);

-- Все файлы приложения. Пути есть только здесь.
-- reserved : место занято, файл загружается
-- ready    : файл на месте
-- deleting : ждёт удаления из хранилища
create table private.media_files (
  id         uuid primary key default gen_random_uuid(),
  owner_id   uuid references public.profiles (id) on delete set null,
  kind       text not null check (kind in ('feed', 'original', 'poster', 'story', 'avatar')),
  path       text not null unique,
  bytes      bigint not null check (bytes > 0),
  state      text not null default 'reserved' check (state in ('reserved', 'ready', 'deleting')),
  video_id   uuid references public.videos (id) on delete set null,
  story_id   uuid references public.stories (id) on delete set null,
  created_at timestamptz not null default now(),
  check (video_id is null or story_id is null)
);
create index media_files_owner_idx on private.media_files (owner_id);
create index media_files_state_idx on private.media_files (state, created_at);
create unique index media_files_video_kind_idx on private.media_files (video_id, kind) where video_id is not null;
create unique index media_files_story_idx on private.media_files (story_id) where story_id is not null;
