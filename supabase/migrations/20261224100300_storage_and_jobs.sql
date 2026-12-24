-- Два закрытых хранилища. Правил для storage.objects нет намеренно: без правила доступ запрещён,
-- поэтому телефон получает файл только по временной ссылке, которую выписал сервер.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
  ('media', 'media', false, 50000000, array['video/mp4', 'video/quicktime', 'image/jpeg', 'image/heic']),
  ('originals', 'originals', false, 50000000, array['video/mp4', 'video/quicktime'])
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

create extension if not exists pg_cron;
select cron.schedule('sweep', '*/15 * * * *', 'select private.sweep()');
