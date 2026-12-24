// Проверяет готовый .ipa перед установкой. Работает на Windows, Mac не нужен.
// Запуск: node scripts/check-ipa.mjs <файл.ipa> <версия iOS на телефоне>
import { readFileSync } from 'node:fs'
import { inflateRawSync } from 'node:zlib'

const [file, phone] = process.argv.slice(2)
if (!file || !/^\d+(\.\d+){0,2}$/.test(phone ?? '')) {
  console.error('Нужны файл и версия iOS, например: node scripts/check-ipa.mjs App.ipa 27.2.1')
  process.exit(2)
}

function readZip(buf) {
  let end = buf.length - 22
  while (end >= 0 && buf.readUInt32LE(end) !== 0x06054b50) end--
  if (end < 0) throw new Error('это не zip-архив')
  const entries = new Map()
  let at = buf.readUInt32LE(end + 16)
  for (let n = buf.readUInt16LE(end + 10); n > 0; n--) {
    const nameLength = buf.readUInt16LE(at + 28)
    const name = buf.toString('utf8', at + 46, at + 46 + nameLength)
    const method = buf.readUInt16LE(at + 10), size = buf.readUInt32LE(at + 20), local = buf.readUInt32LE(at + 42)
    entries.set(name, () => {
      const start = local + 30 + buf.readUInt16LE(local + 26) + buf.readUInt16LE(local + 28)
      const data = buf.subarray(start, start + size)
      return method === 0 ? data : inflateRawSync(data)
    })
    at += 46 + nameLength + buf.readUInt16LE(at + 30) + buf.readUInt16LE(at + 32)
  }
  return entries
}

function readPlist(buf) {
  if (buf.toString('latin1', 0, 6) !== 'bplist') {
    const text = buf.toString('utf8')
    return Object.fromEntries([...text.matchAll(/<key>([^<]+)<\/key>\s*<string>([^<]*)<\/string>/g)].map((m) => [m[1], m[2]]))
  }
  const tail = buf.length - 32
  const offsetSize = buf[tail + 6], refSize = buf[tail + 7]
  const top = Number(buf.readBigUInt64BE(tail + 16)), table = Number(buf.readBigUInt64BE(tail + 24))
  const uint = (at, size) => { let v = 0; for (let i = 0; i < size; i++) v = v * 256 + buf[at + i]; return v }
  const read = (index) => {
    let at = uint(table + index * offsetSize, offsetSize)
    const type = buf[at] >> 4
    let count = buf[at++] & 15
    if (count === 15 && type >= 4) { const size = 1 << (buf[at++] & 15); count = uint(at, size); at += size }
    const ref = (i) => read(uint(at + i * refSize, refSize))
    if (type === 0) return count === 9
    if (type === 1) return uint(at, 1 << count)
    if (type === 5) return buf.toString('latin1', at, at + count)
    if (type === 6) return Buffer.from(buf.subarray(at, at + count * 2)).swap16().toString('utf16le')
    if (type === 10) return Array.from({ length: count }, (_, i) => ref(i))
    if (type === 13) return Object.fromEntries(Array.from({ length: count }, (_, i) => [ref(i), ref(count + i)]))
    return null
  }
  return read(top)
}

// Сам исполняемый файл: процессор, платформа и минимальная iOS записаны внутри него.
function readBinary(buf) {
  if (buf.readUInt32LE(0) !== 0xfeedfacf) throw new Error('исполняемый файл не 64-битный или собран под несколько процессоров')
  const info = { cpu: buf.readUInt32LE(4), platform: null, min: null }
  let at = 32
  for (let n = buf.readUInt32LE(16); n > 0; n--) {
    if (buf.readUInt32LE(at) === 0x32) {
      const v = buf.readUInt32LE(at + 12)
      info.platform = buf.readUInt32LE(at + 8)
      info.min = `${v >>> 16}.${(v >>> 8) & 255}.${v & 255}`
    }
    at += buf.readUInt32LE(at + 4)
  }
  return info
}

const notNewer = (a, b) => {
  const x = a.split('.').map(Number), y = b.split('.').map(Number)
  for (let i = 0; i < 3; i++) if ((x[i] ?? 0) !== (y[i] ?? 0)) return (x[i] ?? 0) < (y[i] ?? 0)
  return true
}

let failed = false
const check = (name, ok, detail = '') => { console.log(ok ? 'да ' : 'НЕТ', name, detail); if (!ok) failed = true }

const zip = readZip(readFileSync(file))
const apps = new Set([...zip.keys()].map((n) => /^Payload\/([^/]+\.app)\//.exec(n)?.[1]).filter(Boolean))
check('внутри папка Payload с одним .app', apps.size === 1, [...apps].join(', '))
if (apps.size !== 1) process.exit(1)
const root = `Payload/${[...apps][0]}/`

const plist = readPlist(zip.get(`${root}Info.plist`)())
const binary = readBinary(zip.get(root + plist.CFBundleExecutable)())
const platforms = { 2: 'iPhone', 7: 'симулятор' }
check('процессор arm64', binary.cpu === 0x0100000c)
check('сборка для устройства, не для симулятора', binary.platform === 2, platforms[binary.platform] ?? `платформа ${binary.platform}`)
check(`минимальная iOS не выше ${phone}`, !!binary.min && notNewer(binary.min, phone) && notNewer(plist.MinimumOSVersion ?? '999', phone),
  `в программе ${binary.min}, в описании ${plist.MinimumOSVersion}`)
check('название и версия на месте', !!plist.CFBundleDisplayName && !!plist.CFBundleShortVersionString,
  `${plist.CFBundleDisplayName} ${plist.CFBundleShortVersionString} (${plist.CFBundleVersion})`)
check('чужой подписи внутри нет', !zip.has(`${root}embedded.mobileprovision`))
process.exit(failed ? 1 : 0)
