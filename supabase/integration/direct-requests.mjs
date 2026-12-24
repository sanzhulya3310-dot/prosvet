// Ходит в настоящий Supabase так, как это сделал бы взломщик: прямыми запросами, без приложения.
import assert from 'node:assert/strict'
import { execSync } from 'node:child_process'
import { randomBytes } from 'node:crypto'

const status = JSON.parse(execSync('supabase status -o json', { stdio: ['ignore', 'pipe', 'ignore'] }).toString())
const url = status.API_URL
const appKey = status.PUBLISHABLE_KEY ?? status.ANON_KEY
const serverKey = status.SECRET_KEY ?? status.SERVICE_ROLE_KEY
assert.ok(url && appKey && serverKey, `нет ключей: ${Object.keys(status)}`)
const container = execSync('docker ps --filter name=supabase_db_ --format "{{.Names}}"').toString().trim()

const sql = (text) => execSync(`docker exec -i ${container} psql -U postgres -qtAX -v ON_ERROR_STOP=1`, { input: text }).toString().trim()
const call = async (path, { method = 'POST', body, token, key = appKey, extra = {} } = {}) => {
  const headers = { apikey: key, 'content-type': 'application/json', ...extra }
  if (token) headers.authorization = `Bearer ${token}`
  const response = await fetch(url + path, { method, headers, body: body && JSON.stringify(body) })
  const text = await response.text()
  let json = null
  try { json = JSON.parse(text) } catch {}
  return { status: response.status, ok: response.ok, json, text }
}
const password = () => randomBytes(12).toString('hex')
const signUp = (email, code, pass = password()) =>
  call('/auth/v1/signup', { body: { email, password: pass, data: code ? { invite_code: code } : {} } })
let passed = 0
const check = (name, condition, detail) => {
  assert.ok(condition, `${name}: ${detail}`)
  console.log('ok', ++passed, name)
}

let r = await signUp('nocode@example.com')
check('без кода не зарегистрироваться', !r.ok && !r.json?.access_token, r.text)
r = await signUp('fake@example.com', 'AAAA-BBBB-CCCC-DDDD')
check('выдуманный код не подходит', !r.ok && !r.json?.access_token, r.text)
r = await call('/auth/v1/signup', { body: { data: {} } })
check('анонимный вход закрыт', !r.ok && !r.json?.access_token, r.text)

const code = sql("select private.new_invite('проверка')")
const oldPassword = password()
r = await signUp('anna@example.com', code, oldPassword)
check('с кодом регистрация проходит', r.ok && r.json?.access_token, r.text)
const anna = r.json
r = await signUp('second@example.com', code)
check('тот же код второй раз не работает', !r.ok && !r.json?.access_token, r.text)
check('отказ не оставил лишних людей', sql('select count(*) from auth.users') === '1')

const race = sql("select private.new_invite('гонка')")
const both = await Promise.all([signUp('r1@example.com', race), signUp('r2@example.com', race)])
check('две регистрации сразу по одному коду: проходит одна', both.filter((x) => x.ok).length === 1, both.map((x) => x.status))

const token = anna.access_token
r = await call('/rest/v1/profiles?select=username', { method: 'GET' })
check('без входа профили не прочитать', !r.ok, r.text)
r = await call('/rest/v1/profiles?select=username', { method: 'GET', token })
check('после входа профили видны', r.ok && r.json.length === 2, r.text)
r = await call('/rest/v1/media_files?select=path', { method: 'GET', token })
check('путей к файлам в API нет', !r.ok, r.text)
r = await call('/rest/v1/media_files?select=path', { method: 'GET', token, extra: { 'accept-profile': 'private' } })
check('закрытая схема в API не открыта', !r.ok, r.text)
r = await call('/rest/v1/rpc/srv_begin_upload', { token, body: { p_user: anna.user.id, p_kind: 'feed', p_bytes: 10 } })
check('серверную функцию приложение не вызовет', !r.ok, r.text)

r = await call('/rest/v1/rpc/srv_begin_upload', { key: serverKey, body: { p_user: anna.user.id, p_kind: 'original', p_bytes: 100 } })
check('сервер начинает загрузку', r.ok && r.json[0]?.bucket === 'originals', r.text)
const { path, media_id: media } = r.json[0]
r = await call(`/storage/v1/object/originals/${path}`, { token, body: { a: 1 } })
check('загрузить файл в обход сервера нельзя', !r.ok, r.text)
r = await call(`/storage/v1/object/upload/sign/originals/${path}`, { key: serverKey, body: {} })
check('сервер выписывает ссылку на загрузку', r.ok, r.text)
const upload = await fetch(`${url}/storage/v1${r.json.url}`, { method: 'PUT', headers: { 'content-type': 'video/mp4' }, body: Buffer.alloc(90) })
check('по ссылке файл загружается', upload.ok, upload.status)
r = await call('/rest/v1/rpc/srv_finish_upload', { key: serverKey, body: { p_user: anna.user.id, p_media: media } })
check('размер сверяется с хранилищем', r.json === true, r.text)
r = await call(`/storage/v1/object/authenticated/originals/${path}`, { method: 'GET', token })
check('файл не скачать, даже зная путь', !r.ok, r.text)
r = await call(`/storage/v1/object/sign/originals/${path}`, { token, body: { expiresIn: 60 } })
check('самому выписать ссылку нельзя', !r.ok, r.text)
r = await call(`/storage/v1/object/sign/originals/${path}`, { key: serverKey, body: { expiresIn: 2 } })
check('сервер выписывает временную ссылку', r.ok, r.text)
const link = `${url}/storage/v1${r.json.signedURL}`
check('по ссылке файл открывается', (await fetch(link)).ok)
await new Promise((resolve) => setTimeout(resolve, 3500))
check('через срок ссылка перестаёт работать', !(await fetch(link)).ok)

const reset = sql(`select private.new_password_reset((select username from public.profiles where id = '${anna.user.id}'))`)
r = await call('/rest/v1/rpc/srv_use_password_reset', { token, body: { p_code: reset } })
check('код сброса напрямую не применить', !r.ok, r.text)
r = await call('/rest/v1/rpc/srv_use_password_reset', { key: serverKey, body: { p_code: reset } })
check('сервер узнаёт человека по коду сброса', r.json === anna.user.id, r.text)
const newPassword = password()
r = await call(`/auth/v1/admin/users/${anna.user.id}`, { method: 'PUT', key: serverKey, body: { password: newPassword } })
check('сервер меняет пароль', r.ok, r.text)
const login = (pass) => call('/auth/v1/token?grant_type=password', { body: { email: 'anna@example.com', password: pass } })
check('старый пароль не подходит', !(await login(oldPassword)).ok)
check('новый подходит', (await login(newPassword)).ok)
r = await call('/auth/v1/token?grant_type=refresh_token', { body: { refresh_token: anna.refresh_token } })
check('после сброса старые входы завершены', !r.ok, r.text)

check('уборка стоит в расписании', sql("select schedule from cron.job where jobname = 'sweep'") === '*/15 * * * *')
console.log(`Все проверки пройдены: ${passed}`)
