-- Правила доступа. Всё, что не разрешено здесь явно, запрещено.

-- ---------------------------------------------------------------- помощники для правил
-- Лежат в private, поэтому вызвать их запросом к API нельзя.

create function private.has_blocked(p_who uuid, p_whom uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.blocks where blocker_id = p_who and blocked_id = p_whom)
$$;

create function private.blocked_between(p_a uuid, p_b uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.has_blocked(p_a, p_b) or private.has_blocked(p_b, p_a)
$$;

create function private.is_follower(p_follower uuid, p_followee uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.follows where follower_id = p_follower and followee_id = p_followee)
$$;

create function private.is_moderator(p_user uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.moderators where user_id = p_user)
$$;

create function private.can_see_video(p_user uuid, p_video uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.videos v
    where v.id = p_video and (v.author_id = p_user or not private.blocked_between(v.author_id, p_user))
  )
$$;

create function private.is_chat_member(p_user uuid, p_chat uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.chats where id = p_chat and p_user in (user_low, user_high))
$$;

create function private.chat_peer(p_user uuid, p_chat uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select case p_user when user_low then user_high when user_high then user_low end
  from public.chats where id = p_chat
$$;

create function private.can_write_chat(p_user uuid, p_chat uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_chat_member(p_user, p_chat)
     and not private.blocked_between(p_user, private.chat_peer(p_user, p_chat))
$$;

-- ---------------------------------------------------------------- исходное состояние: закрыто

revoke all on all tables in schema public from public, anon, authenticated, service_role;
revoke all on all tables in schema private from public, anon, authenticated, service_role;
revoke execute on all functions in schema private from public, anon, authenticated, service_role;

alter default privileges in schema public revoke all on tables from anon, authenticated, service_role;
alter default privileges in schema public revoke all on sequences from anon, authenticated, service_role;
alter default privileges in schema public revoke execute on functions from anon, authenticated, service_role;
alter default privileges revoke execute on functions from public;

grant usage on schema private to authenticated;
grant execute on function
  private.has_blocked(uuid, uuid), private.blocked_between(uuid, uuid), private.is_follower(uuid, uuid),
  private.is_moderator(uuid), private.can_see_video(uuid, uuid), private.is_chat_member(uuid, uuid),
  private.chat_peer(uuid, uuid), private.can_write_chat(uuid, uuid)
to authenticated;

alter table public.profiles         enable row level security;
alter table public.follows          enable row level security;
alter table public.blocks           enable row level security;
alter table public.privacy_settings enable row level security;
alter table public.videos           enable row level security;
alter table public.video_likes      enable row level security;
alter table public.comments         enable row level security;
alter table public.stories          enable row level security;
alter table public.story_views      enable row level security;
alter table public.profile_views    enable row level security;
alter table public.chats            enable row level security;
alter table public.messages         enable row level security;
alter table public.reports          enable row level security;

alter table private.moderators        enable row level security;
alter table private.invites           enable row level security;
alter table private.password_resets   enable row level security;
alter table private.presence          enable row level security;
alter table private.chat_reads        enable row level security;
alter table private.storage_settings  enable row level security;
alter table private.storage_overrides enable row level security;
alter table private.media_files       enable row level security;

-- ---------------------------------------------------------------- profiles
grant select on public.profiles to authenticated;
grant update (username, display_name, bio) on public.profiles to authenticated;

-- Тот, кто заблокировал, видит карточку заблокированного: иначе его не разблокировать.
create policy "profiles: видны всем, кроме заблокированных" on public.profiles
  for select to authenticated using (not private.has_blocked(id, (select auth.uid())));
create policy "profiles: правлю свой" on public.profiles
  for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));

-- ---------------------------------------------------------------- follows
grant select, delete on public.follows to authenticated;
grant insert (follower_id, followee_id) on public.follows to authenticated;

create policy "follows: видны всем, кроме заблокированных" on public.follows
  for select to authenticated using (
    not private.blocked_between(follower_id, (select auth.uid()))
    and not private.blocked_between(followee_id, (select auth.uid()))
  );
create policy "follows: подписываюсь сам" on public.follows
  for insert to authenticated with check (
    follower_id = (select auth.uid()) and not private.blocked_between(follower_id, followee_id)
  );
create policy "follows: отписываюсь или убираю подписчика" on public.follows
  for delete to authenticated using ((select auth.uid()) in (follower_id, followee_id));

-- ---------------------------------------------------------------- blocks
grant select, delete on public.blocks to authenticated;
grant insert (blocker_id, blocked_id) on public.blocks to authenticated;

create policy "blocks: только свои" on public.blocks
  for select to authenticated using (blocker_id = (select auth.uid()));
create policy "blocks: блокирую сам" on public.blocks
  for insert to authenticated with check (blocker_id = (select auth.uid()));
create policy "blocks: снимаю сам" on public.blocks
  for delete to authenticated using (blocker_id = (select auth.uid()));

-- ---------------------------------------------------------------- privacy_settings
grant select on public.privacy_settings to authenticated;
grant update (ghost_all, hide_story_views, hide_profile_views, hide_online, hide_typing, hide_read)
  on public.privacy_settings to authenticated;

create policy "privacy: только свои" on public.privacy_settings
  for select to authenticated using (user_id = (select auth.uid()));
create policy "privacy: меняю свои" on public.privacy_settings
  for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

-- ---------------------------------------------------------------- videos
-- Публикация только через publish_video: он проверяет, что файл загружен и принадлежит автору.
grant select, delete on public.videos to authenticated;
grant update (caption, allow_download) on public.videos to authenticated;

create policy "videos: видны всем, кроме заблокированных" on public.videos
  for select to authenticated using (
    author_id = (select auth.uid()) or not private.blocked_between(author_id, (select auth.uid()))
  );
create policy "videos: правлю свои" on public.videos
  for update to authenticated using (author_id = (select auth.uid())) with check (author_id = (select auth.uid()));
create policy "videos: удаляет автор или модератор" on public.videos
  for delete to authenticated using (
    author_id = (select auth.uid()) or private.is_moderator((select auth.uid()))
  );

-- ---------------------------------------------------------------- video_likes
grant select, delete on public.video_likes to authenticated;
grant insert (video_id, user_id) on public.video_likes to authenticated;

create policy "likes: вижу свои" on public.video_likes
  for select to authenticated using (user_id = (select auth.uid()));
create policy "likes: ставлю на видимое видео" on public.video_likes
  for insert to authenticated with check (
    user_id = (select auth.uid()) and private.can_see_video((select auth.uid()), video_id)
  );
create policy "likes: снимаю свои" on public.video_likes
  for delete to authenticated using (user_id = (select auth.uid()));

-- ---------------------------------------------------------------- comments
grant select, delete on public.comments to authenticated;
grant insert (id, video_id, author_id, parent_id, body) on public.comments to authenticated;

create policy "comments: видны тем, кому видно видео" on public.comments
  for select to authenticated using (
    private.can_see_video((select auth.uid()), video_id)
    and not private.blocked_between(author_id, (select auth.uid()))
  );
create policy "comments: пишу под видимым видео" on public.comments
  for insert to authenticated with check (
    author_id = (select auth.uid()) and private.can_see_video((select auth.uid()), video_id)
  );
create policy "comments: удаляет автор, хозяин видео или модератор" on public.comments
  for delete to authenticated using (
    author_id = (select auth.uid())
    or exists (select 1 from public.videos v where v.id = video_id and v.author_id = (select auth.uid()))
    or private.is_moderator((select auth.uid()))
  );

-- ---------------------------------------------------------------- stories
-- Строка говорит лишь о том, что история есть. Сам файл выдаёт srv_story_file.
grant select, delete on public.stories to authenticated;

create policy "stories: автору и подписчикам, пока не истекла" on public.stories
  for select to authenticated using (
    expires_at > now() and (
      author_id = (select auth.uid())
      or (private.is_follower((select auth.uid()), author_id)
          and not private.blocked_between(author_id, (select auth.uid())))
    )
  );
create policy "stories: удаляет автор или модератор" on public.stories
  for delete to authenticated using (
    author_id = (select auth.uid()) or private.is_moderator((select auth.uid()))
  );

-- ---------------------------------------------------------------- просмотры: пишет только сервер
grant select on public.story_views to authenticated;
create policy "story_views: видит автор истории" on public.story_views
  for select to authenticated using (
    exists (select 1 from public.stories s where s.id = story_id and s.author_id = (select auth.uid()))
  );

grant select on public.profile_views to authenticated;
create policy "profile_views: видит хозяин профиля" on public.profile_views
  for select to authenticated using (profile_id = (select auth.uid()));

-- ---------------------------------------------------------------- chats, messages
grant select on public.chats to authenticated;
create policy "chats: только участники" on public.chats
  for select to authenticated using ((select auth.uid()) in (user_low, user_high));

grant select, delete on public.messages to authenticated;
grant insert (id, chat_id, author_id, body, video_id) on public.messages to authenticated;

create policy "messages: читают участники" on public.messages
  for select to authenticated using (private.is_chat_member((select auth.uid()), chat_id));
create policy "messages: пишет участник, если нет блокировки" on public.messages
  for insert to authenticated with check (
    author_id = (select auth.uid())
    and private.can_write_chat((select auth.uid()), chat_id)
    and (btrim(body) <> '' or video_id is not null)
    and (video_id is null or private.can_see_video((select auth.uid()), video_id))
  );
create policy "messages: удаляю свои" on public.messages
  for delete to authenticated using (author_id = (select auth.uid()));

-- ---------------------------------------------------------------- reports
grant select on public.reports to authenticated;
grant insert (reporter_id, target_kind, target_id, reason, details) on public.reports to authenticated;
grant update (status) on public.reports to authenticated;

create policy "reports: видит автор жалобы и модератор" on public.reports
  for select to authenticated using (
    reporter_id = (select auth.uid()) or private.is_moderator((select auth.uid()))
  );
create policy "reports: подаю от своего имени" on public.reports
  for insert to authenticated with check (reporter_id = (select auth.uid()));
create policy "reports: решает модератор" on public.reports
  for update to authenticated using (private.is_moderator((select auth.uid())))
  with check (private.is_moderator((select auth.uid())));
