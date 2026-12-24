-- Общие проверки: новая таблица или функция без защиты уронит этот тест.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(10);

select is_empty($$
  select n.nspname || '.' || c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname in ('public', 'private') and c.relkind in ('r', 'p') and not c.relrowsecurity
$$, 'RLS включён на каждой таблице');

select is_empty($$
  select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind in ('r', 'p')
    and not exists (select 1 from pg_policy p where p.polrelid = c.oid)
$$, 'у каждой таблицы приложения есть правила');

select is_empty($$
  select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind in ('v', 'm')
$$, 'представлений в public нет: они обходят RLS');

select is_empty($$
  select c.relname, r.rolname from pg_class c join pg_namespace n on n.oid = c.relnamespace
  cross join pg_roles r
  where n.nspname = 'private' and c.relkind in ('r', 'p')
    and r.rolname in ('anon', 'authenticated', 'service_role')
    and has_table_privilege(r.oid, c.oid, 'select, insert, update, delete')
$$, 'таблицы private недоступны никому, кроме сервера');

select is_empty($$
  select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind in ('r', 'p')
    and (has_table_privilege('anon', c.oid, 'select, insert, update, delete')
         or has_any_column_privilege('anon', c.oid, 'select, insert, update'))
$$, 'без входа не прочитать ни одной таблицы');

select is_empty($$
  select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public', 'private') and has_function_privilege('anon', p.oid, 'execute')
$$, 'без входа не вызвать ни одной функции');

select is_empty($$
  select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname like 'srv\_%' and has_function_privilege('authenticated', p.oid, 'execute')
$$, 'серверные функции недоступны приложению');

select is_empty($$
  select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public', 'private') and p.prosecdef
    and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%')
$$, 'у функций с повышенными правами зафиксирован search_path');

select is_empty($$ select id from storage.buckets where public $$, 'открытых хранилищ нет');

select is_empty($$
  select polname from pg_policy where polrelid = 'storage.objects'::regclass
$$, 'напрямую к файлам доступа нет: только ссылки от сервера');

select * from finish();
rollback;
