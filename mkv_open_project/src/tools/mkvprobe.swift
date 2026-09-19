//
//  mkvprobe.swift
//  Test harness for the MKV demuxer + codec setup. Not shipped — used by
//  install-time smoke tests and development.
//
//  Usage:
//    mkvprobe info <file>
//    mkvprobe validate <file>
//    mkvprobe decode <file> [maxFrames]
//    mkvprobe audiodecode <file> [maxPackets]
//    mkvprobe seektest <file> <seconds>
//    mkvprobe lacetest
//

import Foundation
import CoreMedia
import VideoToolbox
import AudioToolbox

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(("FAIL: " + msg + "\n").data(using: .utf8)!)
    exit(1)
}

func fmtNs(_ ns: Int64?) -> String {
    guard let ns else { return "?" }
    return String(format: "%.3fs", Double(ns) / 1e9)
}

// MARK: - info

func cmdInfo(_ url: URL) throws {
    let t0 = Date()
    let dx = try MKVDemuxer(url: url)
    let dt = Date().timeIntervalSince(t0)
    print("docType:        \(dx.docType)")
    print("timestampScale: \(dx.timestampScale) ns/tick")
    print("duration:       \(fmtNs(dx.durationNs))")
    print("cues loaded:    \(dx.cuesLoaded), index entries: \(dx.clusterIndex.count)")
    if let f = dx.clusterIndex.first, let l = dx.clusterIndex.last {
        print("index range:    \(fmtNs(f.ptsNs)) @\(f.offset)  ..  \(fmtNs(l.ptsNs)) @\(l.offset)")
    }
    print("header parse:   \(String(format: "%.1f ms", dt * 1000))")
    for t in dx.tracks {
        var line = "track #\(t.number) type=\(t.type) codec=\(t.codecID)"
        line += " priv=\(t.codecPrivate?.count ?? 0)B"
        if t.isVideo { line += " \(t.pixelWidth)x\(t.pixelHeight)" }
        if t.isAudio { line += " \(t.samplingFrequency)Hz ch=\(t.channels) bits=\(t.bitDepth.map(String.init) ?? "-")" }
        if let dd = t.defaultDurationNs { line += " frameDur=\(dd)ns" }
        if t.headerStripPrefix != nil { line += " [headerStrip]" }
        if t.hasUnsupportedEncoding { line += " [UNSUPPORTED ENCODING]" }
        print(line)
        if t.isVideo {
            do {
                let fd = try CodecSetup.videoFormatDescription(for: t)
                let dims = CMVideoFormatDescriptionGetDimensions(fd)
                print("   video format desc: OK \(dims.width)x\(dims.height) nalLen=\(CodecSetup.naluLengthSize(for: t) ?? 0)")
            } catch { print("   video format desc: \(error)") }
        }
        if t.isAudio {
            do {
                let fd = try CodecSetup.audioFormatDescription(for: t)
                let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)!.pointee
                print("   audio format desc: OK rate=\(asbd.mSampleRate) ch=\(asbd.mChannelsPerFrame) fpp=\(asbd.mFramesPerPacket)")
            } catch { print("   audio format desc: \(error)") }
        }
    }
}

// MARK: - validate

func cmdValidate(_ url: URL) throws {
    let dx = try MKVDemuxer(url: url)
    var count: [UInt64: Int] = [:]
    var bytes: [UInt64: Int] = [:]
    var keyframes: [UInt64: Int] = [:]
    var firstPts: [UInt64: Int64] = [:]
    var lastPts: [UInt64: Int64] = [:]
    var audioNonMonotonic = 0
    var naluErrors = 0

    let videoTracks = dx.tracks.filter { $0.isVideo }
    let naluSizes = Dictionary(uniqueKeysWithValues: videoTracks.compactMap { t in
        CodecSetup.naluLengthSize(for: t).map { (t.number, $0) }
    })

    let t0 = Date()
    while let s = try dx.nextSample() {
        count[s.trackNumber, default: 0] += 1
        bytes[s.trackNumber, default: 0] += s.data.count
        if s.isKeyframe { keyframes[s.trackNumber, default: 0] += 1 }
        if firstPts[s.trackNumber] == nil { firstPts[s.trackNumber] = s.ptsNs }
        if let prev = lastPts[s.trackNumber], let track = dx.track(number: s.trackNumber),
           track.isAudio, s.ptsNs < prev {
            audioNonMonotonic += 1
        }
        lastPts[s.trackNumber] = s.ptsNs

        // AVC/HEVC frames must be a clean chain of length-prefixed NALUs.
        if let nl = naluSizes[s.trackNumber] {
            var idx = 0
            let d = s.data
            let n = d.count
            var ok = true
            while idx + nl <= n {
                var len = 0
                for k in 0..<nl { len = (len << 8) | Int(d[d.startIndex + idx + k]) }
                idx += nl + len
                if len == 0 { ok = false; break }
            }
            if !ok || idx != n { naluErrors += 1 }
        }
    }
    let dt = Date().timeIntervalSince(t0)

    for t in dx.tracks {
        let n = count[t.number] ?? 0
        print("track #\(t.number) \(t.codecID): \(n) samples, \(bytes[t.number] ?? 0) bytes, " +
              "\(keyframes[t.number] ?? 0) keyframes, pts \(fmtNs(firstPts[t.number]))..\(fmtNs(lastPts[t.number]))")
    }
    print("demux time: \(String(format: "%.1f ms", dt * 1000))")
    print("NALU chain errors: \(naluErrors)")
    print("audio pts regressions: \(audioNonMonotonic)")
    if naluErrors > 0 { fail("NALU validation failed") }
}

// MARK: - decode (VideoToolbox)

final class DecodeCounter {
    let lock = NSLock()
    var decoded = 0
    var errors = 0
    var firstDims: CGSize?
}

func cmdDecode(_ url: URL, limit: Int) throws {
    let dx = try MKVDemuxer(url: url)
    guard let vt = dx.tracks.first(where: { $0.isVideo }) else { fail("no video track") }
    dx.setEnabledTracks([vt.number])
    let fmt = try CodecSetup.videoFormatDescription(for: vt)

    var session: VTDecompressionSession?
    let st = VTDecompressionSessionCreate(allocator: nil,
                                          formatDescription: fmt,
                                          decoderSpecification: nil,
                                          imageBufferAttributes: nil,
                                          outputCallback: nil,
                                          decompressionSessionOut: &session)
    guard st == noErr, let session else { fail("VTDecompressionSessionCreate: \(st)") }

    let counter = DecodeCounter()
    var submitted = 0
    let t0 = Date()
    while submitted < limit, let s = try dx.nextSample() {
        guard s.trackNumber == vt.number else { continue }
        let sb = try CodecSetup.makeSampleBuffer(s, format: fmt, isVideo: true)
        submitted += 1
        let dst = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb,
                                                    flags: [._EnableAsynchronousDecompression],
                                                    infoFlagsOut: nil) { status, _, image, _, _ in
            counter.lock.lock()
            if status == noErr, let image {
                counter.decoded += 1
                if counter.firstDims == nil {
                    counter.firstDims = CGSize(width: CVPixelBufferGetWidth(image),
                                               height: CVPixelBufferGetHeight(image))
                }
            } else {
                counter.errors += 1
            }
            counter.lock.unlock()
        }
        if dst != noErr { fail("DecodeFrame submit failed: \(dst) after \(submitted) frames") }
    }
    VTDecompressionSessionWaitForAsynchronousFrames(session)
    let dt = Date().timeIntervalSince(t0)
    VTDecompressionSessionInvalidate(session)

    print("submitted: \(submitted), decoded: \(counter.decoded), errors: \(counter.errors)")
    if let d = counter.firstDims { print("first frame: \(Int(d.width))x\(Int(d.height))") }
    print("decode time: \(String(format: "%.1f ms", dt * 1000)) " +
          "(\(String(format: "%.0f fps", Double(counter.decoded) / max(dt, 0.001))))")
    if counter.decoded != submitted || counter.errors > 0 { fail("decode mismatch") }
}

// MARK: - audiodecode (AudioConverter)

final class PacketFeeder {
    var packets: [Data] = []
    var index = 0
    var channels: UInt32 = 2
    let dataBuf = UnsafeMutableRawPointer.allocate(byteCount: 1 << 21, alignment: 16)
    let descBuf = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: 1)
    deinit { dataBuf.deallocate(); descBuf.deallocate() }
}

let kFeederOut: OSStatus = 890_001  // custom "out of packets" status

let feederProc: AudioConverterComplexInputDataProc = { _, ioNumPackets, ioData, outDesc, userData in
    let feeder = Unmanaged<PacketFeeder>.fromOpaque(userData!).takeUnretainedValue()
    guard feeder.index < feeder.packets.count else {
        ioNumPackets.pointee = 0
        return kFeederOut
    }
    let pkt = feeder.packets[feeder.index]
    feeder.index += 1
    pkt.copyBytes(to: UnsafeMutableRawBufferPointer(start: feeder.dataBuf, count: 1 << 21))
    ioData.pointee.mNumberBuffers = 1
    ioData.pointee.mBuffers.mData = feeder.dataBuf
    ioData.pointee.mBuffers.mDataByteSize = UInt32(pkt.count)
    ioData.pointee.mBuffers.mNumberChannels = feeder.channels
    feeder.descBuf.pointee = AudioStreamPacketDescription(mStartOffset: 0,
                                                          mVariableFramesInPacket: 0,
                                                          mDataByteSize: UInt32(pkt.count))
    outDesc?.pointee = feeder.descBuf
    ioNumPackets.pointee = 1
    return noErr
}

func tryAudioDecode(track: MKVTrack, packets: [Data], label: String) -> Int? {
    guard let fmt = try? CodecSetup.audioFormatDescription(for: track),
          var inASBD = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee else {
        print("\(label): could not build format description")
        return nil
    }
    let ch = max(inASBD.mChannelsPerFrame, 1)
    var outASBD = AudioStreamBasicDescription(mSampleRate: inASBD.mSampleRate,
                                              mFormatID: kAudioFormatLinearPCM,
                                              mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                              mBytesPerPacket: 4 * ch,
                                              mFramesPerPacket: 1,
                                              mBytesPerFrame: 4 * ch,
                                              mChannelsPerFrame: ch,
                                              mBitsPerChannel: 32,
                                              mReserved: 0)
    var converter: AudioConverterRef?
    let cst = AudioConverterNew(&inASBD, &outASBD, &converter)
    guard cst == noErr, let converter else {
        print("\(label): AudioConverterNew failed (\(cst))")
        return nil
    }
    defer { AudioConverterDispose(converter) }

    var cookieSize = 0
    if let cookie = CMAudioFormatDescriptionGetMagicCookie(fmt, sizeOut: &cookieSize), cookieSize > 0 {
        let sst = AudioConverterSetProperty(converter, kAudioConverterDecompressionMagicCookie,
                                            UInt32(cookieSize), cookie)
        if sst != noErr {
            print("\(label): set cookie failed (\(sst))")
            return nil
        }
    }

    let feeder = PacketFeeder()
    feeder.packets = packets
    feeder.channels = ch
    let ctx = Unmanaged.passUnretained(feeder).toOpaque()

    var totalFrames = 0
    let framesPerCall: UInt32 = 4096
    var out = [Float](repeating: 0, count: Int(framesPerCall) * Int(ch))
    while true {
        var ioFrames = framesPerCall
        let st: OSStatus = out.withUnsafeMutableBytes { raw in
            var abl = AudioBufferList(mNumberBuffers: 1,
                                      mBuffers: AudioBuffer(mNumberChannels: ch,
                                                            mDataByteSize: UInt32(raw.count),
                                                            mData: raw.baseAddress))
            return AudioConverterFillComplexBuffer(converter, feederProc, ctx, &ioFrames, &abl, nil)
        }
        totalFrames += Int(ioFrames)
        if st == kFeederOut || ioFrames == 0 { break }
        if st != noErr {
            print("\(label): FillComplexBuffer failed (\(st)) after \(totalFrames) frames")
            return nil
        }
    }
    print("\(label): decoded \(totalFrames) PCM frames from \(packets.count) packets")
    return totalFrames
}

func cmdAudioDecode(_ url: URL, limit: Int) throws {
    let dx = try MKVDemuxer(url: url)
    guard let at = dx.tracks.first(where: { $0.isAudio }) else { fail("no audio track") }
    dx.setEnabledTracks([at.number])
    var packets: [Data] = []
    while packets.count < limit, let s = try dx.nextSample() {
        if s.trackNumber == at.number { packets.append(s.data) }
    }
    print("collected \(packets.count) audio packets (\(at.codecID))")
    if CodecSetup.isPCM(at.codecID) {
        print("PCM track — no decode needed")
        return
    }

    CodecSetup.aacCookieUseRawASC = false
    let esdsResult = tryAudioDecode(track: at, packets: packets, label: "esds-cookie")
    var rawResult: Int?
    if at.codecID.hasPrefix("A_AAC") {
        CodecSetup.aacCookieUseRawASC = true
        rawResult = tryAudioDecode(track: at, packets: packets, label: "raw-ASC-cookie")
        CodecSetup.aacCookieUseRawASC = false
    }
    guard esdsResult != nil || rawResult != nil else { fail("no cookie style decodes") }
    if esdsResult == nil, rawResult != nil {
        print("NOTE: only raw-ASC cookie works — CodecSetup default needs changing!")
    }
}

// MARK: - seektest

func cmdSeekTest(_ url: URL, seconds: Double) throws {
    let dx = try MKVDemuxer(url: url)
    let target = Int64(seconds * 1e9)
    let t0 = Date()
    let landed = dx.seek(toNs: target)
    let seekMs = Date().timeIntervalSince(t0) * 1000
    print("seek(\(seconds)s) landed at cluster pts \(fmtNs(landed)) in \(String(format: "%.2f ms", seekMs))")

    var shown = 0
    var firstVideoChecked = false
    while shown < 10, let s = try dx.nextSample() {
        let track = dx.track(number: s.trackNumber)
        let kind = track?.isVideo == true ? "V" : (track?.isAudio == true ? "A" : "?")
        print("  [\(kind)] pts=\(fmtNs(s.ptsNs)) key=\(s.isKeyframe) size=\(s.data.count)")
        if kind == "V", !firstVideoChecked {
            firstVideoChecked = true
            if !s.isKeyframe { fail("first video sample after seek is not a keyframe") }
            if s.ptsNs > target { print("  note: first video pts is after target (short GOP head)") }
        }
        shown += 1
    }
    if !firstVideoChecked { fail("no video sample after seek") }
    print("OK: first video sample after seek is a keyframe")
}

// MARK: - playtest (headless engine run)

func cmdPlayTest(_ url: URL, seconds: Double) throws {
    let engine = try PlayerEngine(url: url)
    engine.isMuted = true
    var endedFlag = false
    engine.onEnded = { endedFlag = true }
    engine.onVideoError = { msg in fail("video renderer error: \(msg)") }
    if let reason = engine.audioUnavailableReason {
        print("note: audio unavailable — \(reason)")
    }
    engine.start(autoplay: true)

    let t0 = Date()
    while Date().timeIntervalSince(t0) < seconds {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
    let cur = engine.currentSeconds
    print("after \(String(format: "%.1f", seconds))s wall: currentTime=\(String(format: "%.2f", cur))s " +
          "playing=\(engine.isPlaying) ended=\(endedFlag)")
    print("enqueued: video=\(engine.videoEnqueuedCount) audio=\(engine.audioEnqueuedCount)")

    // Mid-stream seek exercise (only meaningful for longer files).
    if engine.durationSeconds > 4, !endedFlag {
        let target = engine.durationSeconds / 2
        engine.seek(to: target, andPlay: true)
        let s0 = Date()
        while Date().timeIntervalSince(s0) < 1.5 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        let after = engine.currentSeconds
        print("after seek to \(String(format: "%.1f", target))s: currentTime=\(String(format: "%.2f", after))s " +
              "settle=\(String(format: "%.0f", engine.lastSeekSettleMs))ms")
        if abs(after - target) > 4 { engine.teardown(); fail("seek did not land near target") }

        // Scrub gesture: begin (pauses), preview, end — MUST restore playback.
        let scrubTarget = target + 30
        engine.beginScrub()
        engine.scrubPreview(to: scrubTarget)
        engine.endScrub(at: scrubTarget)
        let s2 = Date()
        while Date().timeIntervalSince(s2) < 1.2 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        print("after scrub gesture to \(String(format: "%.1f", scrubTarget))s: " +
              "playing=\(engine.isPlaying) currentTime=\(String(format: "%.2f", engine.currentSeconds))s " +
              "settle=\(String(format: "%.0f", engine.lastSeekSettleMs))ms")
        if !engine.isPlaying { engine.teardown(); fail("did not resume playing after scrub gesture") }
        if abs(engine.currentSeconds - scrubTarget) > 4 { engine.teardown(); fail("scrub landed wrong") }
    }

    engine.teardown()
    if engine.videoEnqueuedCount < 10 { fail("video pipeline stalled (only \(engine.videoEnqueuedCount) frames)") }
    let expectedMin = min(seconds * 0.5, max(engine.durationSeconds - 0.5, 0.2))
    if cur < expectedMin { fail("timebase did not advance (\(cur) < \(expectedMin))") }
    print("OK: playback pipeline runs, timebase advances, frames consumed")
}

// MARK: - helperstats (query the audio helper LaunchAgent)

func cmdHelperStats() {
    let conn = NSXPCConnection(machServiceName: kAudioHelperServiceName, options: [])
    conn.remoteObjectInterface = NSXPCInterface(with: AudioHelperProtocol.self)
    conn.resume()
    let sem = DispatchSemaphore(value: 0)
    var reached = false
    guard let p = conn.remoteObjectProxyWithErrorHandler({ err in
        print("helper unreachable: \(err.localizedDescription)")
        sem.signal()
    }) as? AudioHelperProtocol else { fail("could not create proxy") }
    p.stats { received, timebase, rate, failed in
        print("helper: packetsReceived=\(received) timebase=\(String(format: "%.2f", timebase))s " +
              "rate=\(rate) rendererFailed=\(failed)")
        reached = true
        sem.signal()
    }
    if sem.wait(timeout: .now() + 3) == .timedOut { fail("helper stats timeout") }
    conn.invalidate()
    if !reached { exit(1) }
}

// MARK: - lacetest

func cmdLaceTest() {
    func run(_ name: String, payload: [UInt8], expect: [Int]) {
        var cur = ByteCursor(Data(payload))
        do {
            _ = try cur.vint()      // track number
            _ = try cur.int16BE()   // rel timestamp
            let flags = try cur.byte()
            let sizes = try mkvParseLaceSizes(&cur, laceMode: flags & 0x06, payloadSize: payload.count)
            if sizes == expect {
                print("lace \(name): OK \(sizes)")
            } else {
                fail("lace \(name): got \(sizes), expected \(expect)")
            }
        } catch {
            fail("lace \(name): \(error)")
        }
    }

    // No lacing: track 1, ts 0, flags 0x80, 7-byte frame.
    run("none", payload: [0x81, 0, 0, 0x80] + [UInt8](repeating: 0xAA, count: 7), expect: [7])

    // Xiph: 3 frames of 3, 5, 2 bytes.
    run("xiph", payload: [0x81, 0, 0, 0x02, 0x02, 3, 5]
        + [UInt8](repeating: 1, count: 10), expect: [3, 5, 2])

    // Xiph with a 255 continuation: frames of 255 and 4 bytes.
    run("xiph255", payload: [0x81, 0, 0, 0x02, 0x01, 255, 0]
        + [UInt8](repeating: 2, count: 259), expect: [255, 4])

    // Fixed: 4 equal frames of 5 bytes.
    run("fixed", payload: [0x81, 0, 0, 0x04, 0x03]
        + [UInt8](repeating: 3, count: 20), expect: [5, 5, 5, 5])

    // EBML: frames 500, 300, 200. First size = 2-byte vint 0x41F4 (500).
    // Delta -200 = 2-byte signed vint: bias 8191, 8191-200 = 7991 → 0x5F 0x37.
    run("ebml", payload: [0x81, 0, 0, 0x06, 0x02, 0x41, 0xF4, 0x5F, 0x37]
        + [UInt8](repeating: 4, count: 1000), expect: [500, 300, 200])

    print("all lace tests passed")
}

// MARK: - main

@main
struct MKVProbe {
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            print("usage: mkvprobe <info|validate|decode|audiodecode|seektest|lacetest> [file] [args]")
            exit(2)
        }
        let cmd = args[1]

        do {
            switch cmd {
            case "lacetest":
                cmdLaceTest()
            case "helperstats":
                cmdHelperStats()
            case "playtest":
                guard args.count >= 3 else { fail("missing file argument") }
                let secs = args.count > 3 ? (Double(args[3]) ?? 3.0) : 3.0
                try cmdPlayTest(URL(fileURLWithPath: args[2]), seconds: secs)
            case "info", "validate", "decode", "audiodecode", "seektest":
                guard args.count >= 3 else { fail("missing file argument") }
                let url = URL(fileURLWithPath: args[2])
                switch cmd {
                case "info":        try cmdInfo(url)
                case "validate":    try cmdValidate(url)
                case "decode":      try cmdDecode(url, limit: args.count > 3 ? Int(args[3]) ?? Int.max : Int.max)
                case "audiodecode": try cmdAudioDecode(url, limit: args.count > 3 ? Int(args[3]) ?? 4000 : 4000)
                case "seektest":
                    guard args.count >= 4, let secs = Double(args[3]) else { fail("seektest needs <seconds>") }
                    try cmdSeekTest(url, seconds: secs)
                default: break
                }
            default:
                fail("unknown command \(cmd)")
            }
        } catch {
            fail("\(error)")
        }
    }
}
