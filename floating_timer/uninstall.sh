#!/bin/bash
# Quits the app, removes the installed copy, and deletes its saved preferences
# (mode, timer length, alarm sound, window position). The build/ folder stays.
set -euo pipefail
BUNDLE_ID="local.macos-utilities.floating-timer"
INSTALLED_APP="$HOME/Applications/Floating Timer.app"

osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true

if [ -e "$INSTALLED_APP" ]; then
    existing="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INSTALLED_APP/Contents/Info.plist" 2>/dev/null || true)"
    if [ "$existing" != "$BUNDLE_ID" ]; then
        echo "Refusing to remove $INSTALLED_APP: it is not this utility (bundle id: ${existing:-unknown})." >&2
        exit 1
    fi
    rm -rf "$INSTALLED_APP"
    echo "Removed $INSTALLED_APP"
else
    echo "No installed copy at $INSTALLED_APP"
fi

defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
echo "Removed saved preferences for $BUNDLE_ID"
