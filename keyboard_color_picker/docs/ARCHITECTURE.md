# Architecture

[README](../README.md) · [Hardware and CLI](HARDWARE.md) · [Testing](TESTING.md)

Keyboard Color is a local AppKit window containing a bundled WebKit UI. A small C helper performs one hardware operation per invocation. There is no server, package manager, daemon, or downloaded runtime.

## The current application path

```text
Picker / color brightness / timers
    → AutoSaver: immutable draft, gesture hold, debounce, write spacing
    → JavaScript HardwareQueue
    → WKWebView message bridge
    → Swift serial hardware queue
    → keyboard-hid --save + private backup path
    → validate → back up → write changed sectors → read back → activate
    → JSON result → confirmed UI state

Hardware LED level → BrightnessControl → same queues → --brightness
```

The current UI applies color by saving and activating the onboard profile. The older `color` bridge action and `--color` CLI remain in the helper for diagnostics, but are not the current color-update path. A successful volatile-color acknowledgement alone was not sufficient to establish the visible result reported by the user.

## Source map

| File | Responsibility |
| --- | --- |
| [ui/app.js](../ui/app.js) | DOM events, HSV draft, validation, device reads, bridge requests, and status text |
| [ui/color.js](../ui/color.js) | Pure RGB/HSV conversion, HEX parsing/formatting, HSL/CMYK readouts |
| [ui/autosave.js](../ui/autosave.js) | `AutoSaver`, snapshot verification, and `HardwareQueue` |
| [ui/brightness.js](../ui/brightness.js) | Separate five-step LED-level controller and readback validation |
| [ui/scheduler.js](../ui/scheduler.js) | `DebouncedWriter`, currently used for hardware LED level |
| [ui/timers.js](../ui/timers.js) | Timer choices, units, validation, and equality |
| [ui/index.html](../ui/index.html) | Accessible controls and script/style load order |
| `ui/styles.css`, `timers.css`, `brightness.css`, `autosave.css` | Base layout followed by feature-specific overrides |
| [native/App.swift](../native/App.swift) | AppKit lifecycle, WebKit bridge, process queue, quit guard, and opt-in live tests |
| [native/keyboard-hid.c](../native/keyboard-hid.c) | CLI parsing, per-user lock, receiver discovery, HID transport, and dispatch |
| [native/onboard.h](../native/onboard.h) | Profile reads, backups, writes, activation, and active-timer checks |
| [native/profile-format.h](../native/profile-format.h) | Descriptor restrictions, byte layouts, CRC, color/timer transformations |
| [native/brightness.h](../native/brightness.h) | `0x8040` capability checks and independent LED-level operations |
| [build.sh](../build.sh), [Info.plist](../Info.plist) | Bundle assembly, compilation, resources, signing, and app metadata |

`ui/save.js` is a **legacy manual-save controller**, retained with regression tests. It is not loaded by `index.html` or copied by the current build script. Its test named “exploring colors never writes onboard memory” describes that legacy controller, not today's auto-saving UI. The active implementation is `ui/autosave.js`.

`Keyboard Color.app/` and `build/` are generated artifacts; files there are not the source of truth. Edit `native/` or `ui/` and rebuild. The build updates the bundle in place and does not remove every stale resource left by older builds; HTML load order determines which scripts are used.

## Color and initial state

The editable color is an HSV object: hue in degrees, saturation/value in `[0,1]`. The gradient's horizontal position changes saturation; its vertical position changes value. The Color brightness range input changes only value. Rendering derives RGB, HEX, readouts, slider positions, and the selection marker from that state.

The slider accepts 0.1 percentage-point increments, while its percentage readout is rounded to a whole number. RGB is quantized to 8-bit channels, so nearby slider positions can produce identical HEX colors. A 75% HSV value is not a calibrated promise of 75% luminous output.

Startup uses the locally remembered confirmed HEX as a temporary display fallback, then probes the keyboard. A valid stored color replaces it unless the user has already edited. Loaded timer selections come from the profile. Initial reads do not schedule writes. Color edits made while the initial timer read is pending are deferred until that read completes.

The UI draft can represent more than the serialized color: for example, hue and saturation remain available when dragging value down to black and back within the session. The keyboard stores RGB, not that complete HSV editing history.

## AutoSaver contract

Snapshots have the following shape; they are copied when scheduled:

```js
{
  hex: '#FFD7D7',
  timers: { idleSeconds: 120, offSeconds: 1800 } // or null
}
```

`null` means “preserve the profile's existing timers.” The bridge request **omits** `timers` in that case; sending JSON `null` would fail the Swift dictionary validation.

Key state:

- `pending`: at most one immutable snapshot with its revision and debounce deadline.
- `busy`: one snapshot is queued for hardware or being saved; it cannot be interrupted.
- `revision`: invalidates earlier drafts and suppresses stale status updates.
- `saved`: the last known stored snapshot, not necessarily the current UI draft.
- `active`: whether this controller has confirmed activation, rather than merely seeded state from a read.
- `dirty`: changes have not been confirmed; it remains true after a failed save or invalid edit.
- `held`: a gradient/hue/color-brightness pointer or adjustment-key gesture is active.

Public phases are `ready`, `waiting`, `saving`, `saved`, `error`, and `invalid`. `waiting` may coexist with `busy` when a newer draft arrives during an earlier save. Do not infer hardware idleness from phase alone.

Scheduling rules:

1. Valid edits replace the pending snapshot and reset its 600 ms deadline.
2. Holding a gesture prevents dispatch; release starts a fresh debounce.
3. Dispatch also waits until 2,000 ms after `lastStarted`. This is save-attempt spacing, not an exact flash-commit interval.
4. `send(snapshot, isCurrent)` enters the shared hardware queue. `app.js` checks `isCurrent()` immediately before posting the native request, skipping obsolete queued work.
5. Once sent, a save finishes even if the user edits again. Its response may update known hardware state, but must not overwrite the newer visible draft.
6. Successful completion requires matching HEX, `persisted: true`, and `verified: true`. Requested timers additionally require exact values and `timersVerified: true`.
7. Failure clears the confirmed save cache and leaves the draft dirty. No automatic retry loop is started. A fresh edit or explicit Retry may try again.

Identical active snapshots can be skipped in JavaScript. The first deliberate selection after a read may still reach the helper to activate the stored profile. The helper independently compares bytes and avoids unchanged-sector writes, even on forced Retry.

Invalid color or timer input calls `invalidate()`: cancel pending work, increment the revision, retain dirty state. It cannot cancel a write already sent to hardware.

## Hardware brightness and serialization

`BrightnessControl` is independent of the profile snapshot. It validates the five supported levels and debounces them for 350 ms with `DebouncedWriter`. This controller distinguishes its selected `value` from `confirmed` readback. Reading never writes; a failed initial read leaves the control disabled.

A deliberate hardware-level choice is sent even if it matches a local cache, because the physical brightness button may have changed the device. The helper can still skip a setter if its fresh read already matches. After a successful profile save, the UI requests a brightness refresh if that controller is idle.

There are three coordination boundaries:

1. JavaScript `HardwareQueue` serializes profile saves, reads, and hardware-level requests. Clipboard operations bypass it.
2. Swift's serial `DispatchQueue` launches one helper operation at a time. While a save is pending/running, the bridge rejects additional hardware actions as busy.
3. The helper takes a nonblocking per-user file lock. This coordinates helper instances, **not unrelated third-party lighting apps**.

Do not remove one of these layers simply because the others exist: each protects a different entry point.

## WebKit bridge

Requests use `window.webkit.messageHandlers.keyboard.postMessage({ id, action, ...fields })`. Responses call `window.receiveNative({ id, result })`. Native code accepts only messages from the main frame of the bundled `index.html`; navigation is restricted to that page. The page's Content Security Policy disallows network connections and external scripts.

| Action | Fields beyond `id`, `action` | Result / native operation |
| --- | --- | --- |
| `probe` | None | `--probe`; stored color/timers and profile availability |
| `save` | `hex`; optional timer dictionary | Private backup path plus `--save`; verified onboard result |
| `getBrightness` | None | `--get-brightness` |
| `brightness` | Numeric `value` in the supported levels | `--brightness`; exact level readback |
| `copy` | Six-digit `#RRGGBB` | Pasteboard write; no HID operation |
| `activity` | Boolean `pending` | Updates quit protection; notification with no response |
| `color` | Six-digit `#RRGGBB` | Legacy volatile command, not used by the current UI |

The UI waits up to 18 seconds for a non-save response; the native wrapper terminates non-save helpers after 15 seconds. Save requests have no blanket process timeout, because killing the process mid-flash-write is unsafe. Individual HID operations remain time-bounded. The helper communicates JSON on stdout; Swift maps launch/parse failures to `helper` and discards the helper's stderr.

## Persistence and lifecycle boundaries

- Keyboard memory stores the solid RGB effects and requested timers.
- WebKit local storage contains `lastAppliedColor`, a convenience fallback updated after confirmed saves.
- AppKit stores window geometry under `KeyboardColorWindow`.
- Profile backups are retained under the user's Application Support folder.
- Neither unsaved HSV drafts nor pending timer edits are durably journaled.

`activity` notifications report dirty/busy UI work to Swift. Normal close/quit is denied during a profile save. Other pending changes prompt a warning and offer “Quit without waiting”; that is an explicit choice to risk discarding pending work. Force quit and power loss cannot be prevented. A native process activity requests suppression of idle system sleep during saves.

## Maintenance rules

Preserve device identity checks, profile validation, pre-write backups, CRC verification, and readback before expanding functionality. Add tests for new fields and byte-preservation invariants before live writes. Keep the UI distinction between stored settings, draft settings, and merely applied hardware brightness.

No general restore API, firmware updater, per-key editor, background reconnect service, or unsupported-model fallback exists. Adding one requires a new design and explicit hardware validation, not relaxed safety checks. See [Testing](TESTING.md) for the acceptance checklist.
