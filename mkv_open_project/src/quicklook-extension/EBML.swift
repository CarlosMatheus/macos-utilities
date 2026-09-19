//
//  EBML.swift
//  Minimal EBML (Extensible Binary Meta Language) reader — the binary syntax
//  underlying Matroska/WebM. Foundation only, no third-party code.
//

import Foundation

enum MKVError: Error, CustomStringConvertible {
    case eof
    case io(String)
    case malformed(String)
    case unsupported(String)

    var description: String {
        switch self {
        case .eof:                return "unexpected end of file"
        case .io(let m):          return "I/O error: \(m)"
        case .malformed(let m):   return "malformed file: \(m)"
        case .unsupported(let m): return "unsupported: \(m)"
        }
    }
}

/// Random-access read-only file with a small read-ahead buffer.
/// All physical reads go through pread(2); `offset` is the logical cursor.
/// Not thread-safe — confine each instance to one queue.
final class RandomAccessFile {
    private let fd: Int32
    let length: UInt64
    private(set) var offset: UInt64 = 0

    private var buffer: [UInt8] = []
    private var bufferStart: UInt64 = 0
    private static let chunkSize = 1 << 19  // 512 KiB read-ahead

    init(url: URL) throws {
        fd = open(url.path, O_RDONLY)
        guard fd >= 0 else {
            throw MKVError.io("open(\(url.path)): \(String(cString: strerror(errno)))")
        }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            let e = errno
            close(fd)
            throw MKVError.io("fstat: \(String(cString: strerror(e)))")
        }
        length = UInt64(st.st_size)
    }

    deinit { close(fd) }

    func seek(to newOffset: UInt64) { offset = newOffset }

    var isAtEnd: Bool { offset >= length }

    func readByte() throws -> UInt8 {
        if offset < bufferStart || offset >= bufferStart + UInt64(buffer.count) {
            try refill()
        }
        let b = buffer[Int(offset - bufferStart)]
        offset += 1
        return b
    }

    /// Read exactly `count` bytes at the current offset (throws .eof if short).
    func read(_ count: Int) throws -> Data {
        if count == 0 { return Data() }
        guard offset < length, UInt64(count) <= length - offset else { throw MKVError.eof }
        // Small reads come from the read-ahead buffer; large ones go straight to pread.
        if count <= RandomAccessFile.chunkSize {
            if offset < bufferStart || offset + UInt64(count) > bufferStart + UInt64(buffer.count) {
                try refill()
            }
            if offset >= bufferStart, offset + UInt64(count) <= bufferStart + UInt64(buffer.count) {
                let lo = Int(offset - bufferStart)
                let d = Data(buffer[lo ..< lo + count])
                offset += UInt64(count)
                return d
            }
        }
        var d = Data(count: count)
        let off = offset
        let n = d.withUnsafeMutableBytes { raw -> Int in
            preadFull(fd, raw.baseAddress!, count, off_t(off))
        }
        guard n == count else { throw MKVError.eof }
        offset += UInt64(count)
        return d
    }

    private func refill() throws {
        guard offset < length else { throw MKVError.eof }
        let want = Int(min(UInt64(RandomAccessFile.chunkSize), length - offset))
        var tmp = [UInt8](repeating: 0, count: want)
        let off = offset
        let n = tmp.withUnsafeMutableBytes { raw in
            preadFull(fd, raw.baseAddress!, want, off_t(off))
        }
        guard n > 0 else { throw MKVError.eof }
        if n < want { tmp.removeLast(want - n) }
        buffer = tmp
        bufferStart = offset
    }
}

/// pread() that retries on EINTR and short reads.
private func preadFull(_ fd: Int32, _ buf: UnsafeMutableRawPointer, _ count: Int, _ off: off_t) -> Int {
    var done = 0
    while done < count {
        let n = pread(fd, buf.advanced(by: done), count - done, off + off_t(done))
        if n == 0 { break }
        if n < 0 {
            if errno == EINTR { continue }
            return done > 0 ? done : -1
        }
        done += n
    }
    return done
}

struct EBMLElement {
    let id: UInt32
    /// Payload size in bytes; nil means "unknown size" (legal for Segment/Cluster).
    let size: UInt64?
    let headerStart: UInt64
    let payloadStart: UInt64
    var payloadEnd: UInt64? { size.map { payloadStart + $0 } }
}

final class EBMLReader {
    let file: RandomAccessFile
    init(file: RandomAccessFile) { self.file = file }

    /// Element ID: 1–4 bytes, marker bit kept (e.g. Segment reads as 0x18538067).
    func readElementID() throws -> UInt32 {
        let first = try file.readByte()
        let len: Int
        if first & 0x80 != 0 { len = 1 }
        else if first & 0x40 != 0 { len = 2 }
        else if first & 0x20 != 0 { len = 3 }
        else if first & 0x10 != 0 { len = 4 }
        else {
            throw MKVError.malformed("invalid element ID byte 0x\(String(first, radix: 16)) at offset \(file.offset - 1)")
        }
        var v = UInt32(first)
        for _ in 1..<len { v = (v << 8) | UInt32(try file.readByte()) }
        return v
    }

    /// Data-size field: 1–8 bytes, marker stripped; nil = "unknown size".
    func readSize() throws -> UInt64? {
        let first = try file.readByte()
        guard first != 0 else {
            throw MKVError.malformed("size VINT longer than 8 bytes at offset \(file.offset - 1)")
        }
        var len = 1
        var mask: UInt8 = 0x80
        while first & mask == 0 { mask >>= 1; len += 1 }
        var v = UInt64(first & (mask &- 1))
        for _ in 1..<len { v = (v << 8) | UInt64(try file.readByte()) }
        let allOnes = (UInt64(1) << (7 * len)) - 1
        return v == allOnes ? nil : v
    }

    func readElementHeader() throws -> EBMLElement {
        let start = file.offset
        let id = try readElementID()
        let size = try readSize()
        return EBMLElement(id: id, size: size, headerStart: start, payloadStart: file.offset)
    }

    func skip(_ e: EBMLElement) throws {
        guard let end = e.payloadEnd else {
            throw MKVError.malformed("cannot skip unknown-size element 0x\(String(e.id, radix: 16))")
        }
        file.seek(to: end)
    }

    func readUInt(_ e: EBMLElement) throws -> UInt64 {
        guard let size = e.size, size <= 8 else { throw MKVError.malformed("bad uint size") }
        var v: UInt64 = 0
        for _ in 0..<size { v = (v << 8) | UInt64(try file.readByte()) }
        return v
    }

    func readFloat(_ e: EBMLElement) throws -> Double {
        guard let size = e.size else { throw MKVError.malformed("unknown-size float") }
        switch size {
        case 0: return 0
        case 4: return Double(Float(bitPattern: UInt32(truncatingIfNeeded: try readRaw(4))))
        case 8: return Double(bitPattern: try readRaw(8))
        default: throw MKVError.malformed("float of size \(size)")
        }
    }

    private func readRaw(_ n: Int) throws -> UInt64 {
        var v: UInt64 = 0
        for _ in 0..<n { v = (v << 8) | UInt64(try file.readByte()) }
        return v
    }

    func readString(_ e: EBMLElement) throws -> String {
        let d = try readData(e)
        let trimmed = d.prefix(while: { $0 != 0 })
        return String(data: trimmed, encoding: .utf8) ?? ""
    }

    func readData(_ e: EBMLElement) throws -> Data {
        guard let size = e.size else { throw MKVError.malformed("unknown-size binary element") }
        guard size <= UInt64(Int.max) else { throw MKVError.malformed("oversized element") }
        return try file.read(Int(size))
    }
}

/// Cursor over an in-memory Data for parsing block payload headers.
struct ByteCursor {
    let data: Data
    private(set) var index: Data.Index

    init(_ d: Data) {
        data = d
        index = d.startIndex
    }

    var remaining: Int { data.distance(from: index, to: data.endIndex) }
    var consumed: Int { data.distance(from: data.startIndex, to: index) }

    mutating func byte() throws -> UInt8 {
        guard index < data.endIndex else { throw MKVError.malformed("block truncated") }
        defer { index = data.index(after: index) }
        return data[index]
    }

    /// Plain VINT with marker stripped (track numbers, EBML-lace first size).
    mutating func vint() throws -> UInt64 {
        let first = try byte()
        guard first != 0 else { throw MKVError.malformed("VINT too long in block") }
        var len = 1
        var mask: UInt8 = 0x80
        while first & mask == 0 { mask >>= 1; len += 1 }
        var v = UInt64(first & (mask &- 1))
        for _ in 1..<len { v = (v << 8) | UInt64(try byte()) }
        return v
    }

    /// Signed VINT (EBML-lace size deltas): value minus (2^(7*len-1) - 1).
    mutating func signedVint() throws -> Int64 {
        let first = try byte()
        guard first != 0 else { throw MKVError.malformed("signed VINT too long in block") }
        var len = 1
        var mask: UInt8 = 0x80
        while first & mask == 0 { mask >>= 1; len += 1 }
        var v = UInt64(first & (mask &- 1))
        for _ in 1..<len { v = (v << 8) | UInt64(try byte()) }
        let bias = (UInt64(1) << (7 * len - 1)) - 1
        return Int64(v) - Int64(bias)
    }

    mutating func int16BE() throws -> Int16 {
        let hi = try byte()
        let lo = try byte()
        return Int16(bitPattern: (UInt16(hi) << 8) | UInt16(lo))
    }
}
