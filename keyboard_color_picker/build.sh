#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app_bundle="$PWD/Keyboard Color.app"
mkdir -p "$app_bundle/Contents/MacOS" "$app_bundle/Contents/Resources" "$PWD/build/ModuleCache"
/usr/bin/clang -O2 -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min=13.0 \
  -framework IOKit -framework CoreFoundation native/keyboard-hid.c \
  -o "$app_bundle/Contents/MacOS/keyboard-hid"
/usr/bin/xcrun swiftc -O -swift-version 5 -module-cache-path "$PWD/build/ModuleCache" \
  -framework AppKit -framework WebKit native/App.swift -o "$app_bundle/Contents/MacOS/KeyboardColor"
cp Info.plist "$app_bundle/Contents/Info.plist"
cp ui/index.html ui/styles.css ui/timers.css ui/brightness.css ui/autosave.css ui/color.js ui/scheduler.js ui/timers.js ui/brightness.js ui/autosave.js ui/app.js "$app_bundle/Contents/Resources/"
/usr/bin/codesign --force --sign - "$app_bundle/Contents/MacOS/keyboard-hid"
/usr/bin/codesign --force --sign - "$app_bundle"
printf 'Built %s\n' "$app_bundle"
