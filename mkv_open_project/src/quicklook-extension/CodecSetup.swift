//
//  CodecSetup.swift
//  Maps Matroska CodecIDs + CodecPrivate onto CoreMedia format descriptions
//  and wraps demuxed frames into CMSampleBuffers.
//

import Foundation
import CoreMedia
import AudioToolbox

enum CodecSetup {

    // MARK: - Video

    /// True if the codec is one VideoToolbox can plausibly decode.
    static func isSupportedVideoCodec(_ codecID: String) -> Bool {
        codecID.hasPrefix("V_MPEG4/ISO/AVC") || codecID.hasPrefix("V_MPEGH/ISO/HEVC")
            || codecID == "V_AV1"
    }

    static func videoFormatDescription(for track: MKVTrack) throws -> CMVideoFormatDescription {
        let codecType: CMVideoCodecType
        let atomKey: String
        if track.codecID.hasPrefix("V_MPEG4/ISO/AVC") {
            codecType = kCMVideoCodecType_H264
            atomKey = "avcC"
        } else if track.codecID.hasPrefix("V_MPEGH/ISO/HEVC") {
            codecType = kCMVideoCodecType_HEVC
            atomKey = "hvcC"
        } else if track.codecID == "V_AV1" {
            codecType = CMVideoCodecType(fourCC("av01"))
            atomKey = "av1C"
        } else {
            throw MKVError.unsupported("video codec \(track.codecID)")
        }
        guard let priv = track.codecPrivate, !priv.isEmpty else {
            throw MKVError.unsupported("\(track.codecID) without CodecPrivate")
        }
        guard track.pixelWidth > 0, track.pixelHeight > 0 else {
            throw MKVError.malformed("video track without dimensions")
        }

        let atoms: [String: Any] = [atomKey: priv as NSData]
        var ext: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: atoms as CFDictionary,
        ]
        // Non-square pixels: publish the display aspect via pixel-aspect-ratio.
        if track.displayWidth > 0, track.displayHeight > 0,
           track.displayWidth != track.pixelWidth || track.displayHeight != track.pixelHeight {
            let num = track.displayWidth * track.pixelHeight
            let den = track.displayHeight * track.pixelWidth
            if num > 0, den > 0, num != den {
                ext[kCMFormatDescriptionExtension_PixelAspectRatio] = [
                    kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: num,
                    kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: den,
                ] as CFDictionary
            }
        }

        var fd: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                                    codecType: codecType,
                                                    width: Int32(track.pixelWidth),
                                                    height: Int32(track.pixelHeight),
                                                    extensions: ext as CFDictionary,
                                                    formatDescriptionOut: &fd)
        guard status == noErr, let out = fd else {
            throw MKVError.unsupported("CMVideoFormatDescriptionCreate failed (\(status)) for \(track.codecID)")
        }
        return out
    }

    // MARK: - Audio

    struct AudioSpecificConfig {
        var objectType: Int
        var sampleRate: Double
        var channels: Int
    }

    static let ascSampleRates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000,
                                           24000, 22050, 16000, 12000, 11025, 8000, 7350]

    /// Parse the leading fields of an MPEG-4 AudioSpecificConfig.
    static func parseASC(_ asc: Data) -> AudioSpecificConfig? {
        guard asc.count >= 2 else { return nil }
        let bytes = [UInt8](asc)
        var bitPos = 0
        func bits(_ n: Int) -> Int? {
            var v = 0
            for _ in 0..<n {
                let byteIndex = bitPos >> 3
                guard byteIndex < bytes.count else { return nil }
                let bit = (bytes[byteIndex] >> (7 - (bitPos & 7))) & 1
                v = (v << 1) | Int(bit)
                bitPos += 1
            }
            return v
        }
        guard var objectType = bits(5) else { return nil }
        if objectType == 31 {
            guard let ext = bits(6) else { return nil }
            objectType = 32 + ext
        }
        guard let freqIndex = bits(4) else { return nil }
        var rate: Double
        if freqIndex == 15 {
            guard let r = bits(24) else { return nil }
            rate = Double(r)
        } else if freqIndex < ascSampleRates.count {
            rate = ascSampleRates[freqIndex]
        } else {
            return nil
        }
        guard let chanCfg = bits(4) else { return nil }
        let channels = chanCfg == 7 ? 8 : chanCfg
        return AudioSpecificConfig(objectType: objectType, sampleRate: rate, channels: channels)
    }

    /// Synthesize a 2-byte AAC-LC AudioSpecificConfig (for legacy A_AAC/… tracks
    /// that carry no CodecPrivate).
    static func synthesizeASC(sampleRate: Double, channels: Int) -> Data {
        let objectType = 2  // AAC-LC
        var freqIndex = ascSampleRates.firstIndex(where: { abs($0 - sampleRate) < 1 }) ?? 3
        if freqIndex > 14 { freqIndex = 3 }
        let chanCfg = min(max(channels, 1), 7)
        let b0 = UInt8((objectType << 3) | (freqIndex >> 1))
        let b1 = UInt8(((freqIndex & 1) << 7) | (chanCfg << 3))
        return Data([b0, b1])
    }

    /// Wrap an AudioSpecificConfig in an MPEG-4 ES descriptor — the magic-cookie
    /// framing CoreAudio's AAC decoder expects.
    static func makeESDS(from asc: Data) -> Data {
        let dsi: [UInt8] = [0x05, UInt8(asc.count)] + [UInt8](asc)
        let dcdPayload: [UInt8] = [0x40,        // objectTypeIndication: MPEG-4 audio
                                   0x15,        // streamType audio (0x05 << 2 | 0x01)
                                   0, 0, 0,     // bufferSizeDB
                                   0, 0, 0, 0,  // maxBitrate
                                   0, 0, 0, 0]  // avgBitrate
            + dsi
        let dcd: [UInt8] = [0x04, UInt8(dcdPayload.count)] + dcdPayload
        let slc: [UInt8] = [0x06, 0x01, 0x02]
        let esPayload: [UInt8] = [0, 0,          // ES_ID
                                  0]             // flags
            + dcd + slc
        let es: [UInt8] = [0x03, UInt8(esPayload.count)] + esPayload
        return Data(es)
    }

    /// Set at runtime by tooling to compare cookie framings (esds vs raw ASC).
    static var aacCookieUseRawASC = false

    static func isSupportedAudioCodec(_ codecID: String) -> Bool {
        codecID.hasPrefix("A_AAC") || codecID.hasPrefix("A_MPEG/L3")
            || codecID.hasPrefix("A_AC3") || codecID.hasPrefix("A_EAC3")
            || codecID == "A_OPUS"
            || codecID == "A_PCM/INT/LIT" || codecID == "A_PCM/FLOAT/IEEE"
    }

    static func audioFormatDescription(for track: MKVTrack) throws -> CMAudioFormatDescription {
        var asbd = AudioStreamBasicDescription()
        asbd.mChannelsPerFrame = UInt32(max(track.channels, 1))
        var cookie: Data?

        let codecID = track.codecID
        if codecID.hasPrefix("A_AAC") {
            let asc = (track.codecPrivate?.isEmpty == false)
                ? track.codecPrivate!
                : synthesizeASC(sampleRate: track.samplingFrequency, channels: track.channels)
            let parsed = parseASC(asc)
            asbd.mFormatID = kAudioFormatMPEG4AAC
            asbd.mSampleRate = parsed?.sampleRate ?? track.samplingFrequency
            if let ch = parsed?.channels, ch > 0 { asbd.mChannelsPerFrame = UInt32(ch) }
            asbd.mFramesPerPacket = 1024
            cookie = aacCookieUseRawASC ? asc : makeESDS(from: asc)
        } else if codecID.hasPrefix("A_MPEG/L3") {
            asbd.mFormatID = kAudioFormatMPEGLayer3
            asbd.mSampleRate = track.samplingFrequency
            asbd.mFramesPerPacket = 1152
        } else if codecID.hasPrefix("A_EAC3") {
            asbd.mFormatID = kAudioFormatEnhancedAC3
            asbd.mSampleRate = track.samplingFrequency
            asbd.mFramesPerPacket = 1536
        } else if codecID.hasPrefix("A_AC3") {
            asbd.mFormatID = kAudioFormatAC3
            asbd.mSampleRate = track.samplingFrequency
            asbd.mFramesPerPacket = 1536
        } else if codecID == "A_OPUS" {
            asbd.mFormatID = kAudioFormatOpus
            asbd.mSampleRate = 48000  // Opus always decodes at 48 kHz
            asbd.mFramesPerPacket = 0 // variable
            cookie = track.codecPrivate
        } else if codecID == "A_PCM/INT/LIT" || codecID == "A_PCM/FLOAT/IEEE" {
            let bits = track.bitDepth ?? (codecID.hasSuffix("IEEE") ? 32 : 16)
            asbd.mFormatID = kAudioFormatLinearPCM
            asbd.mSampleRate = track.samplingFrequency
            asbd.mFramesPerPacket = 1
            asbd.mBitsPerChannel = UInt32(bits)
            asbd.mBytesPerFrame = UInt32(bits / 8) * asbd.mChannelsPerFrame
            asbd.mBytesPerPacket = asbd.mBytesPerFrame
            asbd.mFormatFlags = kAudioFormatFlagIsPacked
            if codecID.hasSuffix("IEEE") {
                asbd.mFormatFlags |= kAudioFormatFlagIsFloat
            } else {
                asbd.mFormatFlags |= kAudioFormatFlagIsSignedInteger
            }
        } else {
            throw MKVError.unsupported("audio codec \(codecID)")
        }

        var fd: CMAudioFormatDescription?
        let status: OSStatus
        if let cookie, !cookie.isEmpty {
            status = cookie.withUnsafeBytes { raw in
                CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                               asbd: &asbd,
                                               layoutSize: 0, layout: nil,
                                               magicCookieSize: raw.count,
                                               magicCookie: raw.baseAddress,
                                               extensions: nil,
                                               formatDescriptionOut: &fd)
            }
        } else {
            status = CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                                    asbd: &asbd,
                                                    layoutSize: 0, layout: nil,
                                                    magicCookieSize: 0, magicCookie: nil,
                                                    extensions: nil,
                                                    formatDescriptionOut: &fd)
        }
        guard status == noErr, let out = fd else {
            throw MKVError.unsupported("CMAudioFormatDescriptionCreate failed (\(status)) for \(codecID)")
        }
        return out
    }

    // MARK: - Sample buffers

    private static func makeBlockBuffer(_ data: Data) throws -> CMBlockBuffer {
        var bb: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault,
                                                        memoryBlock: nil,
                                                        blockLength: data.count,
                                                        blockAllocator: kCFAllocatorDefault,
                                                        customBlockSource: nil,
                                                        offsetToData: 0,
                                                        dataLength: data.count,
                                                        flags: 0,
                                                        blockBufferOut: &bb)
        guard status == kCMBlockBufferNoErr, let block = bb else {
            throw MKVError.io("CMBlockBufferCreate failed (\(status))")
        }
        status = data.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!,
                                          blockBuffer: block,
                                          offsetIntoDestination: 0,
                                          dataLength: data.count)
        }
        guard status == kCMBlockBufferNoErr else {
            throw MKVError.io("CMBlockBufferReplaceDataBytes failed (\(status))")
        }
        return block
    }

    /// Wrap one demuxed compressed frame (video or compressed audio).
    static func makeSampleBuffer(_ sample: DemuxedSample,
                                 format: CMFormatDescription,
                                 isVideo: Bool) throws -> CMSampleBuffer {
        let block = try makeBlockBuffer(sample.data)
        var timing = CMSampleTimingInfo(
            duration: sample.durationNs.map { CMTime(value: $0, timescale: 1_000_000_000) } ?? .invalid,
            presentationTimeStamp: CMTime(value: sample.ptsNs, timescale: 1_000_000_000),
            decodeTimeStamp: .invalid)
        var size = sample.data.count
        var sb: CMSampleBuffer?
        let status = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault,
                                               dataBuffer: block,
                                               formatDescription: format,
                                               sampleCount: 1,
                                               sampleTimingEntryCount: 1,
                                               sampleTimingArray: &timing,
                                               sampleSizeEntryCount: 1,
                                               sampleSizeArray: &size,
                                               sampleBufferOut: &sb)
        guard status == noErr, let out = sb else {
            throw MKVError.io("CMSampleBufferCreateReady failed (\(status))")
        }
        if isVideo, !sample.isKeyframe,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(out, createIfNecessary: true) as? [NSMutableDictionary],
           let first = attachments.first {
            first[kCMSampleAttachmentKey_NotSync] = kCFBooleanTrue
        }
        return out
    }

    /// Wrap a PCM block (many frames per Matroska block).
    static func makePCMSampleBuffer(_ sample: DemuxedSample,
                                    format: CMAudioFormatDescription) throws -> CMSampleBuffer {
        guard let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              asbd.mBytesPerFrame > 0 else {
            throw MKVError.unsupported("PCM without frame size")
        }
        let bytesPerFrame = Int(asbd.mBytesPerFrame)
        let frames = sample.data.count / bytesPerFrame
        guard frames > 0 else { throw MKVError.malformed("empty PCM block") }
        let block = try makeBlockBuffer(sample.data)
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(asbd.mSampleRate)),
            presentationTimeStamp: CMTime(value: sample.ptsNs, timescale: 1_000_000_000),
            decodeTimeStamp: .invalid)
        var size = bytesPerFrame
        var sb: CMSampleBuffer?
        let status = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault,
                                               dataBuffer: block,
                                               formatDescription: format,
                                               sampleCount: CMItemCount(frames),
                                               sampleTimingEntryCount: 1,
                                               sampleTimingArray: &timing,
                                               sampleSizeEntryCount: 1,
                                               sampleSizeArray: &size,
                                               sampleBufferOut: &sb)
        guard status == noErr, let out = sb else {
            throw MKVError.io("CMSampleBufferCreateReady (PCM) failed (\(status))")
        }
        return out
    }

    static func isPCM(_ codecID: String) -> Bool { codecID.hasPrefix("A_PCM") }

    static func fourCC(_ s: String) -> FourCharCode {
        var v: FourCharCode = 0
        for u in s.utf8.prefix(4) { v = (v << 8) | FourCharCode(u) }
        return v
    }

    /// Byte length of the NALU length prefix for AVC/HEVC samples (usually 4).
    static func naluLengthSize(for track: MKVTrack) -> Int? {
        guard let priv = track.codecPrivate else { return nil }
        if track.codecID.hasPrefix("V_MPEG4/ISO/AVC") {
            guard priv.count >= 5 else { return nil }
            return Int(priv[priv.startIndex + 4] & 0x3) + 1
        }
        if track.codecID.hasPrefix("V_MPEGH/ISO/HEVC") {
            guard priv.count >= 22 else { return nil }
            return Int(priv[priv.startIndex + 21] & 0x3) + 1
        }
        return nil
    }
}
