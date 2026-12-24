#!/bin/sh
# .ipa это обычный zip с папкой Payload. Перед упаковкой проверяем, что внутри то, что нужно.
set -eu
app=$1
out=$2
read_plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Info.plist"; }

file_name=$(sed -n 's/^APP_FILE_NAME *= *//p' Config/App.xcconfig)
version=$(read_plist CFBundleShortVersionString)
build=$(read_plist CFBundleVersion)
binary="$app/$(read_plist CFBundleExecutable)"

[ "$(lipo -archs "$binary")" = "arm64" ] || { echo "Сборка не для iPhone"; exit 1; }
[ "$(read_plist CFBundleSupportedPlatforms:0)" = "iPhoneOS" ] || { echo "Сборка для симулятора"; exit 1; }
[ ! -e "$app/embedded.mobileprovision" ] || { echo "Внутри есть профиль подписи"; exit 1; }
[ -n "$(read_plist CFBundleDisplayName)" ] || { echo "Нет названия"; exit 1; }
echo "$(read_plist CFBundleDisplayName) $version ($build), iOS от $(read_plist MinimumOSVersion)"

mkdir -p "$out" build/Payload
cp -R "$app" build/Payload/
(cd build && zip -qry "../$out/$file_name-$version-$build.ipa" Payload)
unzip -tq "$out/$file_name-$version-$build.ipa"
ls -l "$out"
