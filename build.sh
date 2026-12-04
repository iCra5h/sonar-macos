#!/bin/bash
# Збірка Sonar.app і Sonar.dmg. Потрібні Xcode Command Line Tools: xcode-select --install
set -euo pipefail
cd "$(dirname "$0")"

APP="Sonar.app"
ARCH="$(uname -m)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -parse-as-library -swift-version 5 \
    -target "${ARCH}-apple-macos13.0" \
    Sonar.swift -o "$APP/Contents/MacOS/Sonar"

# Іконка застосунку
mkdir -p "$TMP/AppIcon.iconset"
swiftc -O icon.swift -o "$TMP/mkicon"
"$TMP/mkicon" "$TMP/AppIcon.iconset"
iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"

echo "Готово: $(pwd)/$APP"
echo "Запуск:  open $APP"

# DMG з ярликом на /Applications
mkdir -p "$TMP/dmg"
cp -R "$APP" "$TMP/dmg/"
ln -s /Applications "$TMP/dmg/Applications"
rm -f Sonar.dmg
hdiutil create -volname "Sonar" -srcfolder "$TMP/dmg" -ov -format UDZO Sonar.dmg >/dev/null
echo "DMG: $(pwd)/Sonar.dmg"
