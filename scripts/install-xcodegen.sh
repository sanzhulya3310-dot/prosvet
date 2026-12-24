#!/bin/sh
# Скачивает XcodeGen в .tools и сверяет контрольную сумму. Если он уже в кэше, ничего не делает.
set -eu
[ -x .tools/xcodegen/bin/xcodegen ] && exit 0
version=2.49.1
sum=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
mkdir -p .tools
curl -fsSL -o .tools/xcodegen.zip "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip"
echo "$sum  .tools/xcodegen.zip" | shasum -a 256 -c -
unzip -q .tools/xcodegen.zip -d .tools
rm .tools/xcodegen.zip
