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

select plan(23);
select tests.sign_up('anna'), tests.sign_up('boris'), tests.sign_up('admin');
insert into private.moderators values (tests.id('admin'));

-- ---- исходник
create temp table v as select tests.file('anna', 'feed') as feed, tests.file('anna', 'poster') as poster, tests.file('anna', 'original') as original, null::uuid as id;
grant all on v to authenticated;
select tests.act_as('anna');
update v set id = publish_video(feed, poster, original, 5000, '', false);
reset role;
select isnt_empty($$ select * from srv_video_file(tests.id('boris'), (select id from v), 'feed') $$, 'версию для ленты видят все');
select is_empty($$ select * from srv_video_file(tests.id('boris'), (select id from v), 'original') $$, 'исходник без разрешения не выдаётся');
select isnt_empty($$ select * from srv_video_file(tests.id('anna'), (select id from v), 'original') $$, 'автор получает свой исходник всегда');
update videos set allow_download = true;
select results_eq($$ select bucket from srv_video_file(tests.id('boris'), (select id from v), 'original') $$, array['originals'], 'с разрешением исходник выдаётся');
insert into blocks values (tests.id('anna'), tests.id('boris'));
select is_empty($$ select * from srv_video_file(tests.id('boris'), (select id from v), 'original') $$, 'заблокированному не выдаётся даже с разрешением');
select tests.act_as('boris');
select throws_ok($$ select * from private.media_files $$, '42501', null, 'пути к файлам приложению не видны');
select throws_ok($$ select * from srv_video_file(tests.id('anna'), (select id from v), 'original') $$, '42501', null, 'попросить путь от чужого имени нельзя');
select is((select count(*)::int from storage.objects), 0, 'список файлов хранилища пуст для приложения');

-- ---- лимиты
reset role;
delete from blocks;
update private.storage_settings set user_bytes = 10000, total_bytes = 15000;
select is((select count(*)::int from srv_begin_upload(tests.id('boris'), 'feed', 7900)), 1, 'в пределах лимита загрузка начинается');
select throws_ok($$ select * from srv_begin_upload(tests.id('boris'), 'feed', 2200) $$, 'P0001', 'user_quota', 'сверх личного лимита нельзя');
select throws_ok($$ select * from srv_begin_upload(tests.id('admin'), 'feed', 9000) $$, 'P0001', 'storage_full', 'сверх общего места нельзя');
select throws_ok($$ select * from srv_begin_upload(tests.id('boris'), 'feed', 50000001) $$, 'P0001', 'file_too_large', 'файл больше 50 МБ нельзя');
select tests.act_as('boris');
select is((select warn from storage_status()), false, 'до 80% предупреждения нет');
select is((select total_used from storage_status()), null, 'общая заполненность обычному человеку не видна');
reset role;
select srv_begin_upload(tests.id('boris'), 'feed', 100);
select srv_begin_upload(tests.id('admin'), 'feed', 1500);
select tests.act_as('boris');
select is((select warn from storage_status()), true, 'с 80% своего места приходит предупреждение');
select tests.act_as('admin');
select is((select total_warn from storage_status()), true, 'с 80% общего места модератор видит предупреждение');

-- ---- обман с размером
reset role;
update private.storage_settings set user_bytes = 1000000, total_bytes = 1000000;
create temp table u as select * from srv_begin_upload(tests.id('boris'), 'feed', 10);
insert into storage.objects (bucket_id, name, metadata) select bucket, path, '{"size": 99999}' from u;
select is((select srv_finish_upload(tests.id('boris'), media_id) from u), false, 'файл больше заявленного не принимается');
select is((select state from private.media_files where id = (select media_id from u)), 'deleting', 'и уходит на удаление');

-- ---- уборка
create temp table s as select tests.file('anna', 'story') as media, null::uuid as id;
grant all on s to authenticated;
select tests.act_as('anna');
update s set id = publish_story(media, false);
reset role;
update stories set expires_at = now() - interval '1 second';
select private.sweep();
select is((select count(*)::int from stories), 0, 'истёкшая история удаляется');
select is((select state from private.media_files where id = (select media from s)), 'deleting', 'её файл ждёт удаления');
select tests.act_as('anna');
delete from videos;
reset role;
select is((select count(*)::int from private.media_files where state = 'deleting' and id in (select unnest(array[feed, poster, original]) from v)), 3, 'удалённое видео отдаёт все три файла');
update private.media_files set created_at = now() - interval '4 hours' where state = 'reserved';
select private.sweep();
select is((select count(*)::int from private.media_files where state = 'reserved'), 0, 'брошенные загрузки освобождают место');
select srv_media_deleted(array(select media_id from srv_media_to_delete()));
select is((select count(*)::int from private.media_files where state = 'deleting'), 0, 'после удаления файлов очередь пуста');

select * from finish();
rollback;
