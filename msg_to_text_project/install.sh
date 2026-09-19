#!/bin/bash
# Install/reinstall the msg-to-text tools (parser, right-click Quick Action,
# double-click default app, and the Quick Look preview extension).
#
# Requirements: macOS + Xcode Command Line Tools (python3, swiftc, codesign).
# No paid Apple Developer account needed (ad-hoc signing).
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
ARCH="$(uname -m)"
BID="local.msgtotext.opener"
APP="$HOME/Applications/Open MSG as Text.app"
APPEX="$APP/Contents/PlugIns/MsgQuickLook.appex"
QA="$HOME/Library/Services/Open .msg as Text.workflow"
PB="/usr/libexec/PlistBuddy"
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

echo "==> 1/5  Parser  ->  ~/.local/bin/msg-to-text.py"
mkdir -p "$HOME/.local/bin"
cp "$HERE/src/msg-to-text.py" "$HOME/.local/bin/msg-to-text.py"
chmod +x "$HOME/.local/bin/msg-to-text.py"

echo "==> 2/5  Right-click Quick Action"
rm -rf "$QA"
mkdir -p "$QA/Contents"
cp "$HERE/src/quick-action/Info.plist"     "$QA/Contents/Info.plist"
cp "$HERE/src/quick-action/document.wflow" "$QA/Contents/document.wflow"
/System/Library/CoreServices/pbs -flush 2>/dev/null || true

echo "==> 3/5  Double-click app  ->  ~/Applications/Open MSG as Text.app"
rm -rf "$APP"
mkdir -p "$HOME/Applications"
osacompile -o "$APP" "$HERE/src/app/open-msg-as-text.applescript"
PL="$APP/Contents/Info.plist"
$PB -c "Set :CFBundleIdentifier $BID" "$PL" 2>/dev/null || $PB -c "Add :CFBundleIdentifier string $BID" "$PL"
$PB -c "Set :CFBundleName Open MSG as Text" "$PL" 2>/dev/null || $PB -c "Add :CFBundleName string Open MSG as Text" "$PL"
$PB -c "Delete :CFBundleDocumentTypes" "$PL" 2>/dev/null || true
$PB -c "Add :CFBundleDocumentTypes array" "$PL"
$PB -c "Add :CFBundleDocumentTypes:0 dict" "$PL"
$PB -c "Add :CFBundleDocumentTypes:0:CFBundleTypeName string Outlook Message" "$PL"
$PB -c "Add :CFBundleDocumentTypes:0:CFBundleTypeRole string Viewer" "$PL"
$PB -c "Add :CFBundleDocumentTypes:0:LSHandlerRank string Alternate" "$PL"
$PB -c "Add :CFBundleDocumentTypes:0:LSItemContentTypes array" "$PL"
$PB -c "Add :CFBundleDocumentTypes:0:LSItemContentTypes:0 string com.microsoft.outlook.msg" "$PL"

echo "==> 4/5  Quick Look extension (Swift, ad-hoc signed)"
mkdir -p "$APPEX/Contents/MacOS"
cp "$HERE/src/quicklook-extension/Info.plist" "$APPEX/Contents/Info.plist"
swiftc -parse-as-library -O -target "${ARCH}-apple-macos12" \
  -o "$APPEX/Contents/MacOS/MsgQL" \
  "$HERE/src/quicklook-extension/MsgParser.swift" \
  "$HERE/src/quicklook-extension/PreviewViewController.swift" \
  -framework Cocoa -framework Quartz \
  -Xlinker -e -Xlinker _NSExtensionMain
# Sign inner extension (with entitlements) first, then seal the app (no --deep).
codesign --force --sign - --entitlements "$HERE/src/quicklook-extension/entitlements.plist" --timestamp=none "$APPEX"
codesign --force --sign - "$APP"

echo "==> 5/5  Register everything + set default handler for .msg"
"$LSREG" -f "$APP"
pluginkit -a "$APPEX" 2>/dev/null || true
python3 "$HERE/src/set-default-handler.py" com.microsoft.outlook.msg "$BID" || \
  echo "    (could not auto-set default; use Finder > Get Info > Open With > Change All)"
qlmanage -r >/dev/null 2>&1 || true
qlmanage -r cache >/dev/null 2>&1 || true
killall -9 quicklookd 2>/dev/null || true

echo ""
echo "Done. If Finder still shows old icons/menus, run:  killall Finder"
echo "Test:  right-click a .msg, double-click a .msg, or select one and press spacebar."
