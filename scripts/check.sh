#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
minimum="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Mac/Info.plist)"
target="$(uname -m)-apple-macosx$minimum"
for script in scripts/*.sh; do bash -n "$script"; done
swiftc -target "$target" -swift-version 5 -warnings-as-errors -typecheck Mac/*.swift
scripts/test-mac.sh --large

python3 Tests/cloud_audit.py
