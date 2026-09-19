//
//  MKVDemuxer.swift
//  Pull-based Matroska/WebM demuxer: parses Tracks/Info/Cues, then streams
//  compressed frames (SimpleBlock / BlockGroup, all three lacing modes)
//  straight out of the file — nothing is written to disk.
//
//  Not thread-safe — confine each instance to one queue.
//

import Foundation

enum MatroskaID {
    static let ebml: UInt32 = 0x1A45DFA3
    static let docType: UInt32 = 0x4282
    static let segment: UInt32 = 0x18538067

    static let seekHead: UInt32 = 0x114D9B74
    static let seek: UInt32 = 0x4DBB
    static let seekID: UInt32 = 0x53AB
    static let seekPosition: UInt32 = 0x53AC

    static let info: UInt32 = 0x1549A966
    static let timestampScale: UInt32 = 0x2AD7B1
    static let duration: UInt32 = 0x4489

    static let tracks: UInt32 = 0x1654AE6B
    static let trackEntry: UInt32 = 0xAE
    static let trackNumber: UInt32 = 0xD7
    static let trackType: UInt32 = 0x83
    static let flagDefault: UInt32 = 0x88
    static let defaultDuration: UInt32 = 0x23E383
    static let codecID: UInt32 = 0x86
    static let codecPrivate: UInt32 = 0x63A2

    static let videoElem: UInt32 = 0xE0
    static let pixelWidth: UInt32 = 0xB0
    static let pixelHeight: UInt32 = 0xBA
    static let displayWidth: UInt32 = 0x54B0
    static let displayHeight: UInt32 = 0x54BA

    static let audioElem: UInt32 = 0xE1
    static let samplingFrequency: UInt32 = 0xB5
    static let outputSamplingFrequency: UInt32 = 0x78B5
    static let channels: UInt32 = 0x9F
    static let bitDepth: UInt32 = 0x6264

    static let contentEncodings: UInt32 = 0x6D80
    static let contentEncoding: UInt32 = 0x6240
    static let contentEncodingScope: UInt32 = 0x5031
    static let contentCompression: UInt32 = 0x5034
    static let contentCompAlgo: UInt32 = 0x4254
    static let contentCompSettings: UInt32 = 0x4255
    static let contentEncryption: UInt32 = 0x5035

    static let cluster: UInt32 = 0x1F43B675
    static let clusterTimestamp: UInt32 = 0xE7
    static let simpleBlock: UInt32 = 0xA3
    static let blockGroup: UInt32 = 0xA0
    static let block: UInt32 = 0xA1
    static let blockDuration: UInt32 = 0x9B
    static let referenceBlock: UInt32 = 0xFB
    static let silentTracks: UInt32 = 0x5854
    static let position: UInt32 = 0xA7
    static let prevSize: UInt32 = 0xAB

    static let cues: UInt32 = 0x1C53BB6B
    static let cuePoint: UInt32 = 0xBB
    static let cueTime: UInt32 = 0xB3
    static let cueTrackPositions: UInt32 = 0xB7
    static let cueTrack: UInt32 = 0xF7
    static let cueClusterPosition: UInt32 = 0xF1

    static let chapters: UInt32 = 0x1043A770
    static let tags: UInt32 = 0x1254C367
    static let attachments: UInt32 = 0x1941A469
    static let void: UInt32 = 0xEC
    static let crc32: UInt32 = 0xBF
}

struct MKVTrack {
    var number: UInt64 = 0
    var type: UInt64 = 0           // 1 = video, 2 = audio, 17 = subtitle
    var codecID: String = ""
    var codecPrivate: Data?
    var defaultDurationNs: UInt64?
    var flagDefault = true

    // video
    var pixelWidth = 0
    var pixelHeight = 0
    var displayWidth = 0
    var displayHeight = 0

    // audio
    var samplingFrequency: Double = 8000
    var outputSamplingFrequency: Double?
    var channels = 1
    var bitDepth: Int?

    // ContentEncoding: algo 3 = "header stripping" (re-prepend prefix); anything
    // else we can't decode, so the track is refused.
    var headerStripPrefix: Data?
    var hasUnsupportedEncoding = false

    var isVideo: Bool { type == 1 }
    var isAudio: Bool { type == 2 }

    /// Per-frame duration guess used for laced frames without DefaultDuration.
    var nominalFrameDurationNs: Int64? {
        if let dd = defaultDurationNs, dd > 0 { return Int64(dd) }
        guard isAudio, samplingFrequency > 0 else { return nil }
        let samplesPerFrame: Double
        if codecID.hasPrefix("A_AAC") { samplesPerFrame = 1024 }
        else if codecID.hasPrefix("A_MPEG/L3") { samplesPerFrame = 1152 }
        else if codecID.hasPrefix("A_AC3") || codecID.hasPrefix("A_EAC3") { samplesPerFrame = 1536 }
        else if codecID == "A_OPUS" { return 20_000_000 }
        else { return nil }
        return Int64(samplesPerFrame / samplingFrequency * 1_000_000_000)
    }
}

struct DemuxedSample {
    let trackNumber: UInt64
    let ptsNs: Int64
    let durationNs: Int64?
    let isKeyframe: Bool
    /// SimpleBlock "discardable" flag: a frame nothing else references
    /// (typically non-reference B-frames) — safe to skip when seeking.
    let isDiscardable: Bool
    let data: Data
}

/// Parses the lace header of a block. Returns individual frame sizes.
/// `payloadRemaining` = bytes left in the block payload after the byte the
/// cursor currently points at (i.e. total payload minus consumed).
func mkvParseLaceSizes(_ cur: inout ByteCursor, laceMode: UInt8, payloadSize: Int) throws -> [Int] {
    switch laceMode {
    case 0x00:
        let rest = payloadSize - cur.consumed
        guard rest >= 0 else { throw MKVError.malformed("negative frame size") }
        return [rest]
    case 0x02: // Xiph
        let count = Int(try cur.byte()) + 1
        var sizes: [Int] = []
        var total = 0
        for _ in 0 ..< count - 1 {
            var s = 0
            while true {
                let b = try cur.byte()
                s += Int(b)
                if b < 255 { break }
            }
            sizes.append(s)
            total += s
        }
        let last = payloadSize - cur.consumed - total
        guard last >= 0 else { throw MKVError.malformed("Xiph lace overflow") }
        sizes.append(last)
        return sizes
    case 0x04: // fixed-size
        let count = Int(try cur.byte()) + 1
        let rest = payloadSize - cur.consumed
        guard count > 0, rest >= 0, rest % count == 0 else {
            throw MKVError.malformed("fixed lace not divisible")
        }
        return [Int](repeating: rest / count, count: count)
    case 0x06: // EBML
        let count = Int(try cur.byte()) + 1
        var sizes: [Int] = []
        var total = 0
        var prev = Int(try cur.vint())
        sizes.append(prev)
        total += prev
        for _ in 1 ..< count - 1 {
            prev += Int(try cur.signedVint())
            guard prev >= 0 else { throw MKVError.malformed("negative EBML lace size") }
            sizes.append(prev)
            total += prev
        }
        let last = payloadSize - cur.consumed - total
        guard last >= 0 else { throw MKVError.malformed("EBML lace overflow") }
        sizes.append(last)
        return sizes
    default:
        throw MKVError.malformed("bad lace mode")
    }
}

final class MKVDemuxer {
    let url: URL
    private let file: RandomAccessFile
    private let ebml: EBMLReader

    private(set) var docType = "?"
    private(set) var tracks: [MKVTrack] = []
    private(set) var timestampScale: UInt64 = 1_000_000  // ns per tick
    private(set) var durationNs: Int64?

    struct IndexEntry {
        let ptsNs: Int64
        let offset: UInt64  // absolute file offset of the Cluster element header
    }
    private(set) var clusterIndex: [IndexEntry] = []
    private(set) var cuesLoaded = false

    private var segmentPayloadStart: UInt64 = 0
    private var segmentEnd: UInt64 = 0
    private var firstClusterOffset: UInt64 = 0
    private var seekHeadCuesOffset: UInt64?
    private var tracksByNumber: [UInt64: MKVTrack] = [:]
    private var enabledTracks: Set<UInt64> = []

    // cluster streaming state
    private var inCluster = false
    private var clusterEnd: UInt64?  // nil = unknown-size cluster
    private var clusterTicks: Int64 = 0
    private var pending: [DemuxedSample] = []

    init(url: URL) throws {
        self.url = url
        file = try RandomAccessFile(url: url)
        ebml = EBMLReader(file: file)
        try parseHeaders()
    }

    /// Restrict which tracks produce samples (empty = all). Frames of other
    /// tracks are skipped without copying their payload.
    func setEnabledTracks(_ set: Set<UInt64>) { enabledTracks = set }

    func track(number: UInt64) -> MKVTrack? { tracksByNumber[number] }

    // MARK: - Header parsing

    private func parseHeaders() throws {
        let head = try ebml.readElementHeader()
        guard head.id == MatroskaID.ebml else {
            throw MKVError.malformed("not an EBML/Matroska file")
        }
        guard let headEnd = head.payloadEnd else {
            throw MKVError.malformed("EBML header with unknown size")
        }
        while file.offset < headEnd {
            let e = try ebml.readElementHeader()
            if e.id == MatroskaID.docType {
                docType = try ebml.readString(e)
            }
            guard let end = e.payloadEnd else { throw MKVError.malformed("bad EBML header") }
            file.seek(to: end)
        }
        guard docType == "matroska" || docType == "webm" else {
            throw MKVError.unsupported("DocType \"\(docType)\"")
        }

        let seg = try ebml.readElementHeader()
        guard seg.id == MatroskaID.segment else { throw MKVError.malformed("no Segment element") }
        segmentPayloadStart = seg.payloadStart
        segmentEnd = seg.payloadEnd ?? file.length

        scan: while file.offset < segmentEnd {
            let e: EBMLElement
            do { e = try ebml.readElementHeader() } catch MKVError.eof { break }
            switch e.id {
            case MatroskaID.seekHead: try parseSeekHead(e)
            case MatroskaID.info:     try parseInfo(e)
            case MatroskaID.tracks:   try parseTracks(e)
            case MatroskaID.cues:     try parseCues(e)
            case MatroskaID.cluster:
                firstClusterOffset = e.headerStart
                break scan
            default:
                try ebml.skip(e)
            }
        }
        guard !tracks.isEmpty else { throw MKVError.malformed("no Tracks element found") }
        guard firstClusterOffset > 0 else { throw MKVError.malformed("no Cluster element found") }
        tracksByNumber = Dictionary(tracks.map { ($0.number, $0) },
                                    uniquingKeysWith: { a, _ in a })

        // Cues are usually at the end of the file; SeekHead tells us where.
        if !cuesLoaded, let off = seekHeadCuesOffset, off < file.length {
            let saved = file.offset
            file.seek(to: off)
            if let e = try? ebml.readElementHeader(), e.id == MatroskaID.cues {
                try? parseCues(e)
            }
            file.seek(to: saved)
        }
        if durationNs == nil, let last = clusterIndex.last {
            durationNs = last.ptsNs
        }
        reset()
    }

    /// Iterate the children of a sized master element. The child's payload is
    /// positioned for reading when `body` runs; afterwards we seek past it.
    private func forEachChild(of e: EBMLElement, _ body: (EBMLElement) throws -> Void) throws {
        guard let end = e.payloadEnd else { throw MKVError.malformed("unknown-size master element") }
        while file.offset < end {
            let c = try ebml.readElementHeader()
            guard let cEnd = c.payloadEnd, cEnd <= end else {
                throw MKVError.malformed("child overruns parent")
            }
            try body(c)
            file.seek(to: cEnd)
        }
        file.seek(to: end)
    }

    private func parseSeekHead(_ e: EBMLElement) throws {
        try forEachChild(of: e) { c in
            guard c.id == MatroskaID.seek else { return }
            var targetID: UInt64 = 0
            var position: UInt64?
            try self.forEachChild(of: c) { s in
                switch s.id {
                case MatroskaID.seekID:
                    let d = try self.ebml.readData(s)
                    targetID = d.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                case MatroskaID.seekPosition:
                    position = try self.ebml.readUInt(s)
                default: break
                }
            }
            if targetID == UInt64(MatroskaID.cues), let p = position {
                self.seekHeadCuesOffset = self.segmentPayloadStart + p
            }
        }
    }

    private func parseInfo(_ e: EBMLElement) throws {
        var durationTicks: Double?
        try forEachChild(of: e) { c in
            switch c.id {
            case MatroskaID.timestampScale:
                let v = try self.ebml.readUInt(c)
                if v > 0 { self.timestampScale = v }
            case MatroskaID.duration:
                durationTicks = try self.ebml.readFloat(c)
            default: break
            }
        }
        if let d = durationTicks, d > 0 {
            durationNs = Int64(d * Double(timestampScale))
        }
    }

    private func parseTracks(_ e: EBMLElement) throws {
        try forEachChild(of: e) { entry in
            guard entry.id == MatroskaID.trackEntry else { return }
            var t = MKVTrack()
            try self.forEachChild(of: entry) { c in
                switch c.id {
                case MatroskaID.trackNumber:     t.number = try self.ebml.readUInt(c)
                case MatroskaID.trackType:       t.type = try self.ebml.readUInt(c)
                case MatroskaID.codecID:         t.codecID = try self.ebml.readString(c)
                case MatroskaID.codecPrivate:    t.codecPrivate = try self.ebml.readData(c)
                case MatroskaID.defaultDuration: t.defaultDurationNs = try self.ebml.readUInt(c)
                case MatroskaID.flagDefault:     t.flagDefault = (try self.ebml.readUInt(c)) != 0
                case MatroskaID.videoElem:
                    try self.forEachChild(of: c) { v in
                        switch v.id {
                        case MatroskaID.pixelWidth:    t.pixelWidth = Int(try self.ebml.readUInt(v))
                        case MatroskaID.pixelHeight:   t.pixelHeight = Int(try self.ebml.readUInt(v))
                        case MatroskaID.displayWidth:  t.displayWidth = Int(try self.ebml.readUInt(v))
                        case MatroskaID.displayHeight: t.displayHeight = Int(try self.ebml.readUInt(v))
                        default: break
                        }
                    }
                case MatroskaID.audioElem:
                    try self.forEachChild(of: c) { a in
                        switch a.id {
                        case MatroskaID.samplingFrequency:
                            t.samplingFrequency = try self.ebml.readFloat(a)
                        case MatroskaID.outputSamplingFrequency:
                            t.outputSamplingFrequency = try self.ebml.readFloat(a)
                        case MatroskaID.channels:
                            t.channels = Int(try self.ebml.readUInt(a))
                        case MatroskaID.bitDepth:
                            t.bitDepth = Int(try self.ebml.readUInt(a))
                        default: break
                        }
                    }
                case MatroskaID.contentEncodings:
                    try self.parseContentEncodings(c, into: &t)
                default: break
                }
            }
            self.tracks.append(t)
        }
    }

    private func parseContentEncodings(_ e: EBMLElement, into t: inout MKVTrack) throws {
        var strip: Data?
        var unsupported = false
        try forEachChild(of: e) { enc in
            guard enc.id == MatroskaID.contentEncoding else { return }
            var scope: UInt64 = 1
            var algo: UInt64?
            var settings: Data?
            var encrypted = false
            try self.forEachChild(of: enc) { c in
                switch c.id {
                case MatroskaID.contentEncodingScope: scope = try self.ebml.readUInt(c)
                case MatroskaID.contentEncryption:    encrypted = true
                case MatroskaID.contentCompression:
                    try self.forEachChild(of: c) { comp in
                        switch comp.id {
                        case MatroskaID.contentCompAlgo:     algo = try self.ebml.readUInt(comp)
                        case MatroskaID.contentCompSettings: settings = try self.ebml.readData(comp)
                        default: break
                        }
                    }
                default: break
                }
            }
            guard scope & 1 != 0 else { return }  // only block-scope encodings matter here
            if encrypted { unsupported = true }
            switch algo {
            case nil: break
            case 3:   strip = settings ?? Data()  // header stripping
            case 0:   unsupported = true          // zlib — not worth it for A/V tracks
            default:  unsupported = true          // bzlib/lzo
            }
        }
        t.headerStripPrefix = strip
        t.hasUnsupportedEncoding = unsupported
    }

    private func parseCues(_ e: EBMLElement) throws {
        var entries: [IndexEntry] = []
        try forEachChild(of: e) { point in
            guard point.id == MatroskaID.cuePoint else { return }
            var timeTicks: UInt64 = 0
            var clusterPositions: [UInt64] = []
            try self.forEachChild(of: point) { c in
                switch c.id {
                case MatroskaID.cueTime:
                    timeTicks = try self.ebml.readUInt(c)
                case MatroskaID.cueTrackPositions:
                    try self.forEachChild(of: c) { p in
                        if p.id == MatroskaID.cueClusterPosition {
                            clusterPositions.append(try self.ebml.readUInt(p))
                        }
                    }
                default: break
                }
            }
            let pts = Int64(timeTicks) * Int64(self.timestampScale)
            for p in clusterPositions {
                entries.append(IndexEntry(ptsNs: pts, offset: self.segmentPayloadStart + p))
            }
        }
        guard !entries.isEmpty else { return }
        var seen = Set<UInt64>()
        var unique: [IndexEntry] = []
        for entry in entries.sorted(by: { $0.ptsNs < $1.ptsNs }) where !seen.contains(entry.offset) {
            seen.insert(entry.offset)
            unique.append(entry)
        }
        clusterIndex = unique
        cuesLoaded = true
    }

    // MARK: - Cluster index fallback (files without Cues)

    /// Build a seek index by hopping cluster headers (reads a few dozen bytes
    /// per cluster; payloads are skipped via their declared size).
    func ensureClusterIndex() {
        guard clusterIndex.isEmpty else { return }
        let savedOffset = file.offset
        let savedState = (inCluster, clusterEnd, clusterTicks)
        defer {
            file.seek(to: savedOffset)
            (inCluster, clusterEnd, clusterTicks) = savedState
        }

        var entries: [IndexEntry] = []
        file.seek(to: firstClusterOffset)
        while file.offset < segmentEnd {
            guard let e = try? ebml.readElementHeader() else { break }
            if e.id == MatroskaID.cluster {
                var ticks: Int64?
                if e.size != nil {
                    // Timestamp is normally the first child.
                    while file.offset < e.payloadEnd!, ticks == nil {
                        guard let c = try? ebml.readElementHeader(), let cEnd = c.payloadEnd else { break }
                        if c.id == MatroskaID.clusterTimestamp {
                            ticks = Int64(bitPattern: (try? ebml.readUInt(c)) ?? 0)
                        } else if c.id == MatroskaID.simpleBlock || c.id == MatroskaID.blockGroup {
                            break  // no leading timestamp; give up on this cluster
                        }
                        file.seek(to: cEnd)
                    }
                    if let t = ticks {
                        entries.append(IndexEntry(ptsNs: t * Int64(timestampScale), offset: e.headerStart))
                    }
                    file.seek(to: e.payloadEnd!)
                } else {
                    break  // unknown-size cluster: stop indexing (partial index is fine)
                }
            } else if e.size != nil {
                if (try? ebml.skip(e)) == nil { break }
            } else {
                break
            }
        }
        clusterIndex = entries
        if durationNs == nil, let last = entries.last { durationNs = last.ptsNs }
    }

    // MARK: - Streaming

    func reset() {
        file.seek(to: firstClusterOffset)
        inCluster = false
        clusterEnd = nil
        clusterTicks = 0
        pending.removeAll()
    }

    /// Reposition so demuxing resumes at the indexed cluster at or before
    /// `targetNs`. Returns that cluster's timestamp.
    @discardableResult
    func seek(toNs targetNs: Int64) -> Int64 {
        ensureClusterIndex()
        guard let first = clusterIndex.first else {
            reset()
            return 0
        }
        var lo = 0, hi = clusterIndex.count - 1, best = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if clusterIndex[mid].ptsNs <= targetNs { best = mid; lo = mid + 1 }
            else { hi = mid - 1 }
        }
        let entry = clusterIndex[best].ptsNs <= targetNs ? clusterIndex[best] : first
        pending.removeAll()
        inCluster = false
        clusterEnd = nil
        clusterTicks = 0
        file.seek(to: entry.offset)
        return entry.ptsNs
    }

    /// Next demuxed frame in storage (decode) order, or nil at end of file.
    func nextSample() throws -> DemuxedSample? {
        while true {
            if !pending.isEmpty { return pending.removeFirst() }

            if inCluster {
                if let end = clusterEnd, file.offset >= end { inCluster = false; continue }
                if file.offset >= segmentEnd { return nil }
                let e: EBMLElement
                do { e = try ebml.readElementHeader() } catch MKVError.eof { return nil }
                switch e.id {
                case MatroskaID.clusterTimestamp:
                    clusterTicks = Int64(bitPattern: try ebml.readUInt(e))
                    file.seek(to: e.payloadEnd!)
                case MatroskaID.simpleBlock:
                    try parseBlock(e, isKeyframeKnown: nil, blockDurationTicks: nil)
                case MatroskaID.blockGroup:
                    try parseBlockGroup(e)
                case MatroskaID.void, MatroskaID.crc32, MatroskaID.silentTracks,
                     MatroskaID.position, MatroskaID.prevSize:
                    try ebml.skip(e)
                default:
                    if clusterEnd == nil {
                        // Unknown-size cluster ends at the first non-child element.
                        file.seek(to: e.headerStart)
                        inCluster = false
                    } else {
                        try ebml.skip(e)
                    }
                }
            } else {
                if file.offset >= segmentEnd { return nil }
                let e: EBMLElement
                do { e = try ebml.readElementHeader() } catch MKVError.eof { return nil }
                switch e.id {
                case MatroskaID.cluster:
                    inCluster = true
                    clusterEnd = e.payloadEnd
                    clusterTicks = 0
                case MatroskaID.cues:
                    if !cuesLoaded { try? parseCues(e) }
                    if let end = e.payloadEnd { file.seek(to: end) } else { return nil }
                default:
                    guard e.size != nil else { return nil }
                    try ebml.skip(e)
                }
            }
        }
    }

    // MARK: - Blocks

    /// Parse a (Simple)Block element and append its frames to `pending`.
    /// `isKeyframeKnown`: nil for SimpleBlock (read from flags); for Block in a
    /// BlockGroup the caller passes the ReferenceBlock-derived value.
    private func parseBlock(_ e: EBMLElement, isKeyframeKnown: Bool?, blockDurationTicks: UInt64?) throws {
        guard let payloadSize64 = e.size, let payloadEnd = e.payloadEnd else {
            throw MKVError.malformed("unknown-size block")
        }
        let payloadSize = Int(payloadSize64)
        defer { file.seek(to: payloadEnd) }

        // The lace header is tiny; 4 KiB covers even pathological Xiph headers.
        let headData = try file.read(min(payloadSize, 4096))
        var cur = ByteCursor(headData)

        let trackNum = try cur.vint()
        let relTicks = try cur.int16BE()
        let flags = try cur.byte()
        let laceMode = flags & 0x06

        guard let track = tracksByNumber[trackNum] else { return }
        if !enabledTracks.isEmpty && !enabledTracks.contains(trackNum) { return }
        if track.hasUnsupportedEncoding { return }

        let sizes = try mkvParseLaceSizes(&cur, laceMode: laceMode, payloadSize: payloadSize)
        var frameOffset = e.payloadStart + UInt64(cur.consumed)

        let baseTicks = clusterTicks + Int64(relTicks)
        let basePtsNs = baseTicks * Int64(timestampScale)
        let keyframe = isKeyframeKnown ?? (flags & 0x80 != 0)
        // Discardable is a SimpleBlock-only flag (Block-in-group has none).
        let discardable = isKeyframeKnown == nil && (flags & 0x01 != 0)

        var frameDurationNs = track.nominalFrameDurationNs
        if frameDurationNs == nil, let bd = blockDurationTicks, sizes.count > 0 {
            frameDurationNs = Int64(bd) * Int64(timestampScale) / Int64(sizes.count)
        }

        for (i, size) in sizes.enumerated() {
            guard frameOffset + UInt64(size) <= payloadEnd else {
                throw MKVError.malformed("lace frame overruns block")
            }
            file.seek(to: frameOffset)
            var data = try file.read(size)
            if let prefix = track.headerStripPrefix, !prefix.isEmpty {
                data = prefix + data
            }
            let pts = basePtsNs + (frameDurationNs ?? 0) * Int64(i)
            pending.append(DemuxedSample(trackNumber: trackNum,
                                         ptsNs: pts,
                                         durationNs: frameDurationNs,
                                         isKeyframe: keyframe,
                                         isDiscardable: discardable,
                                         data: data))
            frameOffset += UInt64(size)
        }
    }

    private func parseBlockGroup(_ g: EBMLElement) throws {
        guard let groupEnd = g.payloadEnd else { throw MKVError.malformed("unknown-size BlockGroup") }
        var blockElement: EBMLElement?
        var hasReference = false
        var durationTicks: UInt64?

        while file.offset < groupEnd {
            let c = try ebml.readElementHeader()
            guard let cEnd = c.payloadEnd, cEnd <= groupEnd else {
                throw MKVError.malformed("BlockGroup child overrun")
            }
            switch c.id {
            case MatroskaID.block:          blockElement = c
            case MatroskaID.referenceBlock: hasReference = true
            case MatroskaID.blockDuration:  durationTicks = try ebml.readUInt(c)
            default: break
            }
            file.seek(to: cEnd)
        }

        if let b = blockElement {
            file.seek(to: b.payloadStart)
            try parseBlock(b, isKeyframeKnown: !hasReference, blockDurationTicks: durationTicks)
        }
        file.seek(to: groupEnd)
    }
}
