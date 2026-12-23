#!/bin/bash
# Build in isolation so a release never contains a developer certificate,
# previous install, personal browser profile, or test artifacts.
set -euo pipefail
cd "$(dirname "$0")/.."
output="$PWD/.build/release"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Mac/Info.plist)"
file="SafariBridge-$version-universal.dmg"
command -v dmgbuild >/dev/null || { echo "Install dmgbuild 2.0.0 as described in docs/DEVELOPMENT.md" >&2; exit 1; }
mkdir -p "$output"
stage="$(mktemp -d "$output/package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
SAFARIBRIDGE_BUILD_DIR="$stage" SIGN_IDENTITY=- ./scripts/build-mac.sh --universal
swift scripts/dmg/background.swift "$stage" "$version"
dmgbuild -s scripts/dmg/settings.py -D stage="$stage" "SafariBridge $version" "$stage/$file"
hdiutil verify "$stage/$file"
diskutil image attach --plist --readOnly --nobrowse "$stage/$file" > "$stage/mount.plist"
device="$(plutil -extract system-entities.0.dev-entry raw "$stage/mount.plist")"
trap 'diskutil eject "$device" >/dev/null && rm -rf "$stage"' EXIT
mountpoint="$(plutil -extract system-entities.0.mount-point raw "$stage/mount.plist")"
app="$mountpoint/SafariBridge.app"
codesign --verify --deep --strict --all-architectures "$app"
[[ "$(readlink "$mountpoint/Applications")" == /Applications ]]
[[ -s "$mountpoint/.DS_Store" ]]
diff -qr "$stage/SafariBridge.app" "$app"
for bin in SafariBridge SafariBridgeHost; do
    for arch in arm64 x86_64; do
        lipo "$app/Contents/MacOS/$bin" -verify_arch "$arch"
    done
done
diskutil eject "$device" >/dev/null
trap 'rm -rf "$stage"' EXIT
(cd "$stage" && shasum -a 256 "$file" > "$file.sha256")
mv "$stage/$file" "$stage/$file.sha256" "$output/"
cat "$output/$file.sha256"
