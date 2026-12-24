#!/bin/sh
# Достаёт снимки из результатов тестов и называет файлы так, как их назвал тест.
set -eu
raw=$(mktemp -d)
mkdir -p "$2"
xcrun xcresulttool export attachments --path "$1" --output-path "$raw"
jq -r '.[].attachments[] | [.exportedFileName, .suggestedHumanReadableName] | @tsv' "$raw/manifest.json" |
while IFS="$(printf '\t')" read -r file name; do
  case "$file" in *.png|*.heic|*.jpg|*.jpeg) ;; *) continue ;; esac
  # Xcode дописывает к имени _номер_идентификатор.
  clean=$(printf '%s' "$name" | sed -E 's/_[0-9]+_[0-9A-F-]{36}(\.[a-z]+)$/\1/')
  cp "$raw/$file" "$2/$clean"
done
ls -l "$2"
