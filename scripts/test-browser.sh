#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PLAYWRIGHT_BROWSERS_PATH="$PWD/.build/e2e/browsers"
mkdir -p .build/e2e
if [[ ! -x .build/e2e/node_modules/.bin/playwright ]]; then
  npm install --prefix .build/e2e --no-audit --ignore-scripts --no-fund playwright@1.66.0
fi
if [[ ! -x "$(node -e "process.stdout.write(require('./.build/e2e/node_modules/playwright').chromium.executablePath())")" ]]; then
  .build/e2e/node_modules/.bin/playwright install chromium --no-shell
fi
swiftc -DISOLATED_TEST -warnings-as-errors Mac/{Support,Identity,Bookmarks,Protocol,Inventory}.swift Host/main.swift -o .build/e2e/test-host
core=()
for f in Mac/*.swift; do
    [[ "$f" = "Mac/main.swift" || "$f" = "Mac/Dashboard.swift" ]] || core+=("$f")
done
swiftc -warnings-as-errors "${core[@]}" Tests/Fixtures.swift Tests/SyncTests.swift Tests/Browser/main.swift -o .build/e2e/test-engine
node Tests/chromium.cjs
