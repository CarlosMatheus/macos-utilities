#!/bin/bash
# Builds the app, copies it to ~/Applications, and opens it. Nothing else is
# installed: no login item, no background service, no file associations.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUNDLE_ID="local.macos-utilities.floating-timer"
SOURCE_APP="$PROJECT_DIR/build/Floating Timer.app"
INSTALLED_APP="$HOME/Applications/Floating Timer.app"

bash "$PROJECT_DIR/build.sh"

if [ -e "$INSTALLED_APP" ]; then
    existing="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INSTALLED_APP/Contents/Info.plist" 2>/dev/null || true)"
    if [ "$existing" != "$BUNDLE_ID" ]; then
        echo "Refusing to replace $INSTALLED_APP: it is not this utility (bundle id: ${existing:-unknown})." >&2
        exit 1
    fi
    # Quit a running copy so the replacement is the one that opens.
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    rm -rf "$INSTALLED_APP"
fi

mkdir -p "$HOME/Applications"
ditto "$SOURCE_APP" "$INSTALLED_APP"
codesign --verify --strict "$INSTALLED_APP"
echo "Installed $INSTALLED_APP"
open "$INSTALLED_APP"
