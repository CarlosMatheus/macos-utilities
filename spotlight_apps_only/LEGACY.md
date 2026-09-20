# Legacy Spotlight source-suppression script

For the new Command-Space → Applications-mode setup, use the [current README](README.md). This page documents the original `spotlight-apps-only.sh`, which remains unchanged and is not a strict apps-only solution.

A small Bash utility intended to make **macOS Tahoe 26 Spotlight behave primarily as an app launcher** by suppressing selected system results and content/actions from detected applications.

No installation, compiler, third-party packages, or background service is needed. The script changes the current user's Spotlight preferences and asks the Spotlight process to restart; it does not disable Spotlight indexing or delete files.

> This relies on internal preference keys and the Tahoe behavior described in the script, not a documented Apple scripting API. It does not check the macOS version, verify the resulting UI, or guarantee that every non-app result disappears. Preview before applying.

[Back to macOS Utilities](../README.md) · [Script](spotlight-apps-only.sh)

## Quick start

From the repository root, enter this folder and inspect the proposed changes:

```sh
cd spotlight_apps_only
/bin/bash spotlight-apps-only.sh --list
/bin/bash spotlight-apps-only.sh --status
```

Both commands are read-only. `--list` computes what the next apply would suppress; `--status` reads the current suppression preference. They can differ.

When you are ready to change your settings:

```sh
/bin/bash spotlight-apps-only.sh apply
```

Then reopen Spotlight, try an app name, and inspect the stored rules:

```sh
defaults read com.apple.Spotlight EnabledPreferenceRules
```

Use your normal macOS account, **not `sudo`**. Preferences and the backup path belong to the invoking user. `/bin/bash` is used explicitly because the script requires Bash arrays and process substitution; do not run it with `sh`.

## Commands

Run these from this folder:

| Command | Effect | Changes settings? |
| --- | --- | --- |
| `/bin/bash spotlight-apps-only.sh --list` | Preview the newly computed suppression set | No |
| `/bin/bash spotlight-apps-only.sh --status` | Read the current `EnabledPreferenceRules` value | No |
| `/bin/bash spotlight-apps-only.sh --help` | Print the script's comment-based help | No |
| `/bin/bash spotlight-apps-only.sh apply` | Replace the rules with the computed set, then request a Spotlight restart | Yes |
| `/bin/bash spotlight-apps-only.sh --revert` | Delete the entire rules key, then request a Spotlight restart | Yes |

**Running with no argument also applies changes.** The aliases `list`, `status`, `revert`, and `-h` are accepted. There is no `--apply` option. Only the first argument is interpreted; additional arguments are ignored, so do not combine modes on one command line.

## How the suppression set is built

Every `apply` and `--list` recomputes a sorted, deduplicated union of:

1. Five fixed system-category tokens.
2. Bundle IDs present in **both** Spotlight's registered content-source list and the detected installed-app list.
3. Existing suppressed entries whose names start with `FileProvider.`.

### Fixed categories

| Token | Intended target |
| --- | --- |
| `Custom.relatedContents` | Related/suggested content |
| `System.files` | Files/document results |
| `System.folders` | Folder results |
| `System.iphoneApps` | iPhone app results |
| `System.menuItems` | Menu-item actions/results |

The Applications category is deliberately not added to this fixed list. The intended distinction is to hide app-provided content/actions while retaining app launching. The script does **not** explicitly enable Applications if you previously disabled that category.

### Application discovery

The script reads `CSReceiverBundleIdentifierState` from the `com.apple.corespotlightui` preference domain to find registered content sources. It separately queries `mdfind` for application bundles and reads their `CFBundleIdentifier` values.

The path filters accept apps directly inside `/Applications` and `/System/Applications`, plus their `Utilities` subfolders. They also accept apps beneath `~/Applications` while excluding apps nested inside another `.app` bundle. The home-folder wildcard can include ordinary subfolders; the system-wide filters are more restrictive.

Apps elsewhere—for example, a build inside this repository—are outside those filters. Discovery depends on Spotlight's metadata index and the content-source registry: merely installing an app does not guarantee it is already visible to both queries.

There is **no ongoing watcher**. After installing apps or changing their registrations, preview and apply again if needed. Reapplying replaces the complete rules array; it does not append only the new entries or skip an unchanged write.

### Existing rules

Only previously suppressed `FileProvider.*` entries are explicitly carried forward. Other old entries survive only if they are part of the newly computed set. Applying can therefore remove some earlier manual suppressions. Newly registered cloud providers are not automatically added just because they exist.

Despite the name `EnabledPreferenceRules`, this script treats presence in that array as **suppression**. That interpretation is specific to the implementation's targeted behavior. It never writes `DisabledUTTypes` or the content-source registry.

## Changes and scope

An apply attempts to copy the original preference file if eligible, writes `com.apple.Spotlight` → `EnabledPreferenceRules`, and calls `killall Spotlight`. A revert deletes that one key and makes the same restart request. Restart errors are ignored.

The script does not install a LaunchAgent, change the Spotlight shortcut, rebuild/disable the index, configure Search Privacy exclusions, clear search history, or toggle Clipboard Search. It makes no network requests itself, but it is **not** a privacy boundary or a guarantee that Spotlight cannot expose other content.

For manual category controls, use **System Settings → Spotlight**. Apple documents the Results from Apps/System controls and separate Clipboard Search and Search Privacy settings in its [Spotlight settings guide](https://support.apple.com/guide/mac-help/spotlight-settings-on-mac-mchl54d95e8a/26/mac/26). That guide describes the supported UI, not a guarantee about this script's internal keys.

## Backup and undo

### Backup behavior

Before applying, the script attempts this copy if the source file exists and no regular backup file is already present:

```text
Source: ~/Library/Preferences/com.apple.Spotlight.plist
Backup: ~/.spotlight-prefs-backup.plist
```

This is a copy of the **whole on-disk preference file**, not just the suppression key and not an export of freshly synchronized preferences. An existing backup is left untouched, not refreshed on later applies. If the source file does not exist, no backup is created. The backup is not automatically removed.

Crucially, a failed backup does **not** prevent the preference write. Confirm that a usable backup exists yourself if preserving the original choices matters. Treat it as personal configuration and keep it out of Git.

These commands inspect the backup without restoring anything:

```sh
plutil -lint "$HOME/.spotlight-prefs-backup.plist"
plutil -p "$HOME/.spotlight-prefs-backup.plist"
```

### Re-enable suppressed sources

```sh
/bin/bash spotlight-apps-only.sh --revert
```

**Revert is a reset of this rules key, not restoration of your previous selections.** It clears all entries—including ones that predated the script and the `FileProvider.*` entries preserved by apply. It never reads the backup. Other Spotlight settings or restrictions can still affect which results appear, so the printed “all sources re-enabled” message is not a complete verification.

There is no exact-restore command. To recover specific previous category choices, inspect the backup and adjust Spotlight settings deliberately. Replacing/importing the entire old preference domain could also overwrite unrelated settings changed since the backup, so that is not presented here as a routine undo step.

Deleting or moving the script does not undo applied preferences. Use revert or the Spotlight settings UI first if you want to change them back.

## Known limitations and troubleshooting

| Symptom | Explanation / next step |
| --- | --- |
| `--list` shows only the five fixed tokens | That may be valid, but app discovery may also have failed. The empty-list guard cannot catch this because the fixed tokens are always included. |
| A new app's content still appears | It may not yet be indexed/registered, may be outside the allowed paths, or may use a source not covered by the script. Recheck `--list` before applying again. |
| “Applied” prints, but nothing changes | The script does not check the write result or read it back. Inspect the preference directly with `defaults read`, then verify the actual Spotlight UI. |
| “Not set” / “Nothing to revert” appears unexpectedly | Read/delete errors are treated like a missing key. Run the corresponding read directly to see unsuppressed error output. |
| Apps themselves do not appear | Check that Applications is enabled in Spotlight settings. The script does not explicitly enable it or repair the metadata index. |
| Some non-app results remain | The script covers a computed set of sources, not every Spotlight feature. Check separate settings and whether internal behavior changed after a macOS update. |
| The original selection did not return after revert | Expected: revert deletes the key rather than loading the backup. Review the backup and restore individual choices manually. |

The script uses `set -uo pipefail`, **not** `set -e`. Several errors are intentionally hidden, and process-substitution failures are not explicitly checked. Its final success message and exit status alone are therefore insufficient evidence of a complete backup, successful discovery, or a successful settings change. These are limitations of the current script, not changes made by this documentation.

## Safe development checks

Check syntax without executing the script or accessing Spotlight preferences:

```sh
/bin/bash -n spotlight-apps-only.sh
```

There is currently no automated behavior test suite in this folder. `--list` and `--status` are read-only inspection modes, not simulations of write/restart success. Testing `apply` or `--revert` against the real system changes the invoking user's preferences.
