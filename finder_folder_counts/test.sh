#!/bin/bash
# Only synthetic temporary folders; no Finder calls or preference changes.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$PROJECT_DIR/build/module-cache"
xcrun swiftc -swift-version 5 -module-cache-path "$PROJECT_DIR/build/module-cache" \
    "$PROJECT_DIR/Sources/Core.swift" "$PROJECT_DIR/Sources/Scanner.swift" \
    "$PROJECT_DIR/Sources/Finder.swift" "$PROJECT_DIR/Sources/Watcher.swift" "$PROJECT_DIR/Sources/VisibleRows.swift" "$PROJECT_DIR/Tests/main.swift" \
    -framework AppKit -framework CoreServices -framework ApplicationServices -o "$PROJECT_DIR/build/tests"
"$PROJECT_DIR/build/tests"
