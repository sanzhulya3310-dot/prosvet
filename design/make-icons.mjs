// Рисует три варианта иконки. Запуск: node design/make-icons.mjs <путь к Edge или Chrome>
import { execFileSync } from 'node:child_process'
import { mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'

const browser = process.argv[2]
const out = path.resolve(import.meta.dirname, '../MainApp/Assets.xcassets/AppIcon.appiconset')
const work = mkdtempSync(path.join(tmpdir(), 'icon-'))

const draw = ({ wall, floor, far, near }) => `<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
<defs>
<linearGradient id="gap" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="${far}"/><stop offset="1" stop-color="${near}"/></linearGradient>
<linearGradient id="spill" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="${near}" stop-opacity=".95"/><stop offset="1" stop-color="${near}" stop-opacity=".18"/></linearGradient>
</defs>
<rect width="1024" height="1024" fill="${floor}"/><rect width="1024" height="690" fill="${wall}"/>
<path d="M590 690H742L650 1024H250Z" fill="url(#spill)"/>
<rect x="590" width="152" height="690" fill="url(#gap)"/></svg>`

const icons = {
  'icon.png': { wall: '#2A2B42', floor: '#14141F', far: '#F1EADC', near: '#F2A86F' },
  'icon-dark.png': { wall: '#1A1A28', floor: '#0B0B12', far: '#E6DDCB', near: '#E0965D' },
  'icon-tinted.png': { wall: '#1C1C1C', floor: '#0A0A0A', far: '#FFFFFF', near: '#C8C8C8' },
}
for (const [name, colors] of Object.entries(icons)) {
  const page = path.join(work, `${name}.html`)
  writeFileSync(page, `<style>*{margin:0}svg{display:block}</style>${draw(colors)}`)
  execFileSync(browser, ['--headless=new', '--disable-gpu', '--hide-scrollbars', '--force-device-scale-factor=1',
    `--user-data-dir=${path.join(work, 'profile')}`, '--window-size=1024,1024', `--screenshot=${path.join(out, name)}`, `file:///${page.replaceAll('\\', '/')}`])
  console.log(name)
}
