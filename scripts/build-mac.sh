#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
minimum="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Mac/Info.plist)"
root="${SAFARIBRIDGE_BUILD_DIR:-.build}"
architectures=("$(uname -m)")
if [[ "$#" -eq 1 && "$1" == --universal ]]; then
    architectures=(arm64 x86_64)
elif [[ "$#" -gt 0 ]]; then
    echo "Usage: scripts/build-mac.sh [--universal]" >&2
    exit 2
fi
app="$root/SafariBridge.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Extension" "$root/Bridge.iconset"
cp -X Mac/Info.plist "$app/Contents/"
cp -X LICENSE "$app/Contents/Resources/LICENSE"
if [[ ! -f "$root/Bridge.icns" || scripts/icon.swift -nt "$root/Bridge.icns" ]]; then
  swift scripts/icon.swift "$root/Bridge.iconset"
  iconutil -c icns "$root/Bridge.iconset"
fi
cp -X "$root/Bridge.icns" "$app/Contents/Resources"
cp -X Extension/{manifest.json,bridge.js,popup.html,popup.css,popup.js,icon.png} LICENSE "$app/Contents/Resources/Extension"

compile_executable() {
    local name="$1" arch
    shift
    local slices=()
    for arch in "${architectures[@]}"; do
        local output="$root/$name-$arch"
        swiftc -target "$arch-apple-macosx$minimum" -O -swift-version 5 -warnings-as-errors \
            -file-prefix-map "$PWD"=. "$@" -o "$output"
        slices+=("$output")
    done
    if [[ "${#slices[@]}" -eq 1 ]]; then
        cp -X "${slices[0]}" "$app/Contents/MacOS/$name"
    else
        lipo -create "${slices[@]}" -output "$app/Contents/MacOS/$name"
    fi
    for arch in "${architectures[@]}"; do
        lipo "$app/Contents/MacOS/$name" -verify_arch "$arch"
    done
}
compile_executable SafariBridgeHost Mac/{Support,Identity,Bookmarks,Protocol,Inventory}.swift Host/main.swift
compile_executable SafariBridge Mac/*.swift
signing="${SIGN_IDENTITY:-Apple Development}"
codesign --force --options runtime --timestamp=none -s "$signing" --identifier local.stu.SafariBridge.host "$app/Contents/MacOS/SafariBridgeHost"
codesign --force --options runtime --timestamp=none -s "$signing" "$app"
codesign --verify --deep --strict "$app"
plutil -lint "$app/Contents/Info.plist"
