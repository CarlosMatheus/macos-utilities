#!/bin/bash
# Offline logic tests: a hand-driven clock, no window, no sound, no settings changes.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$PROJECT_DIR/build/module-cache"
xcrun swiftc -swift-version 5 -module-cache-path "$PROJECT_DIR/build/module-cache" \
    "$PROJECT_DIR/Sources/Core.swift" "$PROJECT_DIR/Tests/main.swift" \
    -o "$PROJECT_DIR/build/tests"
"$PROJECT_DIR/build/tests"
