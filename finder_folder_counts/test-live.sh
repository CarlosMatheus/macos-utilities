#!/bin/bash
# Explicit real Finder automation. Uses disposable fixtures, not your documents.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ "${1:-}" != "--run" ] || [ "$#" -ne 1 ]; then
    echo "Usage: bash test-live.sh --run"
    echo "This tests real Finder comments on temporary fixtures and enables Comments in open List-view windows."
    exit 2
fi
mkdir -p "$PROJECT_DIR/build/module-cache"
xcrun swiftc -swift-version 5 -module-cache-path "$PROJECT_DIR/build/module-cache" \
    "$PROJECT_DIR/Sources/Core.swift" "$PROJECT_DIR/Sources/Scanner.swift" \
    "$PROJECT_DIR/Sources/Finder.swift" "$PROJECT_DIR/Tests/Live/main.swift" \
    -framework AppKit -o "$PROJECT_DIR/build/live-tests"
"$PROJECT_DIR/build/live-tests" --run
