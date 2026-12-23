#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
core=()
for f in Mac/*.swift; do
    [[ "$f" = "Mac/main.swift" || "$f" = "Mac/Dashboard.swift" ]] || core+=("$f")
done
swiftc -O -DTESTING -swift-version 5 -warnings-as-errors "${core[@]}" Tests/*.swift -o .build/bridge-tests
.build/bridge-tests "$@"
node --check Extension/bridge.js
node --check Extension/popup.js
node Tests/extension.cjs "$(cat .build/test.hash)"
