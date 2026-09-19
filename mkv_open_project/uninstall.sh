#!/bin/bash
# Remove "MKV Quick Look" (the host app and its Quick Look extension).
set -e
APP="$HOME/Applications/MKV Quick Look.app"
APPEX="$APP/Contents/PlugIns/MkvQuickLook.appex"

pluginkit -r "$APPEX" 2>/dev/null || true
AGENT_PLIST="$HOME/Library/LaunchAgents/local.mkvql.audiohelper.plist"
launchctl bootout "gui/$(id -u)" "$AGENT_PLIST" 2>/dev/null || true
rm -f "$AGENT_PLIST"
rm -rf "$APP"
qlmanage -r >/dev/null 2>&1 || true
qlmanage -r cache >/dev/null 2>&1 || true
killall -9 quicklookd 2>/dev/null || true

echo "Removed. Spacebar on .mkv files is back to the macOS default."
