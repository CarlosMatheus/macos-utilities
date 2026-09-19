# Keyboard Color

A local macOS app for choosing a solid color, adjusting brightness, and configuring inactivity lighting on a **Logitech G PRO X TKL LIGHTSPEED**.

Pick a color, pause, and the app applies it **and saves it to the keyboard**. No G HUB, background service, web server, or third-party runtime is needed.

<p align="center">
  <img src="docs/assets/keyboard-color.png" width="650" alt="Keyboard Color showing the color gradient, continuous color-brightness slider, separate hardware LED levels, verified auto-save status, and inactivity timers">
</p>

[Get started](#get-started) · [Controls](#controls) · [Auto-saving](#how-auto-saving-works) · [Troubleshooting](docs/TROUBLESHOOTING.md) · [Developer docs](#developer-documentation)

## What it does

- A gradient color picker, HEX/RGB inputs, quick presets, and HSV/HSL/CMYK readouts.
- A continuous **Color brightness** slider linked to the gradient’s vertical position—including 75%.
- A separate **Hardware LED level** control: Off, 12%, 25%, 50%, or 100%.
- Configurable idle-lighting and lights-off thresholds.
- Automatic onboard color/timer saves with backups, readback verification, and write deduplication.
- Local operation using AppKit, WebKit, and IOKit. No telemetry or network requests.

> Hardware support is deliberately narrow: this app was built and tested for the paired **40B0** PRO X TKL through its LIGHTSPEED receiver. It is not a general Logitech configurator. Bluetooth, direct USB-cable control, other keyboard models, and other firmware/profile layouts are not supported by the current discovery/write paths.

## Get started

### Open an existing build

Connect the LIGHTSPEED receiver, switch on the keyboard, and press a key to wake it. Then double-click **Keyboard Color.app**, or run this from the project directory:

```sh
open "Keyboard Color.app"
```

Opening the app reads settings; it does **not** change the keyboard. Onboard color takes priority over the locally remembered color unless you have already started editing.

Choose a color, release the control, and wait for **“saved to your keyboard.”** There is no Save button. Wait for that confirmation before disconnecting the keyboard or quitting.

### Build from source

You need macOS and Apple’s command-line tools, including Clang, Swift, and codesign. The bundle declares macOS 13.0 as its minimum; operation has been verified on the development Mac, not a complete macOS/CPU compatibility matrix.

From the project directory:

```sh
bash build.sh
open "Keyboard Color.app"
```

The build downloads no dependencies. It creates or updates the app in this directory, compiles for the build machine’s architecture, and ad-hoc signs the app and helper. It does not install anything in Applications, install a login item, or produce a notarized distribution.

**Quit the running app before rebuilding.** Reopening an already-running app can bring the old process forward instead of loading the new build. Node.js is needed only for automated tests, not for building or using the app.

## Controls

### Color and color brightness

Drag horizontally in the gradient to change saturation and vertically to change brightness. Use the hue slider to choose the hue. **Color brightness** changes that same vertical coordinate while preserving hue and saturation.

You can also type a six-digit HEX color, enter RGB values from 0 to 255, or choose a preset. Invalid input pauses automatic saving until corrected. The copy button copies the selected HEX value.

With the gradient focused, use the arrow keys for 1% saturation/brightness adjustments; hold Shift for 10% adjustments. Sliders and inputs are keyboard-focusable.

### Two different brightness controls

| Control | What changes | Values | Persistence |
| --- | --- | --- | --- |
| **Color brightness** | The color’s HSV value and resulting RGB/HEX; the gradient marker moves vertically | 0–100%, including 75% | Auto-saved as part of the onboard color |
| **Hardware LED level** | The keyboard’s overall LED level, without changing the selected HEX | Off, 12%, 25%, 50%, 100% | Applied and read back; reconnect persistence remains unverified |

Color brightness is a color-space value, **not a calibrated measurement of perceived light output**. The two controls combine: if Hardware LED level is Off, even a bright selected color will not light the keys.

Hardware LED level applies after a **350 ms** pause. Use its **Read from keyboard** button after adjusting the physical brightness button. The app does not continuously watch external lighting changes.

### Inactivity lighting

**Idle lighting after** and **Lights off after** offer 15/30 seconds and 1/2/5/10/15/30/60 minutes.

Both thresholds count from the last keypress—not one after the other. For example, idle at 2 minutes and lights off at 30 minutes means lights off after 30 minutes of total inactivity. Lights off cannot precede idle; equal values are allowed. Changes auto-save with the current color.

These are keyboard lighting timers, not Mac sleep settings or wireless-disconnection timers. Active and idle effects currently use the same solid color, so the idle threshold does **not** introduce a separately configurable dim level. “Never” is not offered because disabled-timer behavior has not been verified.

The timer panel’s **Read from keyboard** reloads stored timers and replaces timer drafts. It does not write settings. If no timers can be read, their controls remain disabled; a color-only save can preserve existing timers if the profile can subsequently be read safely.

## How auto-saving works

1. Adjust color, Color brightness, or a valid timer.
2. Release the gradient/slider and pause for **600 ms**.
3. The app backs up any profile that needs changing, writes it, reads it back, and activates onboard lighting.
4. A saved confirmation appears only after verification. Requested timers are also checked against the active firmware configuration.

The picker stays editable while a save is running. A newer edit replaces older queued choices, but an in-progress memory write is allowed to finish safely. There is no separate volatile color-preview command in this workflow.

To reduce unnecessary writes, the app holds saves during gradient/slider gestures, spaces save attempts at least **2 seconds** apart, and skips unchanged profile data. The 600 ms delay is the debounce, **not a guaranteed total completion time**. These protections reduce flash wear; they do not make memory writes unlimited.

If a save fails, the app displays an error instead of retrying indefinitely. Wake/reconnect the keyboard and click **Retry** after checking the message. A failed verification can mean a write happened but could not be confirmed.

### What “saved” means

Color and requested timings have been read back from onboard memory, and the profile has been activated. Local storage alone never establishes save success.

Onboard storage is intended to retain settings without the app running. Readback/activation tests have passed on the actual keyboard, but they are **not substitutes for a physical power-cycle test**. Reconnect persistence of the separate Hardware LED level remains unverified.

## Safety and local data

Keep the keyboard connected during saving. Normal quitting is blocked during a profile save; pending or failed changes trigger a quit warning. Force-quitting, unplugging, and loss of power can still interrupt a write.

Before a changed profile is written, the app creates a private JSON backup in:

```text
~/Library/Application Support/Keyboard Color/Profile Backups/
```

Backups contain the original profile, directory, and hardware metadata. Existing files are never overwritten. Backups are retained without automatic pruning; there is currently **no restore button or automatic rollback**. Preserve them when troubleshooting. See [backup and recovery guidance](docs/TROUBLESHOOTING.md#backups-and-recovery).

The app also keeps the last confirmed color in WebKit local storage and window geometry in macOS preferences. It opens only the receiver's vendor-defined HID interface, not the keyboard-input interface, and does not record keystrokes. Clipboard copying is user-initiated through Copy or the standard text-copy command.

## Troubleshooting

- **Keyboard not found / asleep:** connect the LIGHTSPEED receiver, wake the PRO X TKL, then retry. Bluetooth and cable-only connections are not discovered.
- **Color seems unchanged:** release the control and wait for confirmation. Check that Hardware LED level is not Off and that no competing lighting app is overriding the profile.
- **Timers are disabled:** wake the keyboard and use the timer panel’s Read from keyboard button.
- **Profile or verification error:** keep the backup and stop repeated attempts if the error persists. Do not force an unsupported profile to save.
- **Browser preview cannot reach hardware:** open the native app, not just the HTML file.

[Full troubleshooting guide →](docs/TROUBLESHOOTING.md)

## Test without touching the keyboard

With Node.js and Apple’s command-line tools available:

```sh
node --test tests/*.test.cjs
```

The suite uses Node’s built-in test runner and memory-only native simulators with AddressSanitizer/UndefinedBehaviorSanitizer. No packages are downloaded and no keyboard commands are sent.

**Live integration tests do change hardware.** Read the [testing guide](docs/TESTING.md) before running them; their restoration steps are best-effort, not a guarantee against interruptions.

## Developer documentation

- [Architecture](docs/ARCHITECTURE.md): source map, UI state, auto-save scheduling, queues, native bridge, and maintenance rules.
- [Hardware protocol and CLI](docs/HARDWARE.md): device identification, commands, packet/layout details, validation, and save safety.
- [Testing](docs/TESTING.md): offline tests, live-test precautions, regression checklist, and observed verification limits.
- [Troubleshooting](docs/TROUBLESHOOTING.md): failure meanings, read-only diagnostics, and backups.

The protocol implementation was developed against this keyboard’s observed behavior and cross-checked with [Solaar](https://github.com/pwr-Solaar/Solaar) and [libratbag](https://github.com/libratbag/libratbag). Neither project’s runtime is installed or required.
