#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=".build/SafariBridgeUI.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/Bridge.iconset
cp Mac/Info.plist "$app/Contents/"
plutil -replace CFBundleIdentifier -string local.stu.SafariBridgeUI "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string SafariBridgeUI "$app/Contents/Info.plist"
plutil -replace CFBundleName -string SafariBridgeUI "$app/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string SafariBridgeUI "$app/Contents/Info.plist"
if [[ ! -f .build/Bridge.icns || scripts/icon.swift -nt .build/Bridge.icns ]]; then
  swift scripts/icon.swift .build/Bridge.iconset
  iconutil -c icns .build/Bridge.iconset
fi
cp .build/Bridge.icns "$app/Contents/Resources/"
swiftc -DISOLATED_UI -swift-version 5 -warnings-as-errors Mac/*.swift Tests/Fixtures.swift Tests/UI/Preview.swift -o "$app/Contents/MacOS/SafariBridgeUI"
codesign --force --sign - "$app"
"$app/Contents/MacOS/SafariBridgeUI" --render
