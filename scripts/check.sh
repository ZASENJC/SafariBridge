#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
for script in scripts/*.sh; do bash -n "$script"; done
swiftc -swift-version 5 -warnings-as-errors -typecheck Mac/*.swift
scripts/test-mac.sh --large

python3 Tests/cloud_audit.py
