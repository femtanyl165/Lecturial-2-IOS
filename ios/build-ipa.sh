#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"
out="$PWD/build-ipa"
mkdir -p "$out"
build="$(mktemp -d "$out/build.XXXXXX")"
xcodebuild -project Lecturial.xcodeproj -scheme Lecturial -sdk iphoneos \
    -destination 'generic/platform=iOS' -derivedDataPath "$build" CODE_SIGNING_ALLOWED=NO build
app="$build/Build/Products/Debug-iphoneos/Lecturial.app"
ext="$app/PlugIns/LecturialWidgets.appex"
test -x "$app/Lecturial"
test -x "$ext/LecturialWidgets"
version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Info.plist")"
test "$version" = "$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$ext/Info.plist")"
test -f "$app/APIConfig.plist"
mkdir "$build/Payload"
/usr/bin/ditto "$app" "$build/Payload/Lecturial.app"
ipa="$out/Lecturial-$version-iOS-unsigned.ipa"
(cd "$build" && /usr/bin/zip -qr app.ipa Payload)
/usr/bin/unzip -tq "$build/app.ipa"
/bin/mv "$build/app.ipa" "$ipa"
printf '\n%s\n' "$ipa"
