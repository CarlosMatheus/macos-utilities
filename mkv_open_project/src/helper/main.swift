//
//  main.swift — mkvql-audio-helper
//  User LaunchAgent (spawned on demand by launchd via its mach service) that
//  plays audio on behalf of the sandboxed Quick Look extension, which cannot
//  reach CoreAudio. Idle-exits when unused; launchd restarts it on next use.
//

import Foundation
import AVFoundation
import CoreMedia

final class HelperAudioSession {
    private let queue = DispatchQueue(label: "local.mkvql.helper.audio")
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let renderer = AVSampleBufferAudioRenderer()
    private var format: CMAudioFormatDescription?
    private var isPCM = false
    private var fifo: [AudioPacketCodec.Packet] = []
    private var packetsReceived: Int64 = 0
    private var attached = false

    func setup(codecID: String, codecPrivate: Data, sampleRate: Double,
               outputRate: Double, channels: Int, bitDepth: Int) -> Bool {
        queue.sync {
            var track = MKVTrack()
            track.type = 2
            track.codecID = codecID
            track.codecPrivate = codecPrivate.isEmpty ? nil : codecPrivate
            track.samplingFrequency = sampleRate
            track.outputSamplingFrequency = outputRate > 0 ? outputRate : nil
            track.channels = channels
            track.bitDepth = bitDepth > 0 ? bitDepth : nil

            guard let fmt = try? CodecSetup.audioFormatDescription(for: track) else { return false }
            format = fmt
            isPCM = CodecSetup.isPCM(codecID)
            fifo.removeAll()
            packetsReceived = 0
            if !attached {
                synchronizer.addRenderer(renderer)
                attached = true
            } else {
                renderer.flush()
            }
            renderer.stopRequestingMediaData()
            renderer.requestMediaDataWhenReady(on: queue) { [weak self] in
                self?.drain()
            }
            return true
        }
    }

    func enqueue(_ packed: Data) {
        queue.async { [self] in
            let packets = AudioPacketCodec.unpack(packed)
            packetsReceived += Int64(packets.count)
            fifo.append(contentsOf: packets)
            drain()
        }
    }

    private func drain() {
        guard let fmt = format else { return }
        while renderer.isReadyForMoreMediaData, !fifo.isEmpty {
            let p = fifo.removeFirst()
            let sample = DemuxedSample(trackNumber: 0,
                                       ptsNs: p.ptsNs,
                                       durationNs: p.durationNs,
                                       isKeyframe: true,
                                       isDiscardable: false,
                                       data: p.data)
            let sb: CMSampleBuffer?
            if isPCM {
                sb = try? CodecSetup.makePCMSampleBuffer(sample, format: fmt)
            } else {
                sb = try? CodecSetup.makeSampleBuffer(sample, format: fmt, isVideo: false)
            }
            if let sb { renderer.enqueue(sb) }
        }
    }

    func anchor(rate: Double, mediaSeconds: Double, hostSeconds: Double) {
        queue.async { [self] in
            let hostNow = CMClockGetTime(CMClockGetHostTimeClock()).seconds
            let media = mediaSeconds + (hostNow - hostSeconds) * rate
            synchronizer.setRate(Float(rate), time: CMTime(seconds: media, preferredTimescale: 1_000_000_000))
        }
    }

    func flush() {
        queue.async { [self] in
            fifo.removeAll()
            renderer.flush()
        }
    }

    func setMuted(_ muted: Bool) {
        queue.async { [self] in renderer.isMuted = muted }
    }

    func stop() {
        queue.async { [self] in
            fifo.removeAll()
            renderer.flush()
            synchronizer.setRate(0, time: .zero)
        }
    }

    func stats() -> (Int64, Double, Double, Bool) {
        queue.sync {
            (packetsReceived,
             synchronizer.currentTime().seconds.isFinite ? synchronizer.currentTime().seconds : 0,
             Double(synchronizer.rate),
             renderer.status == .failed)
        }
    }
}

/// One audio session shared by whichever preview is most recent — Quick Look
/// previews one video at a time.
let sharedSession = HelperAudioSession()

final class HelperListener: NSObject, NSXPCListenerDelegate, AudioHelperProtocol {
    static var liveConnections = 0

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection conn: NSXPCConnection) -> Bool {
        conn.exportedInterface = NSXPCInterface(with: AudioHelperProtocol.self)
        conn.exportedObject = self
        conn.invalidationHandler = {
            DispatchQueue.main.async {
                HelperListener.liveConnections -= 1
                if HelperListener.liveConnections <= 0 {
                    sharedSession.stop()
                    scheduleIdleExit()
                }
            }
        }
        DispatchQueue.main.async {
            HelperListener.liveConnections += 1
            cancelIdleExit()
        }
        conn.resume()
        return true
    }

    // MARK: AudioHelperProtocol

    func setup(codecID: String, codecPrivate: Data, sampleRate: Double,
               outputRate: Double, channels: Int, bitDepth: Int,
               reply: @escaping (Bool) -> Void) {
        reply(sharedSession.setup(codecID: codecID, codecPrivate: codecPrivate,
                                  sampleRate: sampleRate, outputRate: outputRate,
                                  channels: channels, bitDepth: bitDepth))
    }

    func enqueuePackets(_ packed: Data) { sharedSession.enqueue(packed) }

    func anchor(rate: Double, mediaSeconds: Double, hostSeconds: Double) {
        sharedSession.anchor(rate: rate, mediaSeconds: mediaSeconds, hostSeconds: hostSeconds)
    }

    func flush() { sharedSession.flush() }
    func setMuted(_ muted: Bool) { sharedSession.setMuted(muted) }
    func stop() { sharedSession.stop() }

    func stats(reply: @escaping (Int64, Double, Double, Bool) -> Void) {
        let s = sharedSession.stats()
        reply(s.0, s.1, s.2, s.3)
    }
}

// MARK: - Idle exit (launchd relaunches us on demand)

var idleExitWork: DispatchWorkItem?

func scheduleIdleExit() {
    idleExitWork?.cancel()
    let work = DispatchWorkItem {
        if HelperListener.liveConnections <= 0 { exit(0) }
    }
    idleExitWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 45, execute: work)
}

func cancelIdleExit() {
    idleExitWork?.cancel()
    idleExitWork = nil
}

let delegate = HelperListener()
let listener = NSXPCListener(machServiceName: kAudioHelperServiceName)
listener.delegate = delegate
listener.resume()
scheduleIdleExit()
RunLoop.main.run()
