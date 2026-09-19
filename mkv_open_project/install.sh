#!/bin/bash
# Install/reinstall "MKV Quick Look" — press spacebar on a .mkv in Finder and
# it plays (video + audio + scrubber) right in the Quick Look panel.
#
# Everything is native Swift: a Matroska demuxer feeding CoreMedia sample
# buffers. No ffmpeg, no temp files, nothing written to disk.
#
# Requirements: macOS 14+ with Xcode Command Line Tools (swiftc, codesign).
# No paid Apple Developer account needed (ad-hoc signing).
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
ARCH="$(uname -m)"
TARGET="${ARCH}-apple-macos14.0"
APP="$HOME/Applications/MKV Quick Look.app"
APPEX="$APP/Contents/PlugIns/MkvQuickLook.appex"
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
SRC="$HERE/src/quicklook-extension"

echo "==> 1/5  Building host app  ->  $APP"
pluginkit -r "$APPEX" 2>/dev/null || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APPEX/Contents/MacOS"
cp "$HERE/src/app/Info.plist" "$APP/Contents/Info.plist"
swiftc -O -target "$TARGET" \
  -o "$APP/Contents/MacOS/MKV Quick Look" \
  "$HERE/src/app/main.swift" \
  -framework AppKit

echo "==> 2/5  Building audio helper (plays sound outside the QL sandbox)"
swiftc -O -target "$TARGET" \
  -o "$APP/Contents/MacOS/mkvql-audio-helper" \
  "$SRC/EBML.swift" "$SRC/MKVDemuxer.swift" "$SRC/CodecSetup.swift" \
  "$HERE/src/helper/AudioHelperProtocol.swift" "$HERE/src/helper/main.swift" \
  -framework AVFoundation -framework CoreMedia -framework AudioToolbox

echo "==> 3/5  Building Quick Look extension (native Swift MKV demuxer)"
cp "$SRC/Info.plist" "$APPEX/Contents/Info.plist"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT
clang -c -fobjc-arc -target "$TARGET" -o "$BUILD/ObjCShim.o" "$SRC/ObjCShim.m"
swiftc -O -parse-as-library -target "$TARGET" \
  -import-objc-header "$SRC/ObjCShim.h" \
  -o "$APPEX/Contents/MacOS/MkvQL" \
  "$SRC/EBML.swift" "$SRC/MKVDemuxer.swift" "$SRC/CodecSetup.swift" \
  "$SRC/PlayerEngine.swift" "$SRC/PlayerView.swift" "$SRC/PreviewViewController.swift" \
  "$SRC/AudioRelay.swift" "$HERE/src/helper/AudioHelperProtocol.swift" \
  "$BUILD/ObjCShim.o" \
  -framework Cocoa -framework Quartz -framework AVFoundation \
  -framework CoreMedia -framework AudioToolbox \
  -Xlinker -e -Xlinker _NSExtensionMain

echo "==> 4/5  Signing (ad-hoc; helper and extension first, then the app)"
codesign --force --sign - "$APP/Contents/MacOS/mkvql-audio-helper"
codesign --force --sign - --entitlements "$SRC/entitlements.plist" --timestamp=none "$APPEX"
codesign --force --sign - "$APP"

echo "==> 5/5  Registering (LaunchServices, Quick Look, audio-helper agent)"
"$LSREG" -f "$APP"
pluginkit -a "$APPEX" 2>/dev/null || true
AGENT_PLIST="$HOME/Library/LaunchAgents/local.mkvql.audiohelper.plist"
mkdir -p "$HOME/Library/LaunchAgents"
sed "s|__HELPER__|$APP/Contents/MacOS/mkvql-audio-helper|" \
  "$HERE/src/helper/agent.plist.template" > "$AGENT_PLIST"
launchctl bootout "gui/$(id -u)" "$AGENT_PLIST" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$AGENT_PLIST"
qlmanage -r >/dev/null 2>&1 || true
qlmanage -r cache >/dev/null 2>&1 || true
killall -9 quicklookd 2>/dev/null || true

echo ""
echo "Done. Select a .mkv in Finder and press the space bar."
echo "If nothing changes at first, run:  killall Finder"
