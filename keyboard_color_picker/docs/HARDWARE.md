# Hardware protocol and command-line reference

[README](../README.md) · [Architecture](ARCHITECTURE.md) · [Troubleshooting](TROUBLESHOOTING.md) · [Testing](TESTING.md)

This is a reference for the implementation in this repository, not a general HID++ specification. All offsets and supported capabilities below are intentionally specific to the observed **40B0 PRO X TKL** layout. Do not extend support by removing validation checks.

## Command-line helper

Build with `bash build.sh`. From the project directory, the helper is `./Keyboard Color.app/Contents/MacOS/keyboard-hid`. It requires no `sudo` and emits a JSON result on stdout: exit status **0** for success, **1** for failure.

### Read-only commands

These query the device without changing its settings:

```sh
"./Keyboard Color.app/Contents/MacOS/keyboard-hid" --probe
"./Keyboard Color.app/Contents/MacOS/keyboard-hid" --get-brightness
"./Keyboard Color.app/Contents/MacOS/keyboard-hid" --inspect
```

| Command | Result |
| --- | --- |
| `--probe` | Device availability, profile-read eligibility, stored color when recognized, stored timers, and whether active timers match |
| `--get-brightness` | Validated hardware brightness capabilities and current level |
| `--inspect` | Descriptor, mode, active profile, directory, and readable raw sectors; intended for diagnosis |

`--probe` can return `ok: true` with `canSave: false` and a `saveCode`. Even `canSave: true` only means the profile passed the loading checks; later animation, backup, or write checks can still refuse a save. `savedHex` is absent if the stored effects are not recognized as the app's uniform solid-color layout. Do not substitute a default color and claim it was read from the device.

Raw inspection output and backups may contain custom bindings/profile data. Review them before sharing.

### Commands that change the keyboard

**Run only when you intend to change settings.** Quit the app first, wake the keyboard, keep it connected, and avoid other lighting apps. The helper does not debounce CLI invocations.

```text
keyboard-hid --brightness LEVEL
keyboard-hid --save RRGGBB --backup PATH
keyboard-hid --save RRGGBB --backup PATH --timers IDLE_SECONDS OFF_SECONDS
keyboard-hid --color RRGGBB
```

- `LEVEL` must be `0`, `12`, `25`, `50`, or `100`. This is the independent hardware level, not HSV color brightness.
- `RRGGBB` is exactly six hexadecimal digits, **without `#`**. The UI/native bridge instead uses `#RRGGBB`.
- Timer values are whole seconds with `15 <= IDLE_SECONDS <= OFF_SECONDS <= 3600`. Omitting `--timers` preserves existing profile timers.
- `PATH` must name a new backup file in an existing writable parent directory. The helper refuses overwrites and symlinks. It does not create the parent directory; the GUI does that separately.
- Argument order is fixed as shown. There is no general option parser, restore command, or `--help` mode.
- `--color` is a legacy volatile lighting operation: it does **not** save onboard memory and is not used by today's UI. Its acknowledgement is not proof of persistent or visibly applied color.

For example, this **saves white** while preserving timers. Replace the backup path before running:

```sh
"./Keyboard Color.app/Contents/MacOS/keyboard-hid" --save FFFFFF \
  --backup "/absolute/path/new-profile-backup.json"
```

A backup is created only if sector bytes need changing. An unchanged save still verifies and activates the profile, so an unused backup path after success is not itself an error.

### Result contracts

Example save result (values are illustrative, not defaults):

```json
{
  "ok": true,
  "device": "PRO X TKL",
  "hex": "#FFD7D7",
  "action": "save",
  "persisted": true,
  "verified": true,
  "written": true,
  "sector": 1,
  "timers": { "idleSeconds": 120, "offSeconds": 1800 },
  "timersVerified": true
}
```

`written: false` means no profile/directory bytes needed writing, not that the entire operation was read-only: activation can still occur. A color-only save may succeed with `timersVerified: false`; explicitly requested timers must match active readback. Swift adds a `backup` path to the GUI result if that file exists; the raw helper does not add it.

Brightness returns `brightnessVerified`, `written`, and a `brightness` object containing `value`, `min`, `max`, and `steps`. It makes no `persisted` claim. A failure has the shape `{"ok":false,"code":"save_unconfirmed"}`. See [error meanings](TROUBLESHOOTING.md#error-reference); some failures occur **after** memory has changed.

## Discovery and transport

Implemented in [native/keyboard-hid.c](../native/keyboard-hid.c):

- Match USB vendor **0x046D**, receiver product **0xC547**, and vendor-defined primary usage page **0xFF00**.
- Open non-exclusively; do not open the ordinary keyboard-input interface or collect keystrokes.
- Query receiver pairing slots 1–6 using the short report `10 FF 83 B5 (20 + slot - 1) 00 00` (hex bytes).
- Require paired wireless product ID **0x40B0** and keyboard device kind. Reject multiple matching keyboards with `ambiguous` rather than guessing a target.
- Resolve HID++ feature indices through ROOT (`0x0000`) on each helper invocation. Feature IDs below are not hard-coded transport indices.
- Send 20-byte long reports: report ID `0x11`, slot, resolved feature index, function byte OR software ID, then 16 parameter bytes. Software IDs cycle through 1–15; responses must match the pending request.

Ordinary transactions wait approximately 550 ms; flash commit waits up to 3 seconds. Selected read-only feature lookups retry once. Flash chunks are never blindly retried.

A nonblocking per-user lock at `/tmp/keyboard-color-<uid>.lock` serializes helper instances. It requires a regular file owned by that user, rejects symlinks, and is released when the process exits. The file may remain afterward. This is not a lock recognized by G HUB or other software.

## Supported onboard layout

[native/profile-format.h](../native/profile-format.h) accepts the following **first 11 descriptor bytes** from feature `0x8100`:

```text
01 05 01 01 01 0C 06 00 FF 0A 04
```

The layout uses memory model 1, profile format 5, one profile, and six 255-byte sectors. The remaining five descriptor bytes are recorded but not compared by this guard.

Sector 0 is the directory. An existing directory must have a valid CRC, an enabled first entry pointing to sector 1–5, and the expected terminator. A blank directory initializes user sector 1. Mode must be 1 or 2, with the active address matching the user profile or factory address `0x0101`.

An existing user profile must pass CRC validation. First-time initialization may clone factory `0x0101` only after checking its expected F-key bindings, static-effect records, and disabled custom-animation selector. Factory data is read, **never written**.

### Modified profile bytes

Offsets are zero-based within a 255-byte profile:

| Offsets | Meaning | Save behavior |
| --- | --- | --- |
| 28–29 | Idle threshold, uint16 little-endian seconds | Changed only when timers are requested |
| 30–31 | Lights-off threshold, uint16 little-endian seconds | Changed only when timers are requested |
| 208–251 | Four 11-byte lighting records | Each becomes the same static RGB effect |
| 252 | Custom-animation selector | Must be zero; never silently disabled |
| 253–254 | CRC, big-endian | Recomputed after profile changes |
| All other bytes | Bindings, metadata, other settings | Preserved from the source profile |

Each lighting record is `[01, R, G, B, 00, 00, 00, 00, 00, 00, 00]`. The `01` is the stored static-effect ID, not a runtime RGB feature effect index. Active and idle records deliberately receive the same color.

The CRC is CRC-16/CCITT-FALSE: polynomial `0x1021`, initial value `0xFFFF`, over bytes 0–252; stored most-significant byte first. The check value for ASCII `123456789` is `0x29B1`.

## Save transaction and safety boundaries

[native/onboard.h](../native/onboard.h) performs these steps:

1. Read/validate descriptor, directory, profile, mode, and active address. Reject unsupported layouts or custom-animation selectors.
2. Copy the source profile; change only lighting records, optional timers, and CRC. If timers were requested, require active-timer read access before writing.
3. Compare desired sector bytes with the originals. If changes are needed, create and flush a backup before starting any flash operation.
4. Re-read the original directory/profile after backup. Abort if either differs, to detect a competing writer.
5. Write the profile first. On first-time initialization, write the directory **last**, after the profile is verified.
6. Verify the complete final profile and directory, even if no write was necessary.
7. Select onboard mode and the profile; release software RGB control; verify the selected mode/profile and control state.
8. Read active timers and compare them with stored values. Requested timer mismatches fail the operation.

This is **not an atomic multi-sector transaction**. Backups, ordering, and readback reduce risk; they cannot guarantee recovery from unplugging or power loss during a write. There is no automatic rollback.

### `0x8100` functions used

| Function byte | Operation / parameters |
| --- | --- |
| `0x00` | Read descriptor |
| `0x10` / `0x20` | Set mode (one byte) / read mode |
| `0x30` / `0x40` | Set active profile (two-byte big-endian address) / read active profile |
| `0x50` | Read 16 bytes: big-endian sector, big-endian offset |
| `0x60` | Begin sector write: `[0, sector, 0, 0, 0, 255]` |
| `0x70` | Write the next 16-byte chunk; final chunk padded with `0xFF` |
| `0x80` | Commit, followed by full sector readback |

The final read chunk starts at offset 239 to stay within 255 bytes. Chunk writes advance a device-side cursor: replaying a lost-acknowledgement chunk could corrupt the sector. A missing commit acknowledgement is accepted only if complete readback matches the desired bytes.

For RGB feature `0x8071`, function `0x50` with `[1,0,0]` releases software control; `[0]` queries it. Function `0x70` with `[0]` reads active timers. Its payload offsets 3–4 and 5–6 contain idle/off seconds **big-endian**, unlike the little-endian stored profile fields.

### Backup format

Backup JSON version 1 includes `device`, `wpid`, `size`, `sector`, `mode`, `active`, and hexadecimal strings for `descriptor`, `directory`, `profile`, and `source`.

- `profile` is the original user-sector content, potentially all `FF` on first initialization.
- `source` is the validated profile used as the editing base, potentially cloned factory data.
- `directory` is the original directory, not its desired replacement.

Files are created with mode `0600` and exclusive/no-symlink flags; successful writes require `fflush`, `fsync`, and close to complete. The GUI creates its backup directory with private permissions. A partial file can remain if backup creation fails, but the save then stops before profile writes. See [recovery guidance](TROUBLESHOOTING.md#backups-and-recovery).

## Independent hardware brightness

[native/brightness.h](../native/brightness.h) uses feature **`0x8040`**, version 0. It requires the observed capabilities: minimum 0, maximum 100, five steps, flags `0x03`.

Function `0x00` reads capability data; `0x10` reads the current two-byte big-endian level; `0x20` sets that level. Only **0, 12, 25, 50, 100** are accepted. A fresh read precedes any setter, identical values are skipped, and a changed value must read back exactly. Lost setter acknowledgements are not blindly retried.

This code does not write `0x8100` profile memory. Whether the firmware itself retains the hardware level across reconnects remains unverified. Continuous 75% adjustment belongs to the separate HSV Color brightness control and is stored as RGB.
