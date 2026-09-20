# Spotlight Apps Only

Make **⌘Space open Spotlight's native Applications view** so you can type an app name and launch it, without mixed file, mail, action, or web results in that search mode.

The [spotlight-apps-shortcut.py](spotlight-apps-shortcut.py) script routes the shortcut directly to the native Apps action. It does not try to maintain an ever-growing list of excluded content sources. No background process, third-party package, Accessibility permission, or replacement launcher is required.

**Scope:** this changes what ⌘Space opens. It does not remove Spotlight's other modes, prevent deliberately switching modes, or make every Spotlight entry point apps-only. The menu-bar Spotlight button and other shortcuts remain separate. This is an app-launching workflow, not a security or privacy restriction.

[Back to macOS Utilities](../README.md)

## Requirements and compatibility

- macOS 26 or 27, with Apple's `/System/Applications/Apps.app` present.
- Python 3.9 or later, standard library only; no `pip install` step. Python must already be available on the Mac.
- Run as your normal logged-in desktop user, not `sudo` or root.

The native shortcut IDs and activation/verification APIs are internal macOS interfaces. The script checks the OS major version, Apps bundle identity, API availability, conflicts, saved values, and active bindings; it refuses unsupported versions rather than guessing.

Apply and stored/active-binding verification pass on the development Mac running **macOS 27.0**, and the user has confirmed the shortcut works. The automated suite uses simulated preferences and does not apply real shortcuts. Live restore still needs to be checked; macOS 26 has not been live-tested here.

## Set up Command-Space

From the repository root:

```sh
cd spotlight_apps_only
python3 spotlight-apps-shortcut.py plan
python3 spotlight-apps-shortcut.py status
```

These commands are read-only and do not create a backup directory. Review the plan, then explicitly apply:

```sh
python3 spotlight-apps-shortcut.py apply
```

Apply does the following:

1. Check for conflicting system shortcuts and read the original bindings.
2. Create a private, durable backup before changing anything.
3. Disable the general Spotlight hotkey and assign ⌘Space to the native Apps hotkey.
4. Read the preferences back, request macOS to activate them, and check the active WindowServer bindings.

After success, press **⌘Space** and type an app name. The initial layout is Apple's Apps browser, not the empty general-search panel. As a negative check, type a calculation or a document name and confirm the search remains in Applications mode rather than showing mixed content.

If the active bindings cannot be confirmed, the script exits with an error even if preferences were saved. Keep the backup; log out/in and check `status`, or use `restore`. Do not equate a preferences write with a successful live shortcut change.

## Commands

Run from this folder:

| Command | Behavior |
| --- | --- |
| `python3 spotlight-apps-shortcut.py` | Show help; no reads or writes to preferences |
| `python3 spotlight-apps-shortcut.py plan` | Check compatibility/conflicts and describe the proposed changes |
| `python3 spotlight-apps-shortcut.py status` | Compare stored and active shortcut bindings |
| `python3 spotlight-apps-shortcut.py apply` | Back up, configure, activate, and verify the shortcut |
| `python3 spotlight-apps-shortcut.py restore` | Restore and verify the original two entries, preserving other shortcuts |
| `python3 spotlight-apps-shortcut.py open` | Open Apple's Apps view once, without changing shortcut settings |

The `open` command uses the native Apps launcher, so it can toggle the view if it is already visible. It is useful for trying the interface before applying a permanent shortcut change. Unknown commands or extra arguments are rejected. Failures return a nonzero exit status.

## What changes

Only two entries within `com.apple.symbolichotkeys` → `AppleSymbolicHotKeys` are changed:

| Entry | Role | Applied value |
| --- | --- | --- |
| `64` | General Spotlight search | `enabled = false`; existing parameters retained |
| `160` | Native Apps action, historically Launchpad | Enabled with parameters `[32, 49, 1048576]`: Space character, Space key code, Command modifier |

On current macOS, the native Apps launcher is the entry point to Spotlight's app browser. Apple documents Applications browse mode as the way to search apps, including the in-Spotlight **⌘1** shortcut. See [Apple's Spotlight filtering guide](https://support.apple.com/guide/mac-help/narrow-search-results-in-spotlight-mchl4d69efd3/mac). The hotkey remapping is this tool's implementation, not an Apple-documented configuration API.

The script uses CoreFoundation preferences APIs to update a single preference key. It preserves unrelated shortcut entries and all other keys in that domain. It does not write Spotlight result-category preferences, disable indexing, change Search Privacy, install a service, or synthesize keystrokes.

Conflict checks cover explicit saved system shortcuts and readable active system shortcut IDs 0–1023. They cannot detect every app-specific/global shortcut registered by third-party software. Do not edit Keyboard Shortcuts concurrently while applying/restoring; the tool rechecks the snapshot before writing, but macOS does not provide it a cross-process transaction lock.

## Backup and exact restore

The active backup is stored at:

```text
~/Library/Application Support/macOS Utilities/Spotlight Apps Only/shortcut-backup.plist
```

The state directory is private (`0700`); files are owner-only (`0600`). Backup creation is exclusive, checked, and flushed before the preference write. Symlinked state paths and shared/hard-linked backup files are refused. A file lock serializes instances of this tool.

The backup records the original presence/value of entries `64` and `160`, whether the overall preference key existed, and the original active bindings. This matters because an absent entry means “use the system default,” which is different from explicitly disabling it.

Undo with:

```sh
python3 spotlight-apps-shortcut.py restore
```

Restore removes overrides that were originally absent and reinstates entries that existed. Other shortcuts—including unrelated changes made since apply—are kept. If either owned shortcut has been edited to an unexpected value in the meantime, restoration stops rather than overwriting that edit.

After successful readback and active-binding verification, the backup is retained under a unique `shortcut-backup-restored-….plist` name. A later apply can then capture a fresh original state. Reapplying while configured reuses the active backup; it never replaces the original with the already-modified settings.

There is no automatic rollback on a write/activation failure. A nonzero exit may mean the preferences changed but could not be activated or confirmed. The backup remains available for recovery. Inspect the error, use `status`, and restore if appropriate. A partial backup from a disk failure is rejected, not silently reused.

## Legacy script: deprecated and removed

The original `spotlight-apps-only.sh` and its `LEGACY.md` guide have been removed. The Bash script suppressed a computed list of Spotlight content sources, but could not guarantee apps-only results. Its backup/write failures could go unnoticed, and its `--revert` command reset the suppression key rather than restoring previous choices. Use `spotlight-apps-shortcut.py` instead.

The original files remain recoverable from Git history in commit `dacd9df` (`Add native Spotlight apps-only shortcut utility`). For example, inspect the former guide without restoring or running the script:

```sh
git show dacd9df:spotlight_apps_only/LEGACY.md
```

Removing the old script does **not** undo its preference changes. The current script does not apply, clear, or restore `com.apple.Spotlight` → `EnabledPreferenceRules`. Its `restore` command restores only the keyboard shortcuts; it never reads the old `~/.spotlight-prefs-backup.plist` backup. Do not confuse the two backups or undo commands.

No cleanup of the old suppression settings is required to use the new shortcut. If you want to change those result-category choices, review them in **System Settings → Spotlight**. Keep any legacy backup for reference; importing the whole old preference domain could overwrite unrelated settings changed since that backup.

## Troubleshooting

- **Command-Space still opens mixed search:** run `status`. If preferences are configured but not active, log out/in and check again. Also check whether another launcher has captured Command-Space.
- **Another shortcut already uses Command-Space:** resolve that conflict explicitly in Keyboard Shortcuts, then preview again. This tool does not silently disable unrelated shortcuts.
- **Apps-only mappings already exist without a backup:** the tool cannot infer the original state and refuses to adopt it as a restorable installation. Check your current Keyboard Shortcuts manually.
- **Restore refuses a changed entry:** one of the two owned shortcuts no longer matches either the saved original or the tool's applied value. Review the intervening edit; there is no force-overwrite option.
- **An app is missing from Apps view:** this tool changes the entry point, not indexing or application discovery. Check that the app is installed/indexed and inspect Spotlight's settings separately.
- **A macOS update breaks compatibility:** retain the backup and report the OS version/error. Do not bypass the checks or assume private IDs/APIs are stable.
- **Other result types appear after changing tabs/modes:** expected; this is not a lock on Spotlight's interface. Applications mode is the scope used when launching through the configured ⌘Space shortcut.

## Offline tests

From this folder:

```sh
python3 -m unittest discover -s tests -v
```

Tests use temporary backup files and fake preference/activation objects. They cover preservation of unrelated shortcuts, absent/default entries, conflicts, concurrent changes, backup permissions and failures, exact restore, failed activation/readback, safe reapply, and no-argument help. They do not alter macOS preferences or send keys.
