#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
name=local.stu.SafariBridge
domain="gui/$(id -u)"
app="/Applications/SafariBridge.app"
build=.build/SafariBridge.app
data="$HOME/Library/Application Support/SafariBridge"
agent="$HOME/Library/LaunchAgents/$name.plist"
if [[ "$#" -gt 1 || ( "$#" -eq 1 && "$1" != --first-import ) ]]; then
    echo "Usage: scripts/install-mac.sh [--first-import]" >&2
    exit 2
fi
codesign --verify --deep --strict "$build"
if [[ -L "$app" || -L "$data" || -L "$data/Extension" || -L "$agent" ]]; then
    echo "Unexpected symlink at installation location" >&2
    exit 1
fi
if [[ -e "$app" ]]; then
    codesign --verify --strict -R="identifier \"$name\"" "$app"
fi
if [[ -e "$agent" && "$(/usr/libexec/PlistBuddy -c 'Print :Label' "$agent")" != "$name" ]]; then
    echo "Another service uses this path" >&2
    exit 1
fi
mkdir -p "$data/Extension" "$HOME/Library/LaunchAgents"
chmod 700 "$data" "$data/Extension"
if [[ -e "$data/migration.json" ]]; then
    echo "Finish or recover the current migration before updating." >&2
    exit 1
fi
if launchctl print "$domain/$name" >/dev/null 2>&1; then
    launchctl bootout "$domain/$name"
fi
for pid in $(pgrep -x SafariBridge || true); do
    if [[ "$(ps -p "$pid" -o comm=)" == "$app/Contents/MacOS/SafariBridge" ]]; then
        kill -TERM "$pid"
    fi
done
for n in {1..50}; do
    if ! pgrep -x SafariBridge >/dev/null; then break; fi
    sleep .1
done
if pgrep -x SafariBridge >/dev/null; then echo "SafariBridge is still running" >&2; exit 1; fi
staging="$(mktemp -d /Applications/.bridge-install.XXXXXXXX)"
trap 'if [[ -e "$staging/previous.app" && ! -e "$app" ]]; then mv "$staging/previous.app" "$app"; fi; rm -rf "$staging"' EXIT
ditto "$build" "$staging/new.app"
codesign --verify --deep --strict "$staging/new.app"
if [[ -e "$app" ]]; then mv "$app" "$staging/previous.app"; fi
mv "$staging/new.app" "$app"
codesign --verify --deep --strict "$app"
cp "$app/Contents/Resources/Extension/"{bridge.js,popup.html,popup.css,popup.js,icon.png,LICENSE,manifest.json} "$data/Extension/"
if [[ "${1:-}" == --first-import && ! -e "$data/initial-import.json" && ! -e "$data/state.json" && ! -e "$data/installed.json" && ! -e "$data/Original" ]]; then
    printf '%s\n' '{"profile":"Default","action":"replace-safari-from-chrome-once"}' >"$data/initial-import.json"
fi
cat >"$agent" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
<key>Label</key><string>$name</string>
<key>ProgramArguments</key><array><string>$app/Contents/MacOS/SafariBridge</string></array>
<key>RunAtLoad</key><true/>
<key>LimitLoadToSessionType</key><string>Aqua</string>
<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
<key>ThrottleInterval</key><integer>15</integer>
<key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
PLIST
plutil -lint "$agent"
launchctl bootstrap "$domain" "$agent"
launchctl print "$domain/$name" | grep -E 'state = |program = |pid = '
