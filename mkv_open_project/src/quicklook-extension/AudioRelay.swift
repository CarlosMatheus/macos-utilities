//
//  AudioRelay.swift
//  Client side of the audio helper: ships compressed audio packets and clock
//  anchors from the sandboxed Quick Look extension to the unsandboxed
//  LaunchAgent, which is the only one of the two allowed to make sound.
//

import Foundation
import CoreMedia

final class AudioRelay {
    private let connection: NSXPCConnection
    private let proxy: AudioHelperProtocol

    /// Returns nil when the helper is unreachable (agent not installed, or the
    /// Quick Look sandbox denies the XPC lookup) or rejects the codec.
    init?(track: MKVTrack) {
        connection = NSXPCConnection(machServiceName: kAudioHelperServiceName, options: [])
        connection.remoteObjectInterface = NSXPCInterface(with: AudioHelperProtocol.self)
        connection.resume()

        let sem = DispatchSemaphore(value: 0)
        var ok = false
        guard let p = connection.remoteObjectProxyWithErrorHandler({ err in
            mkvCrumb("audio relay: proxy error \(err.localizedDescription)")
            sem.signal()
        }) as? AudioHelperProtocol else {
            connection.invalidate()
            return nil
        }
        proxy = p
        p.setup(codecID: track.codecID,
                codecPrivate: track.codecPrivate ?? Data(),
                sampleRate: track.samplingFrequency,
                outputRate: track.outputSamplingFrequency ?? 0,
                channels: track.channels,
                bitDepth: track.bitDepth ?? 0) { success in
            ok = success
            sem.signal()
        }
        if sem.wait(timeout: .now() + 1.0) == .timedOut || !ok {
            mkvCrumb("audio relay: setup \(ok ? "timed out" : "failed/denied")")
            connection.invalidate()
            return nil
        }
        mkvCrumb("audio relay: connected (\(track.codecID))")
    }

    func enqueue(_ samples: [DemuxedSample]) {
        guard !samples.isEmpty else { return }
        let packed = AudioPacketCodec.pack(samples.map { ($0.ptsNs, $0.durationNs, $0.data) })
        proxy.enqueuePackets(packed)
    }

    func anchor(rate: Double, mediaSeconds: Double) {
        let host = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        proxy.anchor(rate: rate, mediaSeconds: mediaSeconds, hostSeconds: host)
    }

    func flush() { proxy.flush() }
    func setMuted(_ muted: Bool) { proxy.setMuted(muted) }

    func stop() {
        proxy.stop()
        connection.invalidate()
    }
}
