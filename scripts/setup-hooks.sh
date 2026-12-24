#!/bin/sh
# Скачивает gitleaks, сверяет контрольную сумму и включает проверку перед коммитом.
set -eu
cd "$(dirname "$0")/.."
version=8.30.1
case "$(uname -s)" in
  Linux) file=gitleaks_${version}_linux_x64.tar.gz
    sum=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb ;;
  MINGW*|MSYS*) file=gitleaks_${version}_windows_x64.zip
    sum=d29144deff3a68aa93ced33dddf84b7fdc26070add4aa0f4513094c8332afc4e ;;
  *) echo "Для этой системы сборка не настроена" >&2; exit 1 ;;
esac
mkdir -p .tools
curl -fsSL -o ".tools/$file" "https://github.com/gitleaks/gitleaks/releases/download/v$version/$file"
echo "$sum  .tools/$file" | sha256sum -c -
case "$file" in
  *.zip) "$(cygpath -S)/tar.exe" -xf ".tools/$file" -C .tools gitleaks.exe ;;
  *) tar -xzf ".tools/$file" -C .tools gitleaks ;;
esac
rm ".tools/$file"
git config core.hooksPath .githooks
echo "Готово: перед каждым коммитом идёт поиск секретов"
