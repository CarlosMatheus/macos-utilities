# mkv-quicklook — spacebar Quick Look playback for `.mkv` on macOS

Press **spacebar** on any `.mkv` file in Finder and it **plays instantly** in the
Quick Look panel — with a scrubber, play/pause, and instant seeking — the way
`.mp4` files always have.

Everything is **native Swift**: a hand-written Matroska (EBML) demuxer feeds
compressed frames straight into CoreMedia sample-buffer renderers.
**No ffmpeg, no third-party libraries, no temp files, nothing written to disk.**
Startup is constant-time regardless of file size: only the file's headers and
seek index are read up front (measured **0.8 ms** on a 1.9 GB recording).

> Built and tested on **macOS 26.5.2** (Apple Silicon), with OBS recordings
> (H.264 + AAC in Matroska) as the primary target.

---

## How audio works (the sandbox detour)

macOS's sandbox for third-party Quick Look extensions **blocks audio output
in-process** — `AVSampleBufferAudioRenderer` cannot even be created inside the
extension (CoreAudio is unreachable; Apple's own `.mp4` preview plays sound
because it runs outside that sandbox, and this is why no other QL video plugin
plays audio).

The workaround: the extension ships compressed audio packets over XPC to
**`mkvql-audio-helper`**, a tiny user LaunchAgent that runs *outside* the
sandbox and renders them. Lip-sync is drift-free because both processes anchor
to the same hardware host clock ("media time M = host time H at rate R"). The
helper is launched on demand by `launchd`, exits after ~45 s of idle, and is
removed by `uninstall.sh`. If the helper is unreachable, previews degrade to
silent video with a `🔇 no audio` badge instead of failing.

---

## What you get

| Action | Result |
|---|---|
| **Spacebar** on a `.mkv` | Plays immediately in Quick Look **with sound**: auto-play, play/pause, scrubber, time labels, click-to-pause |
| Any file size | Same instant startup — a 2 GB, 100-minute recording opens as fast as a 1 MB clip |
| Scrubbing | Keyframe previews while dragging; exact-frame landing on release (Cues-indexed, <1 ms even at minute 101 of a 103-minute file) |
| Unsupported video codec | Quick Look falls back to the plain icon preview |
| Unsupported audio codec / helper unreachable | Video still plays, silent, with a note |

**Video codecs:** H.264/AVC ✓ (hardware), HEVC/H.265 ✓ (hardware), AV1 ✓ on
Macs with AV1 decode (M3+). VP9 is not decodable by macOS and falls back.
**Audio codecs:** AAC (incl. HE-AAC) ✓, MP3 ✓, AC-3/E-AC-3 ✓, PCM ✓, Opus
best-effort — rendered via the out-of-sandbox helper (see below).
**Handled Matroska features:** SimpleBlock + BlockGroup, all three lacing
modes (Xiph/EBML/fixed), header-stripping compression, B-frame reordering,
files with or without Cues (a cluster index is built on the fly if needed),
multi-track files (first decodable video + default audio track).

---

## Install / reinstall

```bash
./install.sh
```

Builds and installs `~/Applications/MKV Quick Look.app` containing the
Quick Look extension (`MkvQuickLook.appex`), ad-hoc signs both, registers them
with LaunchServices/pluginkit, and resets the Quick Look cache.

**Requirements:** macOS 14+ with Xcode Command Line Tools
(`xcode-select --install` provides `swiftc`, `clang`, `codesign`).
No paid Apple account needed.

## Uninstall

```bash
./uninstall.sh
```

---

## How it works

A `.mkv` is an EBML container: nested variable-length elements holding track
descriptions (`Tracks`), a seek index (`Cues`), and interleaved compressed
frames (`Cluster` → `SimpleBlock`/`BlockGroup`). The extension:

1. **Parses headers only** — `Info`, `Tracks`, `Cues` (~a few hundred KB even
   for huge files). Frame data is read lazily during playback.
2. **Maps codecs to CoreMedia** — the track's `CodecPrivate` becomes the
   `avcC`/`hvcC` atom of a `CMVideoFormatDescription`; AAC's
   AudioSpecificConfig is wrapped in an ESDS magic cookie (validated against
   `AudioConverter`).
3. **Feeds renderers directly** — each demuxed frame is wrapped (zero
   re-encode) in a `CMSampleBuffer` and enqueued in decode order (B-frame PTS
   handled by VideoToolbox) into an `AVSampleBufferDisplayLayer`, all clocked
   by an `AVSampleBufferRenderSynchronizer`. Demuxing is pull-based
   (`requestMediaDataWhenReady`), memory-capped, and runs on one serial queue.
4. **Seeks via Cues** — binary-search the index, jump to the cluster, flush
   renderers, resume from the keyframe at/before the target.

```
.mkv ──EBML demux──▶ compressed frames ──CMSampleBuffer──▶ AVSampleBufferDisplayLayer
        (Swift)          (no re-encode,        │                    ▲
                          no temp files)       └── AVSampleBufferRenderSynchronizer
```

## Repository layout

```
mkv_open_project/
├── install.sh / uninstall.sh
├── README.md
└── src/
    ├── app/                        # host app (required to carry the .appex)
    │   ├── main.swift
    │   └── Info.plist
    ├── quicklook-extension/
    │   ├── EBML.swift              # EBML primitives + buffered pread file reader
    │   ├── MKVDemuxer.swift        # Tracks/Cues/Cluster/lacing demuxer
    │   ├── CodecSetup.swift        # CMFormatDescription + CMSampleBuffer builders
    │   ├── PlayerEngine.swift      # renderer feeding, sync, seek, EOF
    │   ├── PlayerView.swift        # scrubber/controls UI
    │   ├── PreviewViewController.swift  # QLPreviewingController entry point
    │   ├── AudioRelay.swift        # XPC client shipping audio to the helper
    │   ├── ObjCShim.h / .m         # ObjC exception catcher + nil-safe renderer init
    │   ├── Info.plist              # claims UTI org.matroska.mkv
    │   └── entitlements.plist      # sandbox + mach-lookup exceptions (incl. helper)
    ├── helper/
    │   ├── AudioHelperProtocol.swift  # shared XPC contract + packet wire format
    │   ├── main.swift              # mkvql-audio-helper LaunchAgent daemon
    │   └── agent.plist.template    # launchd on-demand service definition
    └── tools/
        └── mkvprobe.swift          # dev/test harness (see below)
```

## Developer harness

`mkvprobe` exercises every layer against real files:

```bash
swiftc -O -parse-as-library -target arm64-apple-macos14.0 \
  -import-objc-header src/quicklook-extension/ObjCShim.h \
  src/quicklook-extension/{EBML,MKVDemuxer,CodecSetup,PlayerEngine}.swift \
  src/tools/mkvprobe.swift ObjCShim.o -o mkvprobe \
  -framework CoreMedia -framework VideoToolbox -framework AudioToolbox \
  -framework CoreVideo -framework AVFoundation

./mkvprobe info file.mkv         # tracks, codecs, cues, format descriptions
./mkvprobe validate file.mkv     # full demux + NALU chain checks
./mkvprobe decode file.mkv       # VideoToolbox-decodes every frame
./mkvprobe audiodecode file.mkv  # AudioConverter decode (cookie validation)
./mkvprobe seektest file.mkv 90  # seek + keyframe verification
./mkvprobe playtest file.mkv 3   # headless end-to-end playback run
./mkvprobe lacetest              # lacing parser unit tests
```

## Troubleshooting

- **Spacebar still shows the generic icon** — run `killall Finder`, then try
  again. Check the extension is registered: `pluginkit -m | grep mkvql`
  (should print a line ending in `MkvQuickLook.appex`). Also check
  System Settings → General → Login Items & Extensions → Quick Look.
- **macOS refuses the ad-hoc signature** (extension registered but never
  launches, no crash logs): re-sign with a free Apple Development
  certificate — create one via Xcode → Settings → Accounts, find its name
  with `security find-identity -v -p codesigning`, then:
  ```bash
  APP="$HOME/Applications/MKV Quick Look.app"
  ID="Apple Development: your@appleid (XXXXXXXXXX)"
  codesign --force --sign "$ID" \
    --entitlements src/quicklook-extension/entitlements.plist \
    "$APP/Contents/PlugIns/MkvQuickLook.appex"
  codesign --force --sign "$ID" "$APP"
  pluginkit -a "$APP/Contents/PlugIns/MkvQuickLook.appex"
  qlmanage -r && killall -9 quicklookd
  ```
- **Debugging a broken preview** — the extension writes breadcrumbs to
  `~/Library/Containers/local.mkvql.host.quicklook/Data/tmp/mkvql_debug.txt`
  and uncaught exceptions to `mkvql_exception.txt` next to it. Crashes land in
  `~/Library/Logs/DiagnosticReports/MkvQL-*.ips`.
- **A specific file won't preview** — run `./mkvprobe info that-file.mkv`; it
  prints exactly which track/codec is the problem.
- **No sound in previews** — check the helper agent is loaded:
  `launchctl print gui/$(id -u)/local.mkvql.audiohelper | head -5` (rerun
  `./install.sh` if missing), and query it live with `./mkvprobe helperstats`
  while a preview is open (packetsReceived should be climbing at rate=1.0).
