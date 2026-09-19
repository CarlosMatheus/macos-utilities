# Development and testing

[README](../README.md) · [Architecture](ARCHITECTURE.md) · [Hardware and CLI](HARDWARE.md)

Use offline tests for routine changes. Live tests are opt-in because they send commands to the actual keyboard, including onboard-memory writes.

## Build and edit loop

1. Edit `ui/` or `native/`, not generated files inside the app bundle.
2. Run the offline suite below.
3. Quit any running copy of the app after pending saves finish.
4. Run `bash build.sh`, then `open "Keyboard Color.app"`.

The build uses the system Clang/Swift tools and frameworks, ad-hoc signs the bundle, and downloads no dependencies. There is no npm install step or JavaScript bundler. Node.js is only needed for tests. Do not interpret a successful local build as evidence of universal-binary, notarization, or every-macOS-version support.

## Offline regression suite

From the project directory:

```sh
node --test tests/*.test.cjs
```

To focus on one area:

```sh
node --test tests/autosave.test.cjs
node --test tests/brightness.test.cjs
node --test tests/save.test.cjs
```

The native test wrappers compile temporary executables with `/usr/bin/clang` and `-fsanitize=address,undefined`. They use a simulated transport and in-memory sectors, **not IOKit device access**. Temporary binaries/backups are created under the OS temporary directory and removed afterward.

| Test file | Coverage |
| --- | --- |
| [core.test.cjs](../tests/core.test.cjs) | Color conversion/HEX round trips and debounced-writer scheduling, serialization, stale responses, and retries |
| [autosave.test.cjs](../tests/autosave.test.cjs) | Immutable snapshots, read-only initialization, gesture holds, latest-edit wins, minimum spacing, validation, explicit retries, hardware queue, 75% HSV value, unknown-timer preservation |
| [brightness.test.cjs](../tests/brightness.test.cjs) | Supported levels, strict readback validation, read-only loads, debounce, slow requests, failures, native capabilities/read/write safety |
| [save.test.cjs](../tests/save.test.cjs) | Native profile safety, backup permissions, timer validation, and retained legacy manual-save controller tests |
| [native-profiles.c](../tests/native-profiles.c) | Simulated profile reads/writes, byte preservation, CRCs, initialization order, backups, and injected failures; invoked by `save.test.cjs` |
| [native-brightness.c](../tests/native-brightness.c) | Simulated `0x8040` capability checks, deduplication, and failed/lost-acknowledgement readback; invoked by `brightness.test.cjs` |

The legacy “exploring colors never writes onboard memory” test applies only to `ui/save.js`. The current app intentionally auto-saves settled edits through `ui/autosave.js`.

These tests do not prove WebKit event wiring, actual radio/firmware behavior, visible LED output, or persistence after loss of power. Those require separate integration checks.

## Read-only hardware baseline

Before an intentional live test, wake the keyboard and record its current settings:

```sh
"./Keyboard Color.app/Contents/MacOS/keyboard-hid" --probe
"./Keyboard Color.app/Contents/MacOS/keyboard-hid" --get-brightness
```

For protocol work, `--inspect` additionally reads raw sectors. Treat its output as potentially private profile data. A responding device is not necessarily save-compatible: check `canSave`, `saveCode`, and the available settings, not just `ok`.

## Live integration tests — hardware changes

**These tests change real settings. The auto-save test writes onboard memory.** Run them only with permission to do so, a known compatible keyboard, and a reliable connection. Quit the normal app and other lighting tools first. Do not type or adjust controls during the test. Preserve existing backups and record the baseline above.

### Auto-save and Color brightness

First confirm that `--probe` returns a recognized `savedHex`, supported timers, and `canSave: true`. If the app is showing a fallback color instead of the actual stored color, restoring that UI value would not restore the original lighting configuration.

```sh
"./Keyboard Color.app/Contents/MacOS/KeyboardColor" --self-test-autosave
```

This opens the native app, waits for readable settings, changes HSV brightness in a short burst, waits for a single verified auto-save, and then restores the initial HEX through a second auto-save. The target is 75%, or 60% if the initial value was already 75%.

Assertions include two save commands, two saves carrying timers, verified active timers, zero legacy volatile-color commands, zero hardware-brightness commands, unchanged hue/saturation/timer controls during the first change, no Save button, and a layout that fits the test window.

### Hardware LED level

```sh
"./Keyboard Color.app/Contents/MacOS/KeyboardColor" --self-test-brightness
```

This changes the hardware level to 25% (50% if initially 25%), then restores its initial level. It checks debounce/readback, two brightness commands, no color/profile-save commands, unchanged HEX/timer controls, and window fit.

Both tests print diagnostics followed by a JSON summary and exit 0 on success or 1 on failure. Their polling stages are bounded, but a test failure does **not** prove settings were restored. Read the device afterward. Never use a generic short process timeout to kill an active profile save.

### Optional screenshot

Append `--snapshot` with a writable absolute PNG path, for example:

```sh
"./Keyboard Color.app/Contents/MacOS/KeyboardColor" --self-test-autosave \
  --snapshot "$PWD/build/autosave-preview.png"
```

This still runs the live, mutating test; it is **not** a screenshot-only mode. The output path is overwritten if it already exists. Screenshot write failure is not a test assertion, so verify the image file separately. The screenshot included in the README is from an earlier successful run, not a live view of the keyboard.

The old `--self-test` and `--self-test-save` flags are no longer recognized as test modes. Do not use them as evidence that tests ran.

## Manual acceptance checklist

The following checks include intentional writes. Record original settings first and restore them afterward.

- Launch without editing: no color, timer, or brightness changes; stored color wins over stale local storage.
- Drag the gradient or Color brightness slider and hold it still: no save until release; a settled 75% value moves the marker vertically and updates HEX.
- Edit again during a slow save: no concurrent save; the newest draft remains visible and is eventually confirmed.
- Enter invalid HEX/RGB or lights-off earlier than idle: pending auto-save is cancelled, input is marked invalid, and quit warns about unsaved changes.
- Change timers: stored and active values match; unrelated profile bytes remain unchanged.
- Change Hardware LED level: exact allowed level reads back; HEX/timers are unchanged.
- Let the keyboard sleep or disconnect it **while idle, not while writing**: a later attempted update shows an actionable failure instead of a false success. Reconnect/wake and explicitly retry.
- Close with pending edits: warning appears. Close during a save: quitting is blocked. Do not force-quit to test flash interruption on the real device.
- Check focus, arrow/Shift-arrow gradient control, HEX copying, and layout at the minimum window size.

### Physical persistence check

To distinguish onboard readback from actual power-cycle persistence, first wait for the desired color/timers to be confirmed saved. Quit the app, record read-only results, switch the keyboard off and back on, wake it, and repeat the reads without editing anything. Observe the LEDs with the app closed. Receiver unplug/replug can be checked separately.

Record color/timers and Hardware LED level separately: they use different protocols and may have different retention behavior. A passing live smoke test alone does not perform this power-cycle check.

## Verification scope and recorded observations

Development checks have exercised profile/timer readback and activation, brightness levels 0/12/25/50/100, and the two native integration modes. An exploratory hardware request for 37 returned 25; the application therefore exposes only the verified discrete levels. It does not infer how every unsupported value would round.

The auto-save sample `#FFD7D7 → #BFA1A1 → #FFD7D7` exercises 75% HSV brightness and restoration. Example colors and timer values in docs/tests are fixtures or observed settings, **not factory defaults**.

Limits still requiring distinct evidence include physical power-cycle retention, hardware-brightness reconnect retention, other firmware revisions, other keyboard models, and broader macOS/CPU coverage.
