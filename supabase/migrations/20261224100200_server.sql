-- Проверки, которые делает сервер.
--
-- Функции без приставки вызывает приложение от имени вошедшего человека.
-- Функции srv_* доступны только серверному ключу (Edge Functions): они отдают пути к файлам.

-- ================================================================ одноразовые коды

-- 16 знаков по 5 бит, итого 80 случайных бит. Без похожих букв I, L, O, U.
create function private.random_code() returns text
language plpgsql volatile set search_path = '' as $$
declare
  alphabet constant text := '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  raw bytea := extensions.gen_random_bytes(16);
  code text := '';
begin
  for i in 0..15 loop
    code := code || substr(alphabet, (get_byte(raw, i) & 31) + 1, 1);
    if i in (3, 7, 11) then code := code || '-'; end if;
  end loop;
  return code;
end $$;

-- Регистр, пробелы и дефисы не важны, O читается как 0, а I и L как 1.
create function private.code_hash(p_code text) returns bytea
language sql immutable set search_path = '' as $$
  select sha256(convert_to(
    translate(regexp_replace(upper(coalesce(p_code, '')), '[^0-9A-Z]', '', 'g'), 'OIL', '011'), 'UTF8'))
$$;

-- ---------------------------------------------------------------- приглашения

create function private.new_invite(p_note text default '', p_by uuid default null) returns text
language plpgsql volatile security definer set search_path = '' as $$
declare code text := private.random_code();
begin
  insert into private.invites (code_hash, note, created_by, expires_at)
  values (private.code_hash(code), coalesce(p_note, ''), p_by, now() + interval '14 days');
  return code;
end $$;

-- Проверка стоит на самой таблице пользователей. Любой путь регистрации, в том числе прямой
-- запрос к Supabase, заканчивается вставкой сюда, поэтому обойти её нельзя.
create function private.require_invite() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update private.invites
     set used_by = new.id, used_at = now()
   where code_hash = private.code_hash(new.raw_user_meta_data ->> 'invite_code')
     and used_at is null
     and expires_at > now();
  if not found then
    raise exception 'invite_required' using errcode = 'P0001';
  end if;
  new.raw_user_meta_data := new.raw_user_meta_data - 'invite_code';
  return new;
end $$;

create trigger require_invite before insert on auth.users
  for each row execute function private.require_invite();

create function private.create_profile() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id, username)
  values (new.id, 'user_' || substr(replace(new.id::text, '-', ''), 1, 16));
  insert into public.privacy_settings (user_id) values (new.id);
  return new;
end $$;

create trigger create_profile after insert on auth.users
  for each row execute function private.create_profile();

create function public.is_moderator() returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_moderator((select auth.uid()))
$$;

create function public.create_invite(p_note text default '') returns text
language plpgsql volatile security definer set search_path = '' as $$
begin
  if not private.is_moderator(auth.uid()) then
    raise exception 'moderator_only' using errcode = '42501';
  end if;
  return private.new_invite(p_note, auth.uid());
end $$;

-- ---------------------------------------------------------------- сброс пароля без почты

-- Возвращает код на один час. Новый пароль придумывает сам друг, владелец его не узнаёт.
create function private.new_password_reset(p_username text) returns text
language plpgsql volatile security definer set search_path = '' as $$
declare
  code text := private.random_code();
  target uuid;
begin
  select id into target from public.profiles where username = lower(btrim(p_username));
  if target is null then
    raise exception 'user_not_found' using errcode = 'P0002';
  end if;
  delete from private.password_resets where user_id = target;
  insert into private.password_resets (code_hash, user_id, expires_at)
  values (private.code_hash(code), target, now() + interval '1 hour');
  return code;
end $$;

create function public.create_password_reset(p_username text) returns text
language plpgsql volatile security definer set search_path = '' as $$
begin
  if not private.is_moderator(auth.uid()) then
    raise exception 'moderator_only' using errcode = '42501';
  end if;
  return private.new_password_reset(p_username);
end $$;

create function public.srv_use_password_reset(p_code text) returns uuid
language sql volatile security definer set search_path = '' as $$
  update private.password_resets
     set used_at = now()
   where code_hash = private.code_hash(p_code) and used_at is null and expires_at > now()
  returning user_id
$$;

-- ================================================================ режим призрака

create function private.hides(p_user uuid, p_what text) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare s public.privacy_settings;
begin
  select * into s from public.privacy_settings where user_id = p_user;
  -- Настроек нет: считаем, что человек скрыт. Лишнее молчание безопаснее лишней записи.
  if not found then return true; end if;
  return s.ghost_all or case p_what
    when 'story_views'   then s.hide_story_views
    when 'profile_views' then s.hide_profile_views
    when 'online'        then s.hide_online
    when 'typing'        then s.hide_typing
    when 'read'          then s.hide_read
    else true
  end;
end $$;

-- Блокировка проверяется раньше призрака.
create function public.open_profile(p_username text)
returns table (id uuid, username text, display_name text, bio text,
               followers bigint, following bigint, followed_by_me boolean, blocked_by_me boolean)
language plpgsql volatile security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  target uuid;
begin
  select p.id into target from public.profiles p where p.username = lower(btrim(p_username));
  if me is null or target is null or private.has_blocked(target, me) then return; end if;

  if target <> me and not private.has_blocked(me, target) and not private.hides(me, 'profile_views') then
    insert into public.profile_views as v (profile_id, viewer_id) values (target, me)
    on conflict (profile_id, viewer_id) do update set viewed_at = now();
  end if;

  return query
    select p.id, p.username, p.display_name, p.bio,
           (select count(*) from public.follows f where f.followee_id = p.id),
           (select count(*) from public.follows f where f.follower_id = p.id),
           private.is_follower(me, p.id),
           private.has_blocked(me, p.id)
    from public.profiles p where p.id = target;
end $$;

-- ---------------------------------------------------------------- «в сети»

-- Пока «в сети» скрыто, время входа сюда не пишется вовсе.
create function public.touch_presence() returns void
language plpgsql volatile security definer set search_path = '' as $$
begin
  if auth.uid() is null or private.hides(auth.uid(), 'online') then return; end if;
  insert into private.presence (user_id) values (auth.uid())
  on conflict (user_id) do update set last_seen_at = now();
end $$;

-- Взаимность: пусто, если скрывает хотя бы один из двоих.
create function public.last_seen(p_user uuid) returns timestamptz
language sql stable security definer set search_path = '' as $$
  select last_seen_at from private.presence
  where user_id = p_user
    and auth.uid() is not null
    and not private.hides(auth.uid(), 'online')
    and not private.hides(p_user, 'online')
    and not private.blocked_between(auth.uid(), p_user)
$$;

-- ---------------------------------------------------------------- чаты и «прочитано»

create function public.open_chat(p_peer uuid) returns uuid
language plpgsql volatile security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  chat uuid;
begin
  if me is null or p_peer is null or p_peer = me
     or not exists (select 1 from public.profiles where id = p_peer)
     or private.blocked_between(me, p_peer) then
    raise exception 'chat_unavailable' using errcode = '42501';
  end if;
  insert into public.chats (user_low, user_high) values (least(me, p_peer), greatest(me, p_peer))
  on conflict (user_low, user_high) do nothing;
  select id into chat from public.chats
   where user_low = least(me, p_peer) and user_high = greatest(me, p_peer);
  return chat;
end $$;

create function public.mark_read(p_chat uuid, p_message uuid) returns void
language plpgsql volatile security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  seen timestamptz;
  shared timestamptz;
begin
  if me is null or not private.is_chat_member(me, p_chat) then
    raise exception 'chat_unavailable' using errcode = '42501';
  end if;
  select created_at into seen from public.messages where id = p_message and chat_id = p_chat;
  if seen is null then return; end if;
  shared := case when private.hides(me, 'read') then null else seen end;

  insert into private.chat_reads as r (chat_id, user_id, upto, upto_shared) values (p_chat, me, seen, shared)
  on conflict (chat_id, user_id) do update
    set upto = greatest(r.upto, excluded.upto),
        upto_shared = greatest(r.upto_shared, excluded.upto_shared);
end $$;

-- Взаимность: peer_upto пуст, если «прочитано» скрывает хотя бы один из двоих.
create function public.chat_state(p_chat uuid) returns table (my_upto timestamptz, peer_upto timestamptz, unread bigint)
language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  peer uuid := private.chat_peer(auth.uid(), p_chat);
begin
  if me is null or peer is null then return; end if;
  select r.upto into my_upto from private.chat_reads r where r.chat_id = p_chat and r.user_id = me;
  if not private.hides(me, 'read') and not private.hides(peer, 'read')
     and not private.blocked_between(me, peer) then
    select r.upto_shared into peer_upto from private.chat_reads r where r.chat_id = p_chat and r.user_id = peer;
  end if;
  select count(*) into unread from public.messages m
   where m.chat_id = p_chat and m.author_id = peer and m.created_at > coalesce(my_upto, '-infinity');
  return next;
end $$;

-- ================================================================ место в хранилище

create function private.user_limit(p_user uuid) returns bigint
language sql stable security definer set search_path = '' as $$
  select coalesce((select bytes from private.storage_overrides where user_id = p_user),
                  (select user_bytes from private.storage_settings))
$$;

-- Файлы в очереди на удаление ещё занимают место, поэтому тоже считаются.
create function private.used_bytes(p_user uuid default null) returns bigint
language sql stable security definer set search_path = '' as $$
  select coalesce(sum(bytes), 0)::bigint from private.media_files
  where p_user is null or owner_id = p_user
$$;

-- Общая заполненность видна только модератору.
create function public.storage_status()
returns table (used bigint, allowed bigint, warn boolean, total_used bigint, total_allowed bigint, total_warn boolean)
language plpgsql stable security definer set search_path = '' as $$
declare s private.storage_settings;
begin
  if auth.uid() is null then return; end if;
  select * into s from private.storage_settings;
  used := private.used_bytes(auth.uid());
  allowed := private.user_limit(auth.uid());
  warn := used >= allowed * s.warn_ratio;
  if private.is_moderator(auth.uid()) then
    total_used := private.used_bytes();
    total_allowed := s.total_bytes;
    total_warn := total_used >= total_allowed * s.warn_ratio;
  end if;
  return next;
end $$;

-- Имя файла случайное: ни автор, ни видео по нему не угадываются.
create function public.srv_begin_upload(p_user uuid, p_kind text, p_bytes bigint)
returns table (media_id uuid, bucket text, path text)
language plpgsql volatile security definer set search_path = '' as $$
declare s private.storage_settings;
begin
  -- Замок на строке настроек: две загрузки сразу не займут одно и то же место.
  select * into s from private.storage_settings for update;
  if p_user is null or p_bytes is null or p_bytes <= 0 or p_bytes > s.max_file_bytes then
    raise exception 'file_too_large' using errcode = 'P0001';
  end if;
  if private.used_bytes(p_user) + p_bytes > private.user_limit(p_user) then
    raise exception 'user_quota' using errcode = 'P0001';
  end if;
  if private.used_bytes() + p_bytes > s.total_bytes then
    raise exception 'storage_full' using errcode = 'P0001';
  end if;
  insert into private.media_files as m (owner_id, kind, path, bytes)
  values (p_user, p_kind, gen_random_uuid()::text, p_bytes)
  returning m.id, m.path into media_id, path;
  bucket := private.bucket_of(p_kind);
  return next;
end $$;

create function private.bucket_of(p_kind text) returns text
language sql immutable set search_path = '' as $$
  select case p_kind when 'original' then 'originals' else 'media' end
$$;

-- Размер берётся из хранилища, а не со слов телефона. Файл больше заявленного уходит на удаление.
create function public.srv_finish_upload(p_user uuid, p_media uuid) returns boolean
language plpgsql volatile security definer set search_path = '' as $$
declare
  m private.media_files;
  actual bigint;
begin
  select * into m from private.media_files
   where id = p_media and owner_id = p_user and state = 'reserved' for update;
  if not found then return false; end if;
  select (o.metadata ->> 'size')::bigint into actual from storage.objects o
   where o.bucket_id = private.bucket_of(m.kind) and o.name = m.path;
  if actual is null or actual <= 0 then return false; end if;
  if actual > m.bytes then
    update private.media_files set state = 'deleting', bytes = actual where id = m.id;
    return false;
  end if;
  update private.media_files set state = 'ready', bytes = actual where id = m.id;
  return true;
end $$;

-- ================================================================ публикация

create function private.attach(p_user uuid, p_media uuid, p_kind text, p_video uuid, p_story uuid) returns void
language plpgsql volatile security definer set search_path = '' as $$
begin
  update private.media_files set video_id = p_video, story_id = p_story
   where id = p_media and owner_id = p_user and kind = p_kind and state = 'ready'
     and video_id is null and story_id is null;
  if not found then raise exception 'media_not_ready' using errcode = 'P0001'; end if;
end $$;

create function public.publish_video(
  p_feed uuid, p_poster uuid, p_original uuid, p_duration_ms integer, p_caption text, p_allow_download boolean
) returns uuid
language plpgsql volatile security definer set search_path = '' as $$
declare v uuid;
begin
  insert into public.videos (author_id, caption, duration_ms, allow_download)
  values (auth.uid(), coalesce(p_caption, ''), p_duration_ms, coalesce(p_allow_download, false))
  returning id into v;
  perform private.attach(auth.uid(), p_feed, 'feed', v, null);
  perform private.attach(auth.uid(), p_poster, 'poster', v, null);
  if p_original is not null then
    perform private.attach(auth.uid(), p_original, 'original', v, null);
  end if;
  return v;
end $$;

create function public.publish_story(p_media uuid, p_allow_download boolean) returns uuid
language plpgsql volatile security definer set search_path = '' as $$
declare s uuid;
begin
  insert into public.stories (author_id, allow_download)
  values (auth.uid(), coalesce(p_allow_download, false)) returning id into s;
  perform private.attach(auth.uid(), p_media, 'story', null, s);
  return s;
end $$;

-- ================================================================ выдача файлов

-- Исходник: только автору или при разрешённом скачивании. Блокировка важнее разрешения.
create function public.srv_video_file(p_user uuid, p_video uuid, p_kind text)
returns table (bucket text, path text)
language sql stable security definer set search_path = '' as $$
  select private.bucket_of(m.kind), m.path
  from public.videos v
  join private.media_files m on m.video_id = v.id and m.kind = p_kind and m.state = 'ready'
  where v.id = p_video
    and private.can_see_video(p_user, v.id)
    and (p_kind in ('feed', 'poster')
         or (p_kind = 'original' and (v.author_id = p_user or v.allow_download)))
$$;

-- Порядок: срок и подписка, блокировка, призрак, запись о просмотре, путь.
create function public.srv_story_file(p_user uuid, p_story uuid, p_download boolean default false)
returns table (bucket text, path text)
language plpgsql volatile security definer set search_path = '' as $$
declare s public.stories;
begin
  select * into s from public.stories where id = p_story and expires_at > now();
  if not found then return; end if;
  if s.author_id <> p_user then
    if private.blocked_between(s.author_id, p_user) or not private.is_follower(p_user, s.author_id) then return; end if;
    if p_download and not s.allow_download then return; end if;
    if not private.hides(p_user, 'story_views') then
      insert into public.story_views (story_id, viewer_id) values (s.id, p_user) on conflict do nothing;
    end if;
  end if;
  return query select private.bucket_of(m.kind), m.path
    from private.media_files m where m.story_id = s.id and m.state = 'ready';
end $$;

-- ================================================================ счётчики и последствия

create function private.count_likes() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    update public.videos set like_count = like_count + 1 where id = new.video_id;
  else
    update public.videos set like_count = like_count - 1 where id = old.video_id;
  end if;
  return null;
end $$;
create trigger count_likes after insert or delete on public.video_likes
  for each row execute function private.count_likes();

create function private.count_comments() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    update public.videos set comment_count = comment_count + 1 where id = new.video_id;
  else
    update public.videos set comment_count = comment_count - 1 where id = old.video_id;
  end if;
  return null;
end $$;
create trigger count_comments after insert or delete on public.comments
  for each row execute function private.count_comments();

create function private.on_block() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.follows
   where (follower_id = new.blocker_id and followee_id = new.blocked_id)
      or (follower_id = new.blocked_id and followee_id = new.blocker_id);
  return null;
end $$;
create trigger on_block after insert on public.blocks
  for each row execute function private.on_block();

-- ================================================================ уборка файлов

-- Удалили видео, историю или аккаунт: файлы встают в очередь на удаление.
create function private.release_media() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update private.media_files set state = 'deleting'
   where case tg_table_name
           when 'videos'  then video_id = old.id
           when 'stories' then story_id = old.id
           else owner_id = old.id
         end;
  return old;
end $$;
create trigger release_media before delete on public.videos
  for each row execute function private.release_media();
create trigger release_media before delete on public.stories
  for each row execute function private.release_media();
create trigger release_media before delete on public.profiles
  for each row execute function private.release_media();

-- Истёкшие истории, брошенные загрузки, неопубликованные файлы и старые коды.
-- Ссылка на загрузку живёт два часа, поэтому брошенной загрузка считается через три.
create function private.sweep() returns void
language plpgsql volatile security definer set search_path = '' as $$
begin
  delete from public.stories where expires_at <= now();
  update private.media_files set state = 'deleting'
   where (state = 'reserved' and created_at < now() - interval '3 hours')
      or (state = 'ready' and kind <> 'avatar' and video_id is null and story_id is null
          and created_at < now() - interval '1 day');
  delete from private.password_resets where expires_at < now() - interval '1 day';
  delete from private.invites where used_at is null and expires_at < now() - interval '1 day';
end $$;

-- Сами файлы удаляет Edge Function через Storage API: удаление строкой SQL оставило бы их в хранилище.
create function public.srv_media_to_delete(p_limit integer default 100)
returns table (media_id uuid, bucket text, path text)
language sql stable security definer set search_path = '' as $$
  select id, private.bucket_of(kind), path from private.media_files
  where state = 'deleting' order by created_at limit least(greatest(p_limit, 1), 1000)
$$;

create function public.srv_media_deleted(p_ids uuid[]) returns void
language sql volatile security definer set search_path = '' as $$
  delete from private.media_files where id = any (p_ids) and state = 'deleting'
$$;

-- ================================================================ кому что можно вызвать

revoke execute on all functions in schema public from public, anon, authenticated, service_role;

revoke execute on function
  private.random_code(), private.code_hash(text), private.new_invite(text, uuid), private.require_invite(),
  private.create_profile(), private.new_password_reset(text), private.hides(uuid, text), private.user_limit(uuid),
  private.used_bytes(uuid), private.bucket_of(text), private.attach(uuid, uuid, text, uuid, uuid),
  private.count_likes(), private.count_comments(), private.on_block(), private.release_media(), private.sweep()
from public, anon, authenticated, service_role;

grant execute on function
  public.is_moderator(), public.create_invite(text), public.create_password_reset(text),
  public.open_profile(text), public.touch_presence(), public.last_seen(uuid),
  public.open_chat(uuid), public.mark_read(uuid, uuid), public.chat_state(uuid),
  public.storage_status(), public.publish_story(uuid, boolean),
  public.publish_video(uuid, uuid, uuid, integer, text, boolean)
to authenticated;

grant execute on function
  public.srv_use_password_reset(text), public.srv_begin_upload(uuid, text, bigint),
  public.srv_finish_upload(uuid, uuid), public.srv_video_file(uuid, uuid, text),
  public.srv_story_file(uuid, uuid, boolean), public.srv_media_to_delete(integer),
  public.srv_media_deleted(uuid[])
to service_role;
