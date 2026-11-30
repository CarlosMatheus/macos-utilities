# macOS Utilities

A collection of small, independent macOS utilities for everyday annoyances: setting a keyboard's lighting, previewing MKV videos in Finder, reading Outlook messages without Outlook, simplifying Spotlight results, displaying folder item counts, and keeping a stopwatch or timer in a floating window.

Each project owns its source, any build/install scripts, and detailed documentation. There is no shared application, root installer, or requirement to use every utility.

## Projects

| Project | What it does | Main technologies |
| --- | --- | --- |
| [Keyboard Color](keyboard_color_picker/README.md) | A color picker with debounced onboard saves, brightness controls, and inactivity timers for a supported Logitech G PRO X TKL LIGHTSPEED | Swift/AppKit, WebKit, JavaScript, C/IOKit |
| [MKV Quick Look](mkv_open_project/README.md) | Finder spacebar previews for supported Matroska video/audio, with playback and seeking controls | Swift, Objective-C, CoreMedia, an XPC audio helper |
| [MSG to Text](msg_to_text_project/README.md) | Read Outlook `.msg` headers and body as text through Quick Look, a Finder Quick Action, or a double-click handler | Python standard library, AppleScript, Swift |
| [Spotlight Apps Only](spotlight_apps_only/README.md) | Map ⌘Space to Spotlight's native Applications view, with backup and exact shortcut restoration | Python standard library, native macOS shortcut APIs |
| [Folder Counts](finder_folder_counts/README.md) | Background recursive folder counts in Finder's Comments column, with login startup and reversible comment updates | Swift/AppKit, Finder AppleScript, FSEvents, launchd |
| [Floating Timer](floating_timer/README.md) | A stopwatch and countdown timer in a floating, resizable window with keyboard control and an alarm | Swift/AppKit, CoreText |

These are purpose-built tools, not general compatibility guarantees. Check each project's README for supported hardware, formats, macOS requirements, signing notes, and limitations.

## Getting started

The compiled utilities use macOS and Apple's command-line tools, including Swift, Clang, and codesign. MSG to Text and Spotlight Apps Only need Python 3; the latter requires 3.9 or later and no compilation. Node.js is needed only for Keyboard Color's automated tests. The current scripts use system frameworks and language libraries; there is no repository-wide package installation step.

Run each command block below from this repository's root, and choose only the project you want. Read the installation effects before running an installer.

### Keyboard Color

```sh
cd keyboard_color_picker
bash build.sh
open "Keyboard Color.app"
```

Builds an ad-hoc-signed app inside the project directory; it does not install a service or change file associations. Quit a running copy before rebuilding. A compatible **40B0 PRO X TKL through its LIGHTSPEED receiver** is required for hardware control; Bluetooth and cable-only discovery are not supported.

Normal launch reads settings. Settled color/timer edits automatically save to keyboard memory, with backups and verification. Live integration tests also change hardware, so use the [testing guide](keyboard_color_picker/docs/TESTING.md) before running them.

[Controls and setup](keyboard_color_picker/README.md) · [Architecture](keyboard_color_picker/docs/ARCHITECTURE.md) · [Hardware/CLI](keyboard_color_picker/docs/HARDWARE.md)

### MKV Quick Look

```sh
cd mkv_open_project
bash install.sh
```

The installer builds/replaces `~/Applications/MKV Quick Look.app`, registers its Quick Look extension, installs an on-demand audio-helper LaunchAgent under `~/Library/LaunchAgents/`, and refreshes Quick Look. It targets macOS 14 or later; actual playback depends on the codecs available on the Mac.

After installation, select a supported `.mkv` file in Finder and press Space. The project's `uninstall.sh` removes the installed app/extension and audio helper registration.

[Installation, supported formats, and troubleshooting](mkv_open_project/README.md)

### MSG to Text

```sh
cd msg_to_text_project
bash install.sh
```

The installer builds/replaces `~/Applications/Open MSG as Text.app`, installs a parser in `~/.local/bin/` and a Quick Action in `~/Library/Services/`, registers the Quick Look extension, and **attempts to make the app the default `.msg` handler**. It also refreshes Quick Look.

Use Space in Finder for a preview, the Quick Action to open text, or double-click through the installed handler. This reads headers and body; it does not extract attachments. The project's `uninstall.sh` removes installed components but does **not** restore the previous default `.msg` app; set that through Finder's Open With controls.

[Usage, privacy details, signing, and uninstall instructions](msg_to_text_project/README.md)

### Spotlight Apps Only

Preview the shortcut change without changing settings:

```sh
cd spotlight_apps_only
python3 spotlight-apps-shortcut.py plan
```

No service or replacement launcher is installed. An explicit `apply` command backs up and remaps ⌘Space to the native Apps view; `restore` reinstates the original shortcut entries. Other Spotlight entry points remain available. Read the [usage, backup behavior, and limitations](spotlight_apps_only/README.md) before applying. The older source-suppression script has been deprecated and removed; see the [migration notes](spotlight_apps_only/README.md#legacy-script-deprecated-and-removed) if you previously used it.

### Folder Counts

```sh
cd finder_folder_counts
bash test.sh
bash install.sh
```

Installs `~/Applications/Folder Counts.app` and a per-user login agent. Approve Finder Automation when prompted. The **#** menu-bar helper enables Comments in open List-view windows and annotates eligible folder rows with debounced recursive counts, preserving your own notes. This changes folder metadata and view settings; it is not a custom Finder column or an always-current whole-disk index. Menu controls include Pause, Start at Login, comment cleanup, and recoverable uninstall.

[Counting rules, resource limits, permissions, and recovery](finder_folder_counts/README.md)

### Floating Timer

```sh
cd floating_timer
bash test.sh
bash build.sh
open "build/Floating Timer.app"
```

Builds an ad-hoc-signed app inside the project directory; it does not install a service, a login item, or a menu-bar item. The window floats above other windows and resizes freely, with a stopwatch and a countdown timer that run independently. Space starts and pauses, typed digits set the timer, and the alarm flashes and plays a system sound. The optional `install.sh` copies the app to `~/Applications`; `uninstall.sh` removes that copy and its preferences. Quitting stops a running stopwatch or timer.

[Keys, timer entry, alarm behavior, and testing](floating_timer/README.md)

## Development and checks

Work inside the relevant project; there is no root build pipeline. Build outputs are intentionally ignored, so a fresh clone contains source rather than ready-to-run app bundles.

Keyboard Color has an offline test suite. From the repository root:

```sh
node --test keyboard_color_picker/tests/*.test.cjs
```

It exercises JavaScript controllers and simulated native hardware with sanitizers; it does not send commands to the keyboard. Native test compilation requires Clang.

For MKV Quick Look, see its [developer harness](mkv_open_project/README.md#developer-harness). MSG to Text's README describes the three entry points to check after installation. Installers and live integration checks are not read-only tests: they can replace installed apps, change registrations, or alter device settings.

Spotlight Apps Only also has offline tests, using simulated preference stores:

```sh
python3 -m unittest discover -s spotlight_apps_only/tests -v
```

Folder Counts has offline Swift tests using temporary fixtures and a simulated Finder interface:

```sh
bash finder_folder_counts/test.sh
```

Floating Timer has offline Swift tests driven by a hand-advanced clock, with no window or sound:

```sh
bash floating_timer/test.sh
```

Its `test-live.sh` is a live check: it opens the real window for a few seconds with throwaway settings.

## Repository layout

```text
macos-utilities/
├── README.md
├── .gitignore
├── keyboard_color_picker/     # native shell/helper, web UI, docs, offline tests
├── mkv_open_project/          # player extension, audio helper, developer harness
├── msg_to_text_project/       # parser, AppleScript app, Quick Action, extension
├── spotlight_apps_only/      # apps-only shortcut script, tests, documentation
├── finder_folder_counts/     # menu-bar agent, recursive counts, recovery, tests
└── floating_timer/           # floating stopwatch/timer window, tests, icon tool
```

## What belongs in Git

Keep source code, scripts, manifests, templates, project documentation, intentional screenshots, and small sanitized test fixtures. The root [`.gitignore`](.gitignore) excludes generated app/extension bundles, build and compiler caches, Python/Node dependencies and caches, coverage output, Finder metadata, local editor settings, temporary files, environment secrets, and private signing material. Project-specific ignore files can add narrower rules.

Keep personal emails, recordings, keyboard-profile dumps/backups, and experiments outside the repository or in an ignored `.local/` directory inside a project. There is deliberately no blanket exclusion for JSON, images, `.msg`, or `.mkv`: intentional fixtures and documentation assets should remain visible for review. Ignoring a file does not delete it, and Git ignore rules are not a secret scanner.

Before staging, review what Git would include:

```sh
git status --short --untracked-files=all
git status --short --ignored
```

When adding another utility, give it its own folder and README, document installation side effects and removal, and add it to the project table above. Keep machine-specific paths and personal input data out of source and examples.
