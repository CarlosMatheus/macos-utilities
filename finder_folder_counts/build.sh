#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$PROJECT_DIR/build"
APP_DIR="$BUILD_DIR/Folder Counts.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$BUILD_DIR/module-cache"
cp "$PROJECT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$PROJECT_DIR/README.md" "$APP_DIR/Contents/Resources/README.md"
xcrun swiftc -swift-version 5 -O -target "$(uname -m)-apple-macos13.0" \
    -module-cache-path "$BUILD_DIR/module-cache" \
    "$PROJECT_DIR"/Sources/*.swift \
    -framework AppKit -framework CoreServices -framework ApplicationServices \
    -o "$APP_DIR/Contents/MacOS/FolderCounts"
codesign --force --sign - --options runtime --entitlements "$PROJECT_DIR/entitlements.plist" "$APP_DIR"
codesign --verify --strict "$APP_DIR"
echo "Built $APP_DIR"
