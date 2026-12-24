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

select plan(28);

-- ---- приглашения
select throws_ok($$ insert into auth.users (id, email) values (gen_random_uuid(), 'x@example.test') $$,
  'P0001', 'invite_required', 'без кода не зарегистрироваться');
select throws_ok($$ insert into auth.users (id, email, raw_user_meta_data) values (gen_random_uuid(), 'x@example.test', '{"invite_code":"AAAA-BBBB-CCCC-DDDD"}') $$,
  'P0001', 'invite_required', 'выдуманный код не подходит');
create table tests.codes as select private.new_invite('тест') as code;
select lives_ok($$ insert into auth.users (id, email, raw_user_meta_data) select gen_random_uuid(), 'one@example.test', jsonb_build_object('invite_code', lower(replace(code, '-', ' '))) from tests.codes $$,
  'код подходит, регистр и дефисы не важны');
select throws_ok($$ insert into auth.users (id, email, raw_user_meta_data) select gen_random_uuid(), 'two@example.test', jsonb_build_object('invite_code', code) from tests.codes $$,
  'P0001', 'invite_required', 'второй раз тот же код не работает');
select is((select raw_user_meta_data ? 'invite_code' from auth.users where email = 'one@example.test'), false, 'код не остаётся в данных человека');
update tests.codes set code = private.new_invite('просрочен');
update private.invites set expires_at = now() - interval '1 minute' where note = 'просрочен';
select throws_ok($$ insert into auth.users (id, email, raw_user_meta_data) select gen_random_uuid(), 'late@example.test', jsonb_build_object('invite_code', code) from tests.codes $$,
  'P0001', 'invite_required', 'просроченный код не работает');

select tests.sign_up('anna'), tests.sign_up('boris'), tests.sign_up('vera'), tests.sign_up('admin');
insert into private.moderators values (tests.id('admin'));
select tests.act_as('boris');
select throws_ok($$ select create_invite('') $$, '42501', 'moderator_only', 'обычный человек коды не выдаёт');
select throws_ok($$ select create_password_reset('anna') $$, '42501', 'moderator_only', 'обычный человек чужой пароль не сбросит');
select tests.act_as('admin');
select matches(create_invite('для Пети'), '^([0-9A-HJKMNP-TV-Z]{4}-){3}[0-9A-HJKMNP-TV-Z]{4}$', 'модератор получает код');

-- ---- сброс пароля
reset role;
update tests.codes set code = private.new_password_reset('anna');
select is(srv_use_password_reset((select code from tests.codes)), tests.id('anna'), 'код сброса ведёт к нужному человеку');
select is(srv_use_password_reset((select code from tests.codes)), null, 'код сброса одноразовый');
update tests.codes set code = private.new_password_reset('anna');
update private.password_resets set expires_at = now() - interval '1 minute';
select is(srv_use_password_reset((select code from tests.codes)), null, 'через час код сброса не работает');

-- ---- взаимность «в сети»
select tests.act_as('anna'); select touch_presence();
select tests.act_as('boris'); select touch_presence();
select isnt(last_seen(tests.id('anna')), null, '«в сети» видно, пока никто не скрывает');
update privacy_settings set hide_online = true;
select is(last_seen(tests.id('anna')), null, 'кто скрыл «в сети», не видит его у других');
select tests.act_as('anna');
select is(last_seen(tests.id('boris')), null, 'и другие не видят его');

-- ---- взаимность «прочитано»
create temp table t (chat uuid, msg uuid);
grant all on t to authenticated;
insert into t (chat) select open_chat(tests.id('vera'));
insert into messages (chat_id, author_id, body) select chat, tests.id('anna'), 'привет' from t;
update t set msg = (select id from messages);
select tests.act_as('vera');
select mark_read(chat, msg) from t;
select tests.act_as('anna');
select isnt((select s.peer_upto from t, chat_state(t.chat) s), null, '«прочитано» видно, пока никто не скрывает');
update privacy_settings set hide_read = true;
select is((select s.peer_upto from t, chat_state(t.chat) s), null, 'кто скрыл «прочитано», не видит его у других');
update privacy_settings set hide_read = false;
select tests.act_as('vera');
update privacy_settings set ghost_all = true;
select tests.act_as('anna');
select is((select s.peer_upto from t, chat_state(t.chat) s), null, 'общий призрак тоже скрывает «прочитано»');
reset role;
update messages set created_at = created_at + interval '1 minute';
select tests.act_as('vera');
select mark_read(chat, msg) from t;
update privacy_settings set ghost_all = false;
select tests.act_as('anna');
select ok((select s.peer_upto < (select created_at from messages) from t, chat_state(t.chat) s), 'прочитанное под призраком не всплывает после его выключения');

-- ---- истории и профили под призраком
reset role;
insert into follows values (tests.id('boris'), tests.id('anna')), (tests.id('vera'), tests.id('anna'));
create temp table f as select tests.file('anna', 'story') as id;
grant all on f to authenticated;
select tests.act_as('anna');
update f set id = publish_story(f.id, false);
reset role;
select isnt_empty($$ select * from srv_story_file(tests.id('vera'), (select id from f)) $$, 'подписчик открывает историю');
select is((select count(*)::int from story_views), 1, 'обычный просмотр записан');
update privacy_settings set hide_story_views = true where user_id = tests.id('boris');
select isnt_empty($$ select * from srv_story_file(tests.id('boris'), (select id from f)) $$, 'призрак открывает историю');
select is((select count(*)::int from story_views), 1, 'просмотр призрака не записан');
insert into blocks values (tests.id('anna'), tests.id('boris'));
insert into follows values (tests.id('boris'), tests.id('anna')) on conflict do nothing;
select is_empty($$ select * from srv_story_file(tests.id('boris'), (select id from f)) $$, 'блокировка сильнее призрака');
update stories set expires_at = now() - interval '1 minute';
select is_empty($$ select * from srv_story_file(tests.id('vera'), (select id from f)) $$, 'истёкшая история не открывается');
select tests.act_as('vera'); select count(*) from open_profile('anna');
update privacy_settings set hide_profile_views = true;
select count(*) from open_profile('admin');
reset role;
select results_eq($$ select profile_id from profile_views $$, $$ select tests.id('anna') $$, 'просмотр профиля пишется, под призраком нет');
delete from auth.users where id = tests.id('vera');
select is((select count(*)::int from messages), 0, 'удаление аккаунта убирает его чаты');
select is((select count(*)::int from profiles where id = tests.id('vera')), 0, 'и профиль');

select * from finish();
rollback;
