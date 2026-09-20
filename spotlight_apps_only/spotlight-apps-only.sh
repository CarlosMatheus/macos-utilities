#!/usr/bin/env bash
#
# spotlight-apps-only.sh — restrict macOS 26 (Tahoe) Spotlight to app launching.
#
# Each "apply" DYNAMICALLY re-computes which result sources to suppress, so apps
# installed since the last run are picked up automatically. "revert" wipes the
# whole suppression list, so every source (including new apps) comes back on.
#
# How it works on Tahoe:
#   * Unchecking a Spotlight "Search results" category writes the source's
#     identifier into  com.apple.Spotlight -> EnabledPreferenceRules  (an array;
#     each entry present = that source is hidden). `DisabledUTTypes` is unused.
#   * The universe of app content-sources lives in
#     com.apple.corespotlightui -> CSReceiverBundleIdentifierState  (bundle IDs
#     that have registered Spotlight content — third-party apps self-register here).
#
# Suppress set = fixed system categories
#              + (content-source registry  ∩  user-facing installed apps)
#              + any existing FileProvider.* entries (preserved)
# Apps still LAUNCH because the "Applications" category is governed separately;
# these rules only hide each source's *content/actions*.
#
# Usage:
#   ./spotlight-apps-only.sh            # apply (apps-only), auto-detecting new apps
#   ./spotlight-apps-only.sh --list     # preview the computed set, change nothing
#   ./spotlight-apps-only.sh --status   # show what is currently suppressed (live)
#   ./spotlight-apps-only.sh --revert   # re-enable ALL sources (incl. new apps)
#
# First apply backs up your original prefs to ~/.spotlight-prefs-backup.plist
#
set -uo pipefail

DOMAIN="com.apple.Spotlight"
UI_DOMAIN="com.apple.corespotlightui"
KEY="EnabledPreferenceRules"
PLIST="$HOME/Library/Preferences/com.apple.Spotlight.plist"
BACKUP="$HOME/.spotlight-prefs-backup.plist"

# Fixed, non-app categories (Files, Folders, Siri-suggested related content, etc.)
SYSTEM_TOKENS=(
  "Custom.relatedContents"
  "System.files"
  "System.folders"
  "System.iphoneApps"
  "System.menuItems"
)

# Bundle IDs registered as Spotlight content sources, sorted & unique.
receivers() {
  defaults read "$UI_DOMAIN" CSReceiverBundleIdentifierState 2>/dev/null \
    | awk -F'"' 'NF>=3{print $2}' | sort -u
}

# Bundle IDs of user-facing apps (top-level .app in the Applications folders).
user_app_ids() {
  mdfind -0 'kMDItemContentType=="com.apple.application-bundle"' 2>/dev/null \
    | while IFS= read -r -d '' p; do
        # only a top-level .app under a real Applications dir (skip nested helpers)
        if [[ "$p" =~ ^(/System)?/Applications/(Utilities/)?[^/]+\.app$ ]] \
           || [[ "$p" == "$HOME/Applications/"*.app && "$p" != *.app/*.app ]]; then
          defaults read "$p/Contents/Info" CFBundleIdentifier 2>/dev/null
        fi
      done | grep -v '^$' | sort -u
}

# Existing FileProvider.* suppressions to preserve (e.g. cloud-drive content).
existing_fileproviders() {
  defaults read "$DOMAIN" "$KEY" 2>/dev/null \
    | awk -F'"' 'NF>=3{print $2}' | grep '^FileProvider\.' || true
}

# The full set to suppress, one per line, deduped.
compute_suppress_set() {
  {
    printf '%s\n' "${SYSTEM_TOKENS[@]}"
    comm -12 <(receivers) <(user_app_ids)
    existing_fileproviders
  } | grep -v '^$' | sort -u
}

restart_spotlight() { killall Spotlight 2>/dev/null || true; }

load_into_array() {  # $1 = function name -> populates global ARR (bash 3.2 safe)
  ARR=()
  local line
  while IFS= read -r line; do ARR+=("$line"); done < <("$1")
}

apply() {
  if [[ ! -f "$BACKUP" && -f "$PLIST" ]]; then
    cp "$PLIST" "$BACKUP" && echo "Backed up original prefs -> $BACKUP"
  fi
  load_into_array compute_suppress_set
  if [[ ${#ARR[@]} -eq 0 ]]; then
    echo "Refusing to write an empty suppression list (enumeration failed)." >&2
    exit 1
  fi
  defaults write "$DOMAIN" "$KEY" -array "${ARR[@]}"
  restart_spotlight
  echo "Applied: Spotlight restricted to Applications. (${#ARR[@]} sources suppressed)"
}

list() {
  load_into_array compute_suppress_set
  echo "Would suppress ${#ARR[@]} sources:"
  printf '  %s\n' "${ARR[@]}"
}

revert() {
  defaults delete "$DOMAIN" "$KEY" 2>/dev/null \
    && echo "Reverted: all Spotlight sources re-enabled (including new apps)." \
    || echo "Nothing to revert ($KEY not set)."
  restart_spotlight
}

status() {
  echo "Currently suppressed ($DOMAIN -> $KEY):"
  defaults read "$DOMAIN" "$KEY" 2>/dev/null || echo "  (not set — all sources enabled)"
}

case "${1:-apply}" in
  apply|"")        apply ;;
  --list|list)     list ;;
  --status|status) status ;;
  --revert|revert) revert ;;
  -h|--help)       grep '^#' "$0" | sed 's/^# \{0,1\}//' ;;
  *) echo "Unknown option: $1" >&2
     echo "Usage: $0 [--list | --status | --revert | --help]" >&2
     exit 1 ;;
esac
