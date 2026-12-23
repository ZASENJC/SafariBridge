#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
minimum="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Mac/Info.plist)"
target="$(uname -m)-apple-macosx$minimum"
app=".build/SafariBridge.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/Bridge.iconset
cp Mac/Info.plist "$app/Contents/"
cp LICENSE "$app/Contents/Resources/LICENSE"
if [[ ! -f .build/Bridge.icns || scripts/icon.swift -nt .build/Bridge.icns ]]; then
  swift scripts/icon.swift .build/Bridge.iconset
  iconutil -c icns .build/Bridge.iconset
fi
cp .build/Bridge.icns "$app/Contents/Resources"
mkdir -p "$app/Contents/Resources/Extension"
cp Extension/{manifest.json,bridge.js,popup.html,popup.css,popup.js,icon.png} LICENSE "$app/Contents/Resources/Extension"
swiftc -target "$target" -O -swift-version 5 -warnings-as-errors Mac/{Support,Identity,Bookmarks,Protocol,Inventory}.swift Host/main.swift -o "$app/Contents/MacOS/SafariBridgeHost"
swiftc -target "$target" -O -swift-version 5 -warnings-as-errors Mac/*.swift -o "$app/Contents/MacOS/SafariBridge"
signing="${SIGN_IDENTITY:-Apple Development}"
codesign --force --options runtime --timestamp=none -s "$signing" --identifier local.stu.SafariBridge.host "$app/Contents/MacOS/SafariBridgeHost"
codesign --force --options runtime --timestamp=none -s "$signing" "$app"
codesign --verify --deep --strict "$app"
plutil -lint "$app/Contents/Info.plist"
