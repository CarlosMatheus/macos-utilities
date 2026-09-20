# Folder Counts

A native macOS menu-bar helper that puts recursive item counts in Finder's existing **Comments** column. It starts at login, follows the folders you browse, and updates its own comment text without replacing your notes.

This is **not a custom Finder column**. The column remains named Comments. Counts are cached snapshots, not guaranteed instantaneous or identical to Get Info. No Finder injection, disabled security protections, third-party packages, or network service is involved.

[Back to macOS Utilities](../README.md)

## Install

Requires macOS 13+ and Apple's Command Line Tools to build (`xcrun swiftc`, `codesign`). The app uses only system frameworks at runtime. Older supported OS versions require their own live compatibility testing.

Verified on **macOS 27.0 (26A428)**: native build/signature, automated tests (including actual filesystem notifications), real Finder comment updates and exact cleanup, List-view column automation, and an installed/running LaunchAgent. A logout/reboot cycle has not been exercised as part of these checks.

From this folder:

```sh
bash test.sh
bash install.sh
```

The installer builds an ad-hoc-signed app, installs it at `~/Applications/Folder Counts.app`, creates `~/Library/LaunchAgents/local.macos-utilities.folder-counts.plist`, and starts the helper in your logged-in desktop session. Run without `sudo`. Existing copies belonging to this utility are archived before replacement; unrelated apps or agent files at those paths are refused.

**Allow Folder Counts to control Finder** when macOS asks. This Automation permission lets it read Finder locations, enable Comments, and read/write folder comments. If denied, enable it in **System Settings → Privacy & Security → Automation**, then choose **Refresh Now**. macOS may also request access to Documents, Downloads, Desktop, or removable volumes. The app does not bypass permission restrictions. A rebuilt ad-hoc-signed app can require permission again.

For folders revealed by disclosure triangles, also enable **Folder Counts** in **System Settings → Privacy & Security → Device Control and Data Access** on macOS 27 (called **Accessibility** on earlier versions). The helper requests this once, and **Expanded Rows Permission…** in its menu reopens the setting. This access is used only to read Finder's visible row paths—not to click, expand, select, or type. Without it, ordinary top-level folder counts continue to work. Once granted, expanded rows are picked up automatically at the next browsing poll.

If permission appears enabled but the helper still reports access denied after a rebuild, macOS may retain the old build's signature. Remove and re-add **`~/Applications/Folder Counts.app`** using the settings page's **− / +** buttons. If removal is disabled, you can explicitly reset **only this app's** Accessibility decision with `tccutil reset Accessibility local.macos-utilities.folder-counts`, then use **+** to add the installed app and enable it again. The reset does not grant access; you must approve it in System Settings. Avoid repeated rebuilds during permission testing.

Look for the **# in a square** menu-bar icon. Open a regular local folder in Finder **List view (⌘2)**. Within the next polling interval, Comments is made visible and counts appear asynchronously for eligible folder rows. Other view modes are not changed.

## Everyday controls

- **Pause / Resume:** persists across restarts. Paused counts remain visible but may become stale.
- **Refresh Now:** retries Finder access and queues fresh counts for the currently browsed folders. Does not override Pause.
- **Start at Login:** toggles the per-user LaunchAgent. Disabling startup does not stop the current session; use Quit as well if desired.
- **Status and Permissions:** current work/error, tracked-comment count, and access to Automation settings.
- **Expanded Rows Permission:** request/open Accessibility access for nested visible folder rows.
- **Remove Count Comments:** pauses the helper and removes only its recorded headers. Your notes are preserved.
- **Uninstall:** choose whether to remove counts first or leave the snapshots. App and agent are archived, not permanently deleted.
- **Quit Until Next Login:** exits successfully without launchd restarting it. When launched by the login agent, unexpected nonzero exits are restarted with throttling.

Closing a documentation or status window does not stop the helper. Sleep is not prevented; active scans are cancelled and browsing is refreshed on wake/mount changes.

## What gets counted

The count is the number of entries **below** a folder, recursively:

- Files and directories both count; the root folder itself does not.
- Hidden entries and the contents of packages/application bundles are included in recursive totals.
- Symbolic links count as one entry and are never intentionally followed.
- `.DS_Store` is excluded at every depth because Finder can create it when saving comments/view settings.
- Nested mounted volumes are not traversed; unreadable contents or scan limits produce a clearly marked **`≥… items (partial)`** result, never a misleading exact total.

These choices can differ from Finder Get Info, especially for hidden metadata, packages, permissions, and changing folder contents. File data is never read to count it. Counts during concurrent changes are eventually refreshed, not atomic filesystem snapshots.

Example comment:

```text
7,950 items
Your existing notes remain here.
```

Ownership is tracked in the private recovery journal, not a visible label. Older `[Folder Count]` prefixes are removed from tracked comments on their next successful refresh; existing notes and recovery data are preserved.

## Coverage and performance

The helper checks Finder locations every **3 seconds while Finder is frontmost**, otherwise every **10 seconds**. With Accessibility access, it reads the row URLs in open, non-minimized List-view windows, including **visible expanded descendants**, and prioritizes those folders. Expansion, collapse, and scrolling are checked even when the window's target directory has not changed. Top-level folder rows are also counted, including offscreen ones.

Accessibility reads run on a separate utility queue with a **1.5-second / 4,000-call inspection budget**, short messaging timeouts, and bounded tree/row traversal. The standard visible-row attribute is preferred; if unavailable, the helper reads a bounded list of exposed outline rows. Windows are matched to Finder's actual scripted windows using geometry, a document URL, or an unambiguous window title; a missing/unusable `AXDocument` no longer excludes the entire window. Row paths come only from file URLs or absolute filename attributes, never guessed from localized/truncated labels. Rows outside the matched window's directory are rejected. Inactive tabs, search results, Recents, and virtual locations without a real directory target remain outside the supported scope. Without Accessibility permission or a usable row path, top-level discovery remains available.

Comments is enabled as you visit List-view locations, rather than rewriting every folder's saved view settings or forcing all windows into List view. Its width is increased to 180 only when enabling a previously hidden column. Existing visible-column widths are preserved. If you hide Comments while this helper is active, it will re-enable it at the next poll.

Only eligible local, user-owned, readable/writable regular directories are annotated. Symlinked paths, package roots, system locations, the helper's own state folder, `~/Library/Caches`, network volumes, and read-only locations are skipped. Hidden folder rows can qualify if Finder exposes them through Accessibility; the top-level fallback excludes hidden folders. External local disks can qualify with appropriate ownership and access. **This does not write comments to every folder on the computer.**

Filesystem events invalidate affected cached counts, with a **2-second debounce**. A single utility-priority worker scans at a time and yields periodically. Each scan is limited to **500,000 entries or 20 seconds**, checked between filesystem operations; a blocked OS filesystem call can exceed that time. Partial/error cases back off for five minutes. Active locations are reconciled every five minutes for missed events and permission changes. Navigation, pause, and sleep cancel obsolete work.

Comment/Finder-info metadata events and `.DS_Store` changes are filtered so the helper's own writes do not cause an endless recount loop. A new count is written only when the comment text actually differs. CPU, storage, and battery cost depends on folder depth and activity; this is not a zero-cost or always-current whole-disk index.

Folders outside the current browsing scope retain their last comment. Returning to them schedules a fresh scan. A stored count can therefore be stale while the helper is stopped, paused, or focused elsewhere.

## Safety, recovery, and removal

Private recovery state lives in:

```text
~/Library/Application Support/macOS Utilities/Folder Counts/state.json
```

The directory is owner-only (`0700`) and state files are `0600`. The state includes paths, original comments, owned headers, pending writes, counts, identities, and bookmarks for resolving moved folders. Treat it as private; it is not stored in the repository. Invalid state is refused, not reset. Back it up if you want to retain cleanup capability.

Before each comment write, the helper durably saves a recovery record. It checks the folder's filesystem identity, reads the current comment, replaces only its exact known header, and asks Finder to compare the expected old text before setting and reading back the new text. This reduces—but cannot entirely eliminate—races with other software editing comments. The helper never blindly restores an old complete comment over later user notes.

If you edit/delete the managed count line or a folder becomes unavailable, automatic updates/cleanup may stop for that record rather than guessing. Recovery records survive failures. An unrelated pre-existing legacy `[Folder Count]` marker is not adopted. A plain count-looking line without a matching recovery record is treated as user text and preserved, never silently claimed or removed. Copies of annotated folders can therefore show an extra count line; remove the copied, unowned line manually if desired.

Use the menu's **Remove Count Comments** or **Uninstall → Remove Counts and Uninstall** for cleanup. Failed cleanup leaves the app installed and paused for retry. **Keep Counts and Uninstall** intentionally leaves static snapshots. Installed artifacts are moved beneath the state directory's `Removed/<unique-id>/`; recovery state remains. The Comments column stays visible after uninstall—hide it manually if desired.

## Development and diagnostics

```sh
bash build.sh
bash test.sh
"build/Folder Counts.app/Contents/MacOS/FolderCounts" --scan /path/to/folder
"$HOME/Applications/Folder Counts.app/Contents/MacOS/FolderCounts" --status
```

`--scan` only enumerates the specified folder and prints JSON; it does not write Finder comments. The offline tests use synthetic temporary directories and a fake Finder interface. They exercise counting, limits, cancellation, permissions, symlinks, private state, single-instance locking, comment preservation, conflict refusal, write-ahead recovery, and cleanup retry. They never automate Finder or change your real comments.

The installed binary also accepts `--pause`, `--resume`, `--refresh`, and `--quit`, which send requests to an already-running helper. They do nothing if it is stopped. Launching with `--cleanup` runs cleanup when no other instance is active; use the menu for an already-running instance.

`--accessibility` requests expanded-row access and opens the relevant settings. For troubleshooting, `--inspect-rows` asks the running app to save a bounded read-only Finder Accessibility report as `finder-rows-debug.json` in its private state directory. This report contains visible file paths, Finder window titles/geometry/document attributes, and Accessibility attribute names; treat it as private. No UI actions are performed. `--status` includes the last expanded-row access status and observed row count. A manually launched copy can be running even when the separate LaunchAgent status says "not running"; the runtime PID identifies the active helper.

For an explicit **live** check:

```sh
bash test-live.sh --run
```

This may request Finder Automation permission for your terminal/tool. It creates disposable temporary fixtures, verifies actual Finder comment writes/readback and restoration, then removes the fixtures on success. On failure it retains the fixture and recovery record for inspection. It also exercises window discovery and enables Comments in currently open List-view windows. Unlike the offline suite, this is a real UI/metadata integration test.

Source layout:

- `Core.swift`: identities, comment composition, private durable state, instance lock, eligibility.
- `Scanner.swift`: bounded recursive enumeration and cancellation.
- `Finder.swift`: parameterized AppleScript, verified comment writes and recovery.
- `VisibleRows.swift`: bounded, read-only Accessibility inspection and row URL scoping/prioritization.
- `Watcher.swift`: filesystem-event subscription and filtering.
- `Engine.swift`: browsing discovery, debounce, queue, retry, reconciliation, cleanup.
- `Installation.swift`: per-user installation/startup and recoverable removal.
- `App.swift` / `main.swift`: menu-bar UI and command-line entry points.

Apple references: [Finder scripting](https://developer.apple.com/library/archive/documentation/LanguagesUtilities/Conceptual/MacAutomationScriptingGuide/ManipulateFinderItems.html), [filesystem events and required rescans](https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/FSEvents_ProgGuide/UsingtheFSEventsFramework/UsingtheFSEventsFramework.html), and [per-user launch agents](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html).
