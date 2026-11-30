# Floating Timer

A small native macOS stopwatch and countdown timer in a floating, resizable window. The window stays above your other windows, follows you across Spaces, and scales its digits to whatever size you drag it to.

It is one window with one stopwatch and one timer. There is no menu-bar item, no background service, no network access, and no third-party code.

[Back to macOS Utilities](../README.md)

## Screenshots

| Stopwatch | Timer |
| :---: | :---: |
| <img src="docs/stopwatch.png" width="300" alt="Stopwatch showing 01:23.4 in a light window"> | <img src="docs/timer.png" width="300" alt="Timer showing 04:37 in a dark window"> |
| Counts up, with tenths of a second | Counts down in whole seconds |

The window follows the system appearance, light or dark.

### Controls

Moving the pointer over the window reveals the control strip (stopwatch/timer switch, start or pause, reset) and the close and minimize buttons. They fade out again when the pointer leaves.

| Running stopwatch | Timer ready to start |
| :---: | :---: |
| <img src="docs/controls-light.png" width="340" alt="Stopwatch with the control strip showing a pause button"> | <img src="docs/controls-dark.png" width="340" alt="Timer set to 25:00 with the control strip showing a play button"> |

### Different lengths of time

The same window size at each stage. An hours field appears at one hour, and the digits shrink to keep fitting.

| Seconds | Minutes | Over an hour | Over ten hours |
| :---: | :---: | :---: | :---: |
| <img src="docs/time-seconds.png" width="210" alt="Stopwatch showing 00:07.3"> | <img src="docs/time-minutes.png" width="210" alt="Stopwatch showing 12:34.5"> | <img src="docs/time-hours.png" width="210" alt="Stopwatch showing 1:02:05.3"> | <img src="docs/time-ten-hours.png" width="210" alt="Stopwatch showing 12:34:56.7"> |
| `00:07.3` | `12:34.5` | `1:02:05.3` | `12:34:56.7` |

The timer gains an hours field the same way:

<img src="docs/timer-hours.png" width="300" alt="Timer showing 1:30:00">

### States

| Paused | Typing a length | Alarm |
| :---: | :---: | :---: |
| <img src="docs/state-paused.png" width="230" alt="Paused stopwatch with dimmed digits"> | <img src="docs/state-typing.png" width="230" alt="Timer length being typed, in the accent color"> | <img src="docs/state-alarm.png" width="230" alt="Finished timer showing 00:00 in red"> |
| Dimmed digits | Accent color while typing | Flashes red at zero |

### Any size

The digits scale with the window, from a small corner readout to a wide banner.

<img src="docs/size-small.png" width="150" alt="A small window showing 01:23.4"> &nbsp; <img src="docs/size-wide.png" width="460" alt="A wide window showing 1:02:05.3">

These images are produced by the app's own offscreen renderer (`bash screenshots.sh`), not captured from the screen. They show the real window contents, with two differences from what you see in use: the backdrop is a solid color where the real window is slightly translucent, and the close and minimize buttons are drawn gray, as in a window that is not frontmost.

## Build and run

Requires macOS 13+ and Apple's Command Line Tools (`xcrun swiftc`, `codesign`, `iconutil`). Xcode is not needed. The app uses only system frameworks.

From this folder:

```sh
bash test.sh
bash build.sh
open "build/Floating Timer.app"
```

`build.sh` produces an ad-hoc-signed app inside `build/` and installs nothing. The app icon is drawn by a small build-time tool, so no binary artwork is stored in the repository.

To keep a copy outside the repository:

```sh
bash install.sh
```

This builds the app, copies it to `~/Applications/Floating Timer.app` (replacing an earlier copy of this utility, and refusing to replace anything else at that path), and opens it. It adds no login item and changes no file associations. `bash uninstall.sh` quits the app, removes that copy, and deletes its saved preferences.

Verified on **macOS 27.2 (26B123)**, Apple silicon: build and signature, the offline logic tests, and the live window check described under [Testing](#testing). See [Not verified](#not-verified) for what those checks cannot cover.

## Using it

The window has two modes that run independently: a **stopwatch** and a **timer**. Starting the timer and switching to the stopwatch leaves the timer counting; when it reaches zero, the window switches back to it.

Move the pointer over the window to reveal the controls: a stopwatch/timer switch, start/pause, reset, and the close and minimize buttons. Drag anywhere on the window to move it, drag an edge or corner to resize it. Right-click for the full menu. When the window is too small to hold the control strip, the strip is hidden; the keyboard and the right-click menu keep working at any size.

Click the window once to give it the keyboard, then:

| Key | Action |
| --- | --- |
| Space | Start, pause, or resume. Dismisses a ringing alarm. |
| R | Reset the visible mode |
| M or Tab | Switch between stopwatch and timer |
| ⌘1 / ⌘2 | Show the stopwatch / the timer |
| 0-9 | Type a timer length (timer mode) |
| Return | Set the typed length without starting |
| Delete / Esc | Remove a digit / cancel typing. Esc also dismisses the alarm. |
| ↑ / ↓ | Add / remove one minute |
| → / ← | Add / remove ten seconds |
| ⌘C | Copy the displayed time |
| ⌥⌘T | Toggle Float on Top |

### Setting the timer

- **Type it.** Digits fill in from the right as hours, minutes, seconds, like a microwave: `5` `0` `0` is 05:00, `9` `0` is ninety seconds, `1` `3` `0` `0` `0` is 1:30:00. Press **Space** to start that length, or **Return** to set it and stay stopped. Typing does not disturb a timer that is already running until you commit.
- **Pick a preset** from the **Set Timer** menu (1 to 90 minutes).
- **Nudge it** with the arrow keys. While the timer is stopped this changes the saved length. While it is running or paused it changes only the time left, so Reset still returns to the original length.

The timer accepts 1 second to 99:59:59. An adjustment that would take it below one second is ignored.

### When the timer ends

The digits flash red, the chosen sound plays every two seconds for about a minute, the Dock icon bounces, and the window comes to the front (it is restored if minimized or hidden) without taking keyboard focus from the app you are working in. Dismiss with **Space**, **Esc**, **R**, or the play button. Press **↑** or **→** instead to snooze for a minute or ten seconds.

Choose the sound under **Alarm Sound**; **None** keeps the visual alarm only. The list comes from the alert sounds installed on the Mac.

### Display

- Stopwatch: `MM:SS.t` with tenths, growing to `H:MM:SS.t` after an hour.
- Timer: `MM:SS` or `H:MM:SS`, rounded up, so it reads 00:00 exactly when it ends.
- Dimmed digits mean paused. Accent-colored digits mean you are typing a length.

## Behavior notes

- **Timekeeping** uses the system's monotonic clock, which keeps counting while the Mac sleeps and ignores clock or time zone changes. A timer that expires during sleep rings as soon as the Mac wakes. The app does not keep the Mac awake.
- **Quitting stops everything.** Closing the window quits the app, and a running stopwatch or timer is not restored on the next launch. Only preferences are saved: the mode, the timer length, the alarm sound, Float on Top, and the window's size and position.
- **Float on Top** (on by default) keeps the window above normal windows and on every Space. Turn it off under the Window menu to make it behave like an ordinary window.
- **Energy:** the display refreshes 20 times a second only while the stopwatch is visible and running, 10 times a second while only the timer runs, and not at all when idle. While a timer is running the app opts out of App Nap so the alarm is not delayed.
- Preferences live in the `local.macos-utilities.floating-timer` defaults domain.

## Testing

```sh
bash test.sh
```

Runs the offline logic tests: stopwatch, countdown, typed-duration parsing, formatting, the mode/alarm state machine, and settings. Time is a variable advanced by hand, so nothing sleeps, opens a window, or plays a sound. Settings tests use a throwaway defaults domain.

```sh
bash test-live.sh
```

Rebuilds, then opens the real window for about five seconds and drives it through AppKit's normal event dispatch with synthesized key presses and button clicks, including a real three-second countdown to the alarm. It uses throwaway settings and a silent alarm, and it uses the clipboard briefly and then restores it. It needs a logged-in desktop session and does not touch the real app's preferences.

For layout work there is an offscreen renderer that writes the window content to a PNG without showing anything:

```sh
"build/Floating Timer.app/Contents/MacOS/FloatingTimer" --snapshot out.png \
    --size 280x120 --mode stopwatch --elapsed 83.4 --controls --dark
```

Options: `--mode stopwatch|timer`, `--duration <seconds>`, `--elapsed <seconds>`, `--paused`, `--entry <digits>`, `--controls`, `--dark`, `--chrome` (draw the whole window with rounded corners instead of only its content), and `--scale <1-4>` (pixels per point, default 2). The translucent backdrop cannot be captured offscreen, so the snapshot uses a solid background.

`bash screenshots.sh` rebuilds the app and regenerates every image in `docs/` with this renderer.

### Not verified

These depend on a person looking at or listening to the running app, and the automated checks do not cover them:

- The alarm sound being audible (the live check runs silent).
- The hover fade of the controls and dragging the window by its background.
- The window appearing above another app's full-screen Space. The window is configured for it, but macOS decides.
- Versions of macOS other than the one listed above.

## Layout

```text
floating_timer/
├── README.md
├── Info.plist
├── build.sh / install.sh / uninstall.sh
├── test.sh / test-live.sh
├── screenshots.sh        # regenerates docs/*.png
├── docs/                 # README images
├── Sources/
│   ├── Core.swift        # stopwatch, countdown, typing, formatting, engine, settings (no AppKit)
│   ├── Views.swift       # auto-sizing time display, control strip, window content
│   ├── Alarm.swift       # repeating alert sound
│   ├── App.swift         # window, menus, keyboard, wiring
│   ├── LiveCheck.swift   # --live-check harness
│   ├── Snapshot.swift    # --snapshot renderer
│   └── main.swift
├── Tests/main.swift      # offline logic tests
└── Tools/make_icon.swift # build-time icon generator
```
