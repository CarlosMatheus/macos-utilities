//
//  PlayerEngine.swift
//  Plays a Matroska file by feeding demuxed compressed samples directly to
//  AVSampleBuffer renderers — no remux, no temp files, no ffmpeg.
//
//  All demuxing/feeding happens on one serial queue; UI-facing callbacks are
//  delivered on the main queue.
//

import Foundation
import AVFoundation
import CoreMedia
import os

let mkvLogger = Logger(subsystem: "local.mkvql", category: "engine")

/// File breadcrumbs — the unified log is unreliable from sandboxed QL
/// extensions, and this survives crashes.
func mkvCrumb(_ s: String) {
    let line = "\(Date()) \(s)\n"
    let path = NSTemporaryDirectory() + "mkvql_debug.txt"
    if let h = FileHandle(forWritingAtPath: path) {
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: line.data(using: .utf8)!)
    } else {
        try? line.write(toFile: path, atomically: true, encoding: .utf8)
    }
}

private func cmTimeNs(_ ns: Int64) -> CMTime {
    CMTime(value: ns, timescale: 1_000_000_000)
}

final class PlayerEngine {

    // MARK: Public surface (main thread unless noted)

    let displayLayer = AVSampleBufferDisplayLayer()
    private(set) var videoTrack: MKVTrack?
    private(set) var audioTrack: MKVTrack?
    /// Non-nil when the file has an audio track we cannot decode.
    private(set) var audioUnavailableReason: String?

    var durationSeconds: Double { Double(durationNs) / 1e9 }
    var currentSeconds: Double { synchronizer.currentTime().seconds.isFinite ? synchronizer.currentTime().seconds : 0 }
    var isPlaying: Bool { synchronizer.rate > 0 }

    var onEnded: (() -> Void)?              // main queue
    var onVideoError: ((String) -> Void)?   // main queue

    // MARK: Internals

    private let queue = DispatchQueue(label: "local.mkvql.engine")
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    // The display layer itself is the queued video renderer (classic API —
    // the macOS 14 `sampleBufferRenderer` indirection throws when the appex
    // runs sandboxed under Quick Look).
    private var videoRenderer: AVQueuedSampleBufferRendering { displayLayer }
    // Nil when the sandbox blocks CoreAudio (created via ObjC so nil is safe).
    private let audioRenderer: AVSampleBufferAudioRenderer? = MKVMakeAudioRenderer()
    private var audioAttached = false

    private let demuxer: MKVDemuxer
    private var videoFormat: CMVideoFormatDescription!
    private var audioFormat: CMAudioFormatDescription?

    private var videoQueue: [DemuxedSample] = []
    private var audioQueue: [DemuxedSample] = []
    private var bufferedBytes = 0
    private let maxBufferedBytes = 48 << 20
    private var eofReached = false
    private var audioSkipUntilNs = Int64.min
    private var maxEnqueuedPtsNs = Int64.min
    private var endObserver: Any?
    private var endObserverArmed = false
    private var statusObservations: [NSKeyValueObservation] = []
    private var tornDown = false

    private var durationNs: Int64

    /// Diagnostics for tests/logging.
    private(set) var videoEnqueuedCount = 0
    private(set) var audioEnqueuedCount = 0
    /// Milliseconds from the last exact-seek call until the frame at/after the
    /// target was handed to the renderer (-1 until a seek completes).
    private(set) var lastSeekSettleMs: Double = -1

    private var wasPlayingBeforeScrub = false
    private var burnTargetNs = Int64.min
    private var seekIssuedAt: Date?

    // Out-of-sandbox audio path (helper LaunchAgent over XPC).
    private var relay: AudioRelay?
    private var audioViaRelay = false
    private var relayTimer: DispatchSourceTimer?
    private var lastRelaySentPts = Int64.min
    private var relayMuted = false

    // MARK: Setup

    init(url: URL) throws {
        demuxer = try MKVDemuxer(url: url)
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = CGColor(gray: 0, alpha: 1)

        // Pick the first decodable video track — required for a preview.
        var pickedVideo: (MKVTrack, CMVideoFormatDescription)?
        var videoProblem: Error = MKVError.unsupported("no video track")
        for t in demuxer.tracks where t.isVideo && !t.hasUnsupportedEncoding {
            do {
                pickedVideo = (t, try CodecSetup.videoFormatDescription(for: t))
                break
            } catch {
                videoProblem = error
            }
        }
        guard let (vt, vfmt) = pickedVideo else { throw videoProblem }
        videoTrack = vt
        videoFormat = vfmt

        // Audio is best-effort: prefer the default-flagged track, fall back to
        // the first one we can build a format description for.
        let audioCandidates = demuxer.tracks.filter { $0.isAudio && !$0.hasUnsupportedEncoding }
            .sorted { $0.flagDefault && !$1.flagDefault }
        for t in audioCandidates {
            do {
                audioFormat = try CodecSetup.audioFormatDescription(for: t)
                audioTrack = t
                break
            } catch {
                audioUnavailableReason = "\(error)"
            }
        }
        if audioTrack == nil, let first = audioCandidates.first {
            audioUnavailableReason = audioUnavailableReason ?? "audio codec \(first.codecID) not supported"
        }

        var enabled: Set<UInt64> = [vt.number]
        if let at = audioTrack { enabled.insert(at.number) }
        demuxer.setEnabledTracks(enabled)

        durationNs = demuxer.durationNs ?? 0

        mkvCrumb("tracks picked video=\(vt.codecID) audio=\(audioTrack?.codecID ?? "none"); adding video renderer")
        let sync = synchronizer
        let layer = displayLayer
        if let ex = MKVCatchException({ sync.addRenderer(layer) }) {
            mkvCrumb("video renderer rejected: \(ex)")
            throw MKVError.unsupported("video renderer rejected by sandbox: \(ex)")
        }
        mkvCrumb("video renderer added")
        if let at = audioTrack {
            let forceRelay = ProcessInfo.processInfo.environment["MKVQL_FORCE_RELAY"] == "1"
            var rejection: String?
            if forceRelay {
                rejection = "relay forced by MKVQL_FORCE_RELAY"
            } else if let ar = audioRenderer {
                mkvCrumb("adding audio renderer")
                rejection = MKVCatchException({ sync.addRenderer(ar) })
            } else {
                rejection = "AVSampleBufferAudioRenderer init returned nil"
            }
            if rejection == nil {
                mkvCrumb("audio renderer added (in-process)")
                audioAttached = true
            } else {
                // The QL sandbox blocks CoreAudio in-process. Try relaying the
                // compressed audio to the unsandboxed helper LaunchAgent.
                mkvCrumb("in-process audio unavailable (\(rejection!)); trying helper relay")
                if let r = AudioRelay(track: at) {
                    relay = r
                    audioViaRelay = true
                } else {
                    mkvCrumb("audio unavailable: helper relay not reachable")
                    mkvLogger.error("audio unavailable: no renderer, no relay")
                    audioTrack = nil
                    audioFormat = nil
                    audioUnavailableReason = "Audio is blocked by the Quick Look sandbox"
                    demuxer.setEnabledTracks([vt.number])
                }
            }
        }

        observeRendererFailures()
        startRelayTimerIfNeeded()
        mkvCrumb("engine init complete")
        mkvLogger.log("engine init ok: video=\(vt.codecID, privacy: .public) \(vt.pixelWidth)x\(vt.pixelHeight), audio=\(self.audioTrack?.codecID ?? "none", privacy: .public), duration=\(self.durationSeconds, format: .fixed(precision: 2))s")
    }

    var videoSize: NSSize {
        guard let t = videoTrack else { return NSSize(width: 640, height: 400) }
        var w = t.pixelWidth, h = t.pixelHeight
        if t.displayWidth > 0, t.displayHeight > 0 { w = t.displayWidth; h = t.displayHeight }
        return NSSize(width: max(w, 16), height: max(h, 16))
    }

    var isMuted: Bool {
        get { audioViaRelay ? relayMuted : (audioRenderer?.isMuted ?? true) }
        set {
            relayMuted = newValue
            audioRenderer?.isMuted = newValue
            if audioViaRelay { relay?.setMuted(newValue) }
        }
    }

    /// Single point for rate/time changes: keeps the helper's audio clock
    /// anchored to the same host-clock instant as the video timebase.
    private func setSyncRate(_ rate: Float, timeNs: Int64) {
        synchronizer.setRate(rate, time: cmTimeNs(timeNs))
        if audioViaRelay {
            relay?.anchor(rate: Double(rate), mediaSeconds: Double(timeNs) / 1e9)
        }
    }

    // MARK: Transport

    func start(autoplay: Bool) {
        queue.async { [self] in
            prime()
            let startNs = min(videoQueue.first?.ptsNs ?? 0, audioQueue.first?.ptsNs ?? 0)
            installRequestHandlers()
            setSyncRate(autoplay ? 1 : 0, timeNs: max(startNs, 0))
            mkvLogger.log("playback started (autoplay=\(autoplay)) at \(Double(startNs) / 1e9)s")
            mkvCrumb("playback started (autoplay=\(autoplay)) at \(Double(startNs) / 1e9)s")
        }
    }

    func play() {
        if durationNs > 0, currentSeconds >= durationSeconds - 0.1 {
            seek(to: 0, andPlay: true)
            return
        }
        setSyncRate(1, timeNs: Int64(currentSeconds * 1e9))
    }

    func pause() {
        setSyncRate(0, timeNs: Int64(currentSeconds * 1e9))
    }

    func togglePlayPause() { isPlaying ? pause() : play() }

    func seek(to seconds: Double, andPlay: Bool? = nil) {
        let resume = andPlay ?? isPlaying
        queue.async { [self] in
            seekExactLocked(to: seconds, resume: resume)
        }
    }

    /// Call at the start of a scrubber gesture: remembers play state, pauses.
    func beginScrub() {
        queue.async { [self] in
            guard !tornDown else { return }
            wasPlayingBeforeScrub = synchronizer.rate > 0
            setSyncRate(0, timeNs: Int64(currentSeconds * 1e9))
        }
    }

    /// Instant visual feedback while dragging: decode and show only the
    /// keyframe at/before `seconds` (one frame — a few milliseconds).
    func scrubPreview(to seconds: Double) {
        queue.async { [self] in
            guard !tornDown else { return }
            let targetNs = clampNs(seconds)
            resetPipelineLocked(timebaseNs: targetNs, rate: 0)
            demuxer.seek(toNs: targetNs)
            var scanned = 0
            while scanned < 900 {
                guard let s = (try? demuxer.nextSample()) ?? nil else { break }
                scanned += 1
                guard s.trackNumber == videoTrack?.number, s.isKeyframe else { continue }
                if let sb = try? CodecSetup.makeSampleBuffer(s, format: videoFormat, isVideo: true) {
                    // Clock first, then enqueue: a frame enqueued while the
                    // timebase is ahead of its PTS is dropped as "late" and
                    // the preview never appears.
                    setSyncRate(0, timeNs: s.ptsNs)
                    videoRenderer.enqueue(sb)
                }
                return
            }
        }
    }

    /// Final seek of a scrub gesture: exact position, restore prior rate.
    func endScrub(at seconds: Double) {
        queue.async { [self] in
            seekExactLocked(to: seconds, resume: wasPlayingBeforeScrub)
        }
    }

    private func clampNs(_ seconds: Double) -> Int64 {
        var t = Int64((seconds * 1e9).rounded())
        if durationNs > 0 { t = min(t, durationNs) }
        return max(t, 0)
    }

    /// Engine queue only: flush renderers and drop all buffered samples.
    private func resetPipelineLocked(timebaseNs: Int64, rate: Float) {
        setSyncRate(rate, timeNs: timebaseNs)
        videoRenderer.stopRequestingMediaData()
        audioRenderer?.stopRequestingMediaData()
        videoRenderer.flush()
        audioRenderer?.flush()
        if audioViaRelay {
            relay?.flush()
            lastRelaySentPts = .min
        }
        videoQueue.removeAll()
        audioQueue.removeAll()
        bufferedBytes = 0
        eofReached = false
        maxEnqueuedPtsNs = .min
        disarmEndObserver()
    }

    /// Engine queue only. Exact-position seek that minimizes the decode burn:
    /// starts from the LAST keyframe ≤ target (not the cluster head) and drops
    /// discardable (non-reference) frames that end before the target.
    private func seekExactLocked(to seconds: Double, resume: Bool) {
        guard !tornDown else { return }
        let targetNs = clampNs(seconds)
        mkvLogger.log("seek(exact) to \(seconds, format: .fixed(precision: 2))s resume=\(resume)")
        seekIssuedAt = Date()
        burnTargetNs = targetNs
        resetPipelineLocked(timebaseNs: targetNs, rate: 0)
        audioSkipUntilNs = targetNs - 250_000_000
        demuxer.seek(toNs: targetNs)

        var head: [DemuxedSample] = []
        var scanned = 0
        var haveKeyframe = false
        while scanned < 1200 {
            guard let s = (try? demuxer.nextSample()) ?? nil else {
                eofReached = true
                break
            }
            scanned += 1
            if let at = audioTrack?.number, s.trackNumber == at {
                if s.ptsNs >= audioSkipUntilNs {
                    audioQueue.append(s)
                    bufferedBytes += s.data.count
                }
                continue
            }
            guard s.trackNumber == videoTrack?.number else { continue }
            if s.isKeyframe, s.ptsNs <= targetNs {
                // A newer GOP that still starts before the target: restart there.
                for dropped in head { bufferedBytes -= dropped.data.count }
                head.removeAll()
                haveKeyframe = true
            } else if !haveKeyframe {
                // Nothing decodable until the first keyframe appears.
                if s.isKeyframe { haveKeyframe = true } else { continue }
            }
            if s.isDiscardable, s.ptsNs + (s.durationNs ?? 0) < targetNs { continue }
            head.append(s)
            bufferedBytes += s.data.count
            if s.ptsNs >= targetNs { break }
        }
        videoQueue = head
        prime()
        installRequestHandlers()
        setSyncRate(resume ? 1 : 0, timeNs: targetNs)
    }

    func teardown() {
        queue.sync { [self] in
            guard !tornDown else { return }
            tornDown = true
            relayTimer?.cancel()
            relayTimer = nil
            relay?.stop()
            relay = nil
            audioViaRelay = false
            videoRenderer.stopRequestingMediaData()
            audioRenderer?.stopRequestingMediaData()
            synchronizer.setRate(0, time: .zero)
            videoRenderer.flush()
            audioRenderer?.flush()
            statusObservations.forEach { $0.invalidate() }
            statusObservations.removeAll()
            disarmEndObserver()
            videoQueue.removeAll()
            audioQueue.removeAll()
            mkvLogger.log("engine torn down")
        }
    }

    deinit {
        if !tornDown {
            statusObservations.forEach { $0.invalidate() }
        }
    }

    // MARK: Feeding (engine queue only)

    private enum Lane { case video, audio }

    private func prime() {
        // Buffer a little of each stream so the first frame + audio start clean.
        let wantVideo = 8, wantAudio = 4
        while !eofReached,
              (videoQueue.count < wantVideo || (audioTrack != nil && audioQueue.count < wantAudio)),
              bufferedBytes < maxBufferedBytes {
            if !demuxOne() { break }
        }
    }

    /// Demux one sample into its lane queue. Returns false at EOF/error.
    @discardableResult
    private func demuxOne() -> Bool {
        do {
            guard let s = try demuxer.nextSample() else {
                eofReached = true
                return false
            }
            if s.trackNumber == videoTrack?.number {
                videoQueue.append(s)
                bufferedBytes += s.data.count
            } else if s.trackNumber == audioTrack?.number {
                if s.ptsNs >= audioSkipUntilNs {
                    audioQueue.append(s)
                    bufferedBytes += s.data.count
                }
            }
            return true
        } catch {
            mkvLogger.error("demux error, treating as EOF: \(String(describing: error), privacy: .public)")
            eofReached = true
            return false
        }
    }

    private func popSample(_ lane: Lane) -> DemuxedSample? {
        while true {
            switch lane {
            case .video:
                if !videoQueue.isEmpty {
                    let s = videoQueue.removeFirst()
                    bufferedBytes -= s.data.count
                    return s
                }
            case .audio:
                if !audioQueue.isEmpty {
                    let s = audioQueue.removeFirst()
                    bufferedBytes -= s.data.count
                    return s
                }
            }
            if eofReached { return nil }
            if bufferedBytes >= maxBufferedBytes {
                mkvLogger.error("buffer cap hit while filling \(lane == .video ? "video" : "audio", privacy: .public) lane")
                return nil
            }
            if !demuxOne() { continue }
        }
    }

    private func installRequestHandlers() {
        videoRenderer.requestMediaDataWhenReady(on: queue) { [weak self] in
            self?.pump(.video)
        }
        if audioTrack != nil, !audioViaRelay, let ar = audioRenderer {
            ar.requestMediaDataWhenReady(on: queue) { [weak self] in
                self?.pump(.audio)
            }
        }
    }

    // MARK: Relay feeding (audio via the out-of-sandbox helper)

    private func startRelayTimerIfNeeded() {
        guard audioViaRelay, relayTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.05, repeating: 0.2)
        t.setEventHandler { [weak self] in self?.relayPump() }
        t.resume()
        relayTimer = t
    }

    /// Keep the helper ~1.5 s of audio ahead of the shared clock.
    private func relayPump() {
        guard audioViaRelay, let relay, !tornDown else { return }
        let aheadNs = Int64(currentSeconds * 1e9) + 1_500_000_000
        var batch: [DemuxedSample] = []
        while lastRelaySentPts < aheadNs, batch.count < 192 {
            guard let s = popSample(.audio) else { break }
            lastRelaySentPts = s.ptsNs
            batch.append(s)
        }
        if !batch.isEmpty { relay.enqueue(batch) }
        if eofReached, audioQueue.isEmpty { armEndObserverIfNeeded() }
    }

    private func pump(_ lane: Lane) {
        guard !tornDown else { return }
        guard let renderer: AVQueuedSampleBufferRendering =
            (lane == .video ? videoRenderer : audioRenderer) else { return }
        var enqueued = 0
        while renderer.isReadyForMoreMediaData {
            guard let s = popSample(lane) else {
                if eofReached {
                    renderer.stopRequestingMediaData()
                    armEndObserverIfNeeded()
                }
                break
            }
            do {
                let sb: CMSampleBuffer
                if lane == .video {
                    sb = try CodecSetup.makeSampleBuffer(s, format: videoFormat, isVideo: true)
                } else if let af = audioFormat, let at = audioTrack, CodecSetup.isPCM(at.codecID) {
                    sb = try CodecSetup.makePCMSampleBuffer(s, format: af)
                } else {
                    sb = try CodecSetup.makeSampleBuffer(s, format: audioFormat!, isVideo: false)
                }
                // Seek catch-up frames: decode-only, never scheduled against
                // the clock — the renderer burns through them at decoder
                // speed instead of display cadence.
                if lane == .video, burnTargetNs != .min, s.ptsNs < burnTargetNs,
                   s.ptsNs + (s.durationNs ?? 0) <= burnTargetNs,
                   let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) as? [NSMutableDictionary],
                   let first = atts.first {
                    first[kCMSampleAttachmentKey_DoNotDisplay] = kCFBooleanTrue
                }
                renderer.enqueue(sb)
                enqueued += 1
                if lane == .video { videoEnqueuedCount += 1 } else { audioEnqueuedCount += 1 }
                if lane == .video, burnTargetNs != .min, s.ptsNs >= burnTargetNs {
                    let ms = seekIssuedAt.map { -$0.timeIntervalSinceNow * 1000 } ?? -1
                    lastSeekSettleMs = ms
                    burnTargetNs = .min
                    mkvCrumb(String(format: "seek settled: target frame enqueued after %.0f ms", ms))
                }
                let endNs = s.ptsNs + (s.durationNs ?? 0)
                if endNs > maxEnqueuedPtsNs { maxEnqueuedPtsNs = endNs }
            } catch {
                mkvLogger.error("sample buffer creation failed: \(String(describing: error), privacy: .public)")
            }
        }
        if enqueued > 0, lane == .video, !loggedFirstVideo {
            loggedFirstVideo = true
            mkvLogger.log("first video samples enqueued (\(enqueued))")
            mkvCrumb("first video samples enqueued (\(enqueued)), videoTotal=\(videoEnqueuedCount)")
        }
    }

    private var loggedFirstVideo = false

    // MARK: End-of-stream

    private func armEndObserverIfNeeded() {
        guard !endObserverArmed, eofReached, videoQueue.isEmpty, audioQueue.isEmpty else { return }
        endObserverArmed = true
        var endNs = max(maxEnqueuedPtsNs, durationNs)
        if endNs <= 0 { return }
        if durationNs == 0 { durationNs = endNs }
        endNs = max(endNs - 10_000_000, 0)
        endObserver = synchronizer.addBoundaryTimeObserver(forTimes: [NSValue(time: cmTimeNs(endNs))],
                                                           queue: .main) { [weak self] in
            guard let self, !self.tornDown else { return }
            self.setSyncRate(0, timeNs: max(self.durationNs, endNs))
            mkvLogger.log("playback ended")
            self.onEnded?()
        }
    }

    private func disarmEndObserver() {
        if let o = endObserver { synchronizer.removeTimeObserver(o) }
        endObserver = nil
        endObserverArmed = false
    }

    // MARK: Failure handling

    private func observeRendererFailures() {
        statusObservations.append(displayLayer.observe(\.status, options: [.new]) { [weak self] layer, _ in
            guard let self, layer.status == .failed else { return }
            let msg = layer.error.map { "\($0.localizedDescription)" } ?? "unknown decode failure"
            mkvLogger.error("video renderer failed: \(msg, privacy: .public)")
            DispatchQueue.main.async { self.onVideoError?(msg) }
        })
        if audioAttached, let ar = audioRenderer {
            statusObservations.append(ar.observe(\.status, options: [.new]) { [weak self] renderer, _ in
                guard let self, renderer.status == .failed else { return }
                let msg = renderer.error.map { "\($0.localizedDescription)" } ?? "audio decode failure"
                mkvLogger.error("audio renderer failed, continuing video-only: \(msg, privacy: .public)")
                self.queue.async {
                    guard self.audioAttached, !self.tornDown else { return }
                    self.audioAttached = false
                    renderer.stopRequestingMediaData()
                    self.synchronizer.removeRenderer(renderer, at: .invalid)
                }
            })
        }
    }
}
