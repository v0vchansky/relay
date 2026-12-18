#!/bin/bash
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/.."
mkdir -p .build/Relay.iconset
Scripts/core.sh
app="$PWD/.build/Relay.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/Xray-LICENSE.txt "$app/Contents/Resources/Xray-LICENSE.txt"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp .build/xray "$app/Contents/MacOS/xray"
flags=(-swift-version 5 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$PWD/.build/modules")
swiftc "${flags[@]}" Scripts/Icon.swift -o .build/icon
.build/icon .build/Relay.iconset
iconutil -c icns .build/Relay.iconset -o "$app/Contents/Resources/Relay.icns"
swiftc "${flags[@]}" -O Sources/*.swift -o "$app/Contents/MacOS/Relay"
codesign --force --sign - --timestamp=none "$app/Contents/MacOS/xray"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
echo "Готово: $app"
