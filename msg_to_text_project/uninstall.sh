#!/bin/bash
# Remove everything installed by install.sh.
# Note: this does NOT re-assign the default app for .msg. To make Outlook (or
# anything else) the default again, use Finder > Get Info > Open With > Change All
# on any .msg file.
set +e
APP="$HOME/Applications/Open MSG as Text.app"
APPEX="$APP/Contents/PlugIns/MsgQuickLook.appex"

echo "==> unregister + remove Quick Look extension"
pluginkit -r "$APPEX" 2>/dev/null

echo "==> remove the app"
rm -rf "$APP"

echo "==> remove the right-click Quick Action"
rm -rf "$HOME/Library/Services/Open .msg as Text.workflow"

echo "==> remove the parser"
rm -f "$HOME/.local/bin/msg-to-text.py"

echo "==> refresh Services + Quick Look"
/System/Library/CoreServices/pbs -flush 2>/dev/null
qlmanage -r >/dev/null 2>&1
qlmanage -r cache >/dev/null 2>&1
killall -9 quicklookd 2>/dev/null
killall Finder 2>/dev/null

echo "Done."
