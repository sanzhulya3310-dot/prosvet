begin;
create extension if not exists pgtap with schema extensions;
-- Проверки pgTAP вызываются и от имени обычного человека. Права даём только им и только до конца теста.
do $$
declare f regprocedure;
begin
  for f in select d.objid::regprocedure from pg_depend d join pg_extension e on e.oid = d.refobjid
           where e.extname = 'pgtap' and d.deptype = 'e' and d.classid = 'pg_proc'::regclass
  loop execute format('grant execute on routine %s to public', f); end loop;
end $$;
set local search_path = public, extensions;

-- ---- помощники: живут только внутри этого теста
create schema tests;
grant usage on schema tests to authenticated, anon, service_role;
create table tests.people (name text primary key, id uuid not null);
grant select on tests.people to authenticated, anon, service_role;

create function tests.id(p_name text) returns uuid language sql stable as
  $$ select id from tests.people where name = p_name $$;

-- Регистрация тем же путём, что и в жизни: вставка в auth.users с кодом приглашения.
create function tests.sign_up(p_name text) returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, raw_user_meta_data)
  values (u, p_name || '@example.test', jsonb_build_object('invite_code', private.new_invite(p_name)));
  update public.profiles set username = p_name where id = u;
  insert into tests.people values (p_name, u);
  return u;
end $$;

create function tests.act_as(p_name text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims',
    json_build_object('sub', tests.id(p_name), 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;

create function tests.file(p_owner text, p_kind text) returns uuid language plpgsql as $$
declare f record;
begin
  select * into f from public.srv_begin_upload(tests.id(p_owner), p_kind, 1000);
  insert into storage.objects (bucket_id, name, metadata) values (f.bucket, f.path, '{"size": 900}');
  perform public.srv_finish_upload(tests.id(p_owner), f.media_id);
  return f.media_id;
end $$;

grant execute on function tests.id(text), tests.act_as(text) to authenticated, anon, service_role;
-- ---- конец помощников

select plan(38);
select tests.sign_up('anna'), tests.sign_up('boris'), tests.sign_up('vera'), tests.sign_up('admin');
insert into private.moderators values (tests.id('admin'));

create table tests.made (name text primary key, id uuid);
grant select, insert on tests.made to authenticated;

-- ---- профили
select tests.act_as('boris');
select is((select count(*)::int from profiles), 4, 'вошедший видит профили');
select lives_ok($$ update profiles set bio = 'привет' where id = tests.id('boris') $$, 'свой профиль правится');
update profiles set bio = 'взлом' where id = tests.id('anna');
select is((select bio from profiles where id = tests.id('anna')), '', 'чужой профиль не правится');
select throws_ok($$ update profiles set id = gen_random_uuid() $$, '42501', null, 'подменить id нельзя');
select is((select count(*)::int from privacy_settings), 1, 'видны только свои настройки призрака');
update privacy_settings set ghost_all = true where user_id = tests.id('anna');
reset role;
select is((select ghost_all from privacy_settings where user_id = tests.id('anna')), false, 'чужого призрака не переключить');

-- ---- подписки
select tests.act_as('boris');
select lives_ok($$ insert into follows (follower_id, followee_id) values (tests.id('boris'), tests.id('anna')) $$, 'подписаться можно');
select throws_ok($$ insert into follows (follower_id, followee_id) values (tests.id('vera'), tests.id('anna')) $$, '42501', null, 'подписать другого нельзя');

-- ---- видео
select throws_ok($$ insert into videos (author_id, duration_ms) values (tests.id('boris'), 5) $$, '42501', null, 'вставить видео в обход публикации нельзя');
reset role;
insert into tests.made select 'feed', tests.file('anna', 'feed') union all select 'poster', tests.file('anna', 'poster')
  union all select 'original', tests.file('anna', 'original');
select tests.act_as('boris');
select throws_ok($$ select publish_video((select id from tests.made where name = 'feed'), (select id from tests.made where name = 'poster'), null, 5000, '', true) $$,
  'P0001', 'media_not_ready', 'чужой файл не опубликовать');
select tests.act_as('anna');
insert into tests.made select 'video', publish_video((select id from tests.made where name = 'feed'),
  (select id from tests.made where name = 'poster'), (select id from tests.made where name = 'original'), 5000, 'окно', false);
select tests.act_as('boris');
select is((select count(*)::int from videos), 1, 'видео видно всем вошедшим');
update videos set allow_download = true;
select is((select allow_download from videos), false, 'чужое разрешение на скачивание не поменять');
delete from videos;
select is((select count(*)::int from videos), 1, 'чужое видео не удалить');

-- ---- лайки и комментарии
select lives_ok($$ insert into video_likes (video_id, user_id) select id, tests.id('boris') from videos $$, 'лайк ставится');
select throws_ok($$ insert into video_likes (video_id, user_id) select id, tests.id('vera') from videos $$, '42501', null, 'лайк за другого не поставить');
select is((select like_count from videos), 1, 'число лайков считает сервер');
select throws_ok($$ update videos set like_count = 100 $$, '42501', null, 'накрутить лайки нельзя');
select lives_ok($$ insert into comments (video_id, author_id, body) select id, tests.id('boris'), 'красиво' from videos $$, 'комментарий пишется');
select throws_ok($$ insert into comments (video_id, author_id, body) select id, tests.id('vera'), 'от имени Веры' from videos $$, '42501', null, 'писать за другого нельзя');
select tests.act_as('anna');
select is((select count(*)::int from video_likes), 0, 'кто именно лайкнул, не видно');
select tests.act_as('vera');
delete from comments;
select is((select count(*)::int from comments), 1, 'посторонний не удалит комментарий');

-- ---- чаты
select tests.act_as('anna');
insert into tests.made select 'chat', open_chat(tests.id('boris'));
select lives_ok($$ insert into messages (chat_id, author_id, body) values ((select id from tests.made where name = 'chat'), tests.id('anna'), 'привет') $$, 'участник пишет');
select throws_ok($$ insert into messages (chat_id, author_id, body) values ((select id from tests.made where name = 'chat'), tests.id('boris'), 'не я') $$, '42501', null, 'писать за собеседника нельзя');
select tests.act_as('boris');
select is(open_chat(tests.id('anna')), (select id from tests.made where name = 'chat'), 'второй такой же чат не создаётся');
select is((select count(*)::int from messages), 1, 'собеседник читает');
select tests.act_as('vera');
select is((select count(*)::int from messages), 0, 'посторонний не читает чат');
select is((select count(*)::int from chats), 0, 'посторонний не видит чат');
select throws_ok($$ insert into messages (chat_id, author_id, body) values ((select id from tests.made where name = 'chat'), tests.id('vera'), 'я тут') $$, '42501', null, 'посторонний не пишет в чат');

-- ---- жалобы
select lives_ok($$ insert into reports (reporter_id, target_kind, target_id, reason) values (tests.id('vera'), 'video', (select id from tests.made where name = 'video'), 'spam') $$, 'жалоба подаётся');
select tests.act_as('anna');
select is((select count(*)::int from reports), 0, 'автор не узнаёт о жалобе');
select tests.act_as('admin');
select is((select count(*)::int from reports), 1, 'модератор видит жалобу');
select lives_ok($$ update reports set status = 'accepted' $$, 'модератор решает');

-- ---- блокировка
select tests.act_as('anna');
insert into blocks (blocker_id, blocked_id) values (tests.id('anna'), tests.id('boris'));
select tests.act_as('boris');
select is((select count(*)::int from videos) + (select count(*)::int from comments), 0, 'заблокированный не видит видео и комментарии');
select is((select count(*)::int from profiles where id = tests.id('anna')), 0, 'заблокированный не видит профиль');
select is((select count(*)::int from blocks), 0, 'заблокированный не видит, что его заблокировали');
select throws_ok($$ insert into messages (chat_id, author_id, body) values ((select id from tests.made where name = 'chat'), tests.id('boris'), 'эй') $$, '42501', null, 'заблокированный не пишет в чат');
select throws_ok($$ insert into follows (follower_id, followee_id) values (tests.id('boris'), tests.id('anna')) $$, '42501', null, 'заблокированный не подпишется');
reset role;
select is((select count(*)::int from follows), 0, 'блокировка снимает подписку');

select * from finish();
rollback;
