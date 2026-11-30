#!/bin/bash
# Builds an ad-hoc-signed "Floating Timer.app" inside build/. Installs nothing.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$PROJECT_DIR/build"
APP_DIR="$BUILD_DIR/Floating Timer.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$BUILD_DIR/module-cache"
cp "$PROJECT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"

xcrun swiftc -swift-version 5 -O -target "$(uname -m)-apple-macos13.0" \
    -module-cache-path "$BUILD_DIR/module-cache" \
    "$PROJECT_DIR"/Sources/*.swift \
    -framework AppKit -framework CoreText \
    -o "$APP_DIR/Contents/MacOS/FloatingTimer"

# The icon is drawn at build time, so no binary artwork lives in the repository.
xcrun swiftc -swift-version 5 -module-cache-path "$BUILD_DIR/module-cache" \
    "$PROJECT_DIR/Tools/make_icon.swift" -framework AppKit -o "$BUILD_DIR/make_icon"
rm -rf "$BUILD_DIR/AppIcon.iconset"
"$BUILD_DIR/make_icon" "$BUILD_DIR/AppIcon.iconset"
iconutil -c icns "$BUILD_DIR/AppIcon.iconset" -o "$APP_DIR/Contents/Resources/AppIcon.icns"

codesign --force --sign - --options runtime "$APP_DIR"
codesign --verify --strict "$APP_DIR"
echo "Built $APP_DIR"
