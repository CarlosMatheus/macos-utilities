//
//  AudioHelperProtocol.swift
//  XPC contract between the sandboxed Quick Look extension (which cannot
//  reach CoreAudio) and the unsandboxed audio helper LaunchAgent (which can).
//  Compiled into both targets.
//

import Foundation

let kAudioHelperServiceName = "local.mkvql.audiohelper"

@objc(MKVAudioHelperProtocol)
protocol AudioHelperProtocol {
    /// Configure the decoder for the upcoming stream. Must be first.
    func setup(codecID: String,
               codecPrivate: Data,
               sampleRate: Double,
               outputRate: Double,
               channels: Int,
               bitDepth: Int,
               reply: @escaping (Bool) -> Void)

    /// Batch of compressed packets, packed by `AudioPacketCodec`.
    func enqueuePackets(_ packed: Data)

    /// Align the helper's audio clock: at host-clock time `hostSeconds` the
    /// media position was `mediaSeconds`, advancing at `rate`. Both processes
    /// read the same hardware host clock, so this is drift-free.
    func anchor(rate: Double, mediaSeconds: Double, hostSeconds: Double)

    /// Drop all buffered/queued audio (seek).
    func flush()

    func setMuted(_ muted: Bool)

    /// End of session; helper goes silent and may idle-exit later.
    func stop()

    /// Diagnostics: packetsReceived, timebaseSeconds, rate, rendererFailed.
    func stats(reply: @escaping (Int64, Double, Double, Bool) -> Void)
}

/// Wire format: [UInt32 count] then per packet
/// [Int64 ptsNs][Int64 durationNs (-1 = unknown)][UInt32 size][bytes...]
/// All little-endian.
enum AudioPacketCodec {
    struct Packet {
        let ptsNs: Int64
        let durationNs: Int64?
        let data: Data
    }

    static func pack(_ packets: [(ptsNs: Int64, durationNs: Int64?, data: Data)]) -> Data {
        var out = Data(capacity: packets.reduce(4) { $0 + 20 + $1.data.count })
        var count = UInt32(packets.count).littleEndian
        withUnsafeBytes(of: &count) { out.append(contentsOf: $0) }
        for p in packets {
            var pts = p.ptsNs.littleEndian
            var dur = (p.durationNs ?? -1).littleEndian
            var size = UInt32(p.data.count).littleEndian
            withUnsafeBytes(of: &pts) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &dur) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &size) { out.append(contentsOf: $0) }
            out.append(p.data)
        }
        return out
    }

    static func unpack(_ data: Data) -> [Packet] {
        var packets: [Packet] = []
        var idx = data.startIndex
        func read<T: FixedWidthInteger>(_ type: T.Type) -> T? {
            let n = MemoryLayout<T>.size
            guard data.distance(from: idx, to: data.endIndex) >= n else { return nil }
            var v: T = 0
            withUnsafeMutableBytes(of: &v) { dst in
                data.copyBytes(to: dst, from: idx ..< data.index(idx, offsetBy: n))
            }
            idx = data.index(idx, offsetBy: n)
            return T(littleEndian: v)
        }
        guard let count = read(UInt32.self) else { return [] }
        for _ in 0 ..< count {
            guard let pts = read(Int64.self),
                  let dur = read(Int64.self),
                  let size = read(UInt32.self),
                  data.distance(from: idx, to: data.endIndex) >= Int(size) else { break }
            let end = data.index(idx, offsetBy: Int(size))
            packets.append(Packet(ptsNs: pts,
                                  durationNs: dur < 0 ? nil : dur,
                                  data: data.subdata(in: idx ..< end)))
            idx = end
        }
        return packets
    }
}
