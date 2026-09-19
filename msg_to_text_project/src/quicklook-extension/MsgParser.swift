import Foundation

enum MsgError: Error { case notOle, tooShort }

// Parse an Outlook .msg (OLE/CFB compound file) into plain text.
// Ported from the verified Python parser. Pure stdlib, no external calls.
func msgToText(_ data: Data) throws -> String {
    let b = [UInt8](data)
    guard b.count >= 512 else { throw MsgError.tooShort }
    guard b[0] == 0xD0, b[1] == 0xCF, b[2] == 0x11, b[3] == 0xE0 else { throw MsgError.notOle }

    func u16(_ o: Int) -> Int { o + 2 <= b.count ? Int(b[o]) | (Int(b[o+1]) << 8) : 0 }
    func u32i(_ o: Int) -> UInt32 {
        o + 4 <= b.count ? UInt32(b[o]) | (UInt32(b[o+1]) << 8) | (UInt32(b[o+2]) << 16) | (UInt32(b[o+3]) << 24) : 0
    }

    let sectorSize = 1 << u16(30)
    let miniSize   = 1 << u16(32)
    let firstDir   = Int(u32i(48))
    let miniCutoff = u32i(56)
    let firstMiniFat = u32i(60)
    let firstDifat = u32i(68)
    let numDifat   = u32i(72)
    let perSector  = sectorSize / 4
    let ENDOFCHAIN: UInt32 = 0xFFFFFFFE
    let FREESECT:   UInt32 = 0xFFFFFFFF
    let NOSTREAM:   UInt32 = 0xFFFFFFFF

    func sectorOffset(_ sid: Int) -> Int { (sid + 1) * sectorSize }

    // DIFAT -> FAT sector ids
    var difat: [UInt32] = []
    for i in 0..<109 { difat.append(u32i(76 + i*4)) }
    var sid = firstDifat
    var dcount: UInt32 = 0
    while sid != ENDOFCHAIN, sid != FREESECT, dcount < numDifat {
        let base = sectorOffset(Int(sid))
        for i in 0..<(perSector - 1) { difat.append(u32i(base + i*4)) }
        sid = u32i(base + (perSector - 1)*4)
        dcount += 1
    }
    let fatSectors = difat.filter { $0 != FREESECT }.map { Int($0) }

    // FAT
    var fat: [UInt32] = []
    for fs in fatSectors {
        let base = sectorOffset(fs)
        for i in 0..<perSector {
            let o = base + i*4
            if o + 4 <= b.count { fat.append(u32i(o)) }
        }
    }

    func chain(_ start: UInt32) -> [Int] {
        var out: [Int] = []
        var s = start
        var seen = Set<UInt32>()
        while s != ENDOFCHAIN, s != FREESECT, Int(s) < fat.count, !seen.contains(s) {
            seen.insert(s); out.append(Int(s)); s = fat[Int(s)]
        }
        return out
    }

    func readBig(_ start: UInt32, _ size: Int) -> [UInt8] {
        var out: [UInt8] = []
        for s in chain(start) {
            let base = sectorOffset(s)
            let end = min(base + sectorSize, b.count)
            if base < end { out.append(contentsOf: b[base..<end]) }
        }
        if size >= 0, out.count > size { out = Array(out[0..<size]) }
        return out
    }

    // Directory entries
    let dirBytes = readBig(UInt32(firstDir), -1)
    struct DirEntry { var name: String; var type: UInt8; var start: UInt32; var size: Int; var left: UInt32; var right: UInt32; var child: UInt32 }
    var entries: [DirEntry] = []
    var p = 0
    while p + 128 <= dirBytes.count {
        let e = Array(dirBytes[p..<p+128])
        func le32(_ o: Int) -> UInt32 { UInt32(e[o]) | (UInt32(e[o+1]) << 8) | (UInt32(e[o+2]) << 16) | (UInt32(e[o+3]) << 24) }
        let nameLen = Int(e[64]) | (Int(e[65]) << 8)
        var name = ""
        if nameLen >= 2 {
            let n = min(nameLen - 2, 64)
            if n > 0, let s = String(bytes: e[0..<n], encoding: .utf16LittleEndian) { name = s }
        }
        let sz = Int(le32(120))   // low 32 bits; sufficient for real .msg files
        entries.append(DirEntry(name: name, type: e[66], start: le32(116), size: sz,
                                left: le32(68), right: le32(72), child: le32(76)))
        p += 128
    }
    guard !entries.isEmpty else { throw MsgError.notOle }
    let root = entries[0]

    // mini stream + mini FAT
    let miniStream = readBig(root.start, root.size)
    var miniFat: [UInt32] = []
    for s in chain(firstMiniFat) {
        let base = sectorOffset(s)
        for k in 0..<perSector {
            let o = base + k*4
            if o + 4 <= b.count { miniFat.append(u32i(o)) }
        }
    }
    func readMini(_ start: UInt32, _ size: Int) -> [UInt8] {
        var out: [UInt8] = []
        var s = start
        var seen = Set<UInt32>()
        while s != ENDOFCHAIN, s != FREESECT, Int(s) < miniFat.count, !seen.contains(s) {
            seen.insert(s)
            let off = Int(s) * miniSize
            let end = min(off + miniSize, miniStream.count)
            if off < end { out.append(contentsOf: miniStream[off..<end]) }
            s = miniFat[Int(s)]
        }
        if out.count > size { out = Array(out[0..<size]) }
        return out
    }
    func readEntry(_ e: DirEntry) -> [UInt8] {
        (UInt32(e.size) >= miniCutoff) ? readBig(e.start, e.size) : readMini(e.start, e.size)
    }

    // top-level children of root (do not descend into nested storages)
    var top: [DirEntry] = []
    var stack: [UInt32] = [root.child]
    var seen = Set<UInt32>()
    while let idx = stack.popLast() {
        if idx == NOSTREAM || Int(idx) >= entries.count || seen.contains(idx) { continue }
        seen.insert(idx)
        let e = entries[Int(idx)]
        top.append(e)
        stack.append(e.left); stack.append(e.right)
    }

    // collect substorage streams + the properties stream
    var props: [String: [UInt8]] = [:]
    var headerStream: [UInt8]? = nil
    for e in top where e.type == 2 {
        if e.name.hasPrefix("__substg1.0_") {
            props[String(e.name.dropFirst(12)).uppercased()] = readEntry(e)
        } else if e.name.hasPrefix("__properties") {
            headerStream = readEntry(e)
        }
    }

    func dec(_ pid: String) -> String {
        if let d = props[pid + "001F"] {
            return (String(bytes: d, encoding: .utf16LittleEndian) ?? "").replacingOccurrences(of: "\0", with: "")
        }
        if let d = props[pid + "001E"] {
            let s = String(bytes: d, encoding: .windowsCP1252) ?? String(bytes: d, encoding: .isoLatin1) ?? ""
            return s.replacingOccurrences(of: "\0", with: "")
        }
        return ""
    }

    func htmlToText(_ html: String) -> String {
        var s = html
        s = s.replacingOccurrences(of: "(?is)<(script|style).*?</\\1>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</p\\s*>", with: "\n\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</(div|tr|li|h[1-6])\\s*>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?s)<[^>]+>", with: "", options: .regularExpression)
        for (k, v) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"] {
            s = s.replacingOccurrences(of: k, with: v)
        }
        s = s.replacingOccurrences(of: "[ \\t]+\\n", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func body() -> String {
        let plain = dec("1000")
        if !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return plain }
        if let h = props["10130102"] ?? props["1013001F"] ?? props["1013001E"] {
            let html = String(bytes: h, encoding: .utf8) ?? String(bytes: h, encoding: .windowsCP1252) ?? String(bytes: h, encoding: .isoLatin1) ?? ""
            return htmlToText(html)
        }
        return "(no plain-text body found in this message)"
    }

    func dateStr() -> String {
        let hdr = dec("007D")
        if !hdr.isEmpty {
            for line in hdr.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
                let l = String(line)
                if l.lowercased().hasPrefix("date:") {
                    return String(l.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        if let d = headerStream {
            var j = 32
            while j + 16 <= d.count {
                let ptype = UInt16(d[j]) | (UInt16(d[j+1]) << 8)
                let pid   = UInt16(d[j+2]) | (UInt16(d[j+3]) << 8)
                if pid == 0x0039, ptype == 0x0040 {
                    var ft: UInt64 = 0
                    for k in 0..<8 { ft |= UInt64(d[j+8+k]) << (8*k) }
                    if ft != 0 {
                        let unix = Double(ft) / 10_000_000.0 - 11_644_473_600.0
                        let f = DateFormatter()
                        f.locale = Locale(identifier: "en_US_POSIX")
                        f.timeZone = TimeZone(identifier: "UTC")
                        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss '+0000'"
                        return f.string(from: Date(timeIntervalSince1970: unix))
                    }
                }
                j += 16
            }
        }
        return ""
    }

    let subject = dec("0037").isEmpty ? "(no subject)" : dec("0037")
    let nm = dec("0C1A")
    let email = dec("5D01").isEmpty ? dec("0C1F") : dec("5D01")
    let to = dec("0E04")
    let cc = dec("0E03")
    let dt = dateStr()
    let bd = body()

    var frm = nm
    if !email.isEmpty, email.lowercased() != nm.lowercased() {
        frm = (frm + " <" + email + ">").trimmingCharacters(in: .whitespaces)
    }
    var lines: [String] = []
    if !frm.isEmpty { lines.append("From:    " + frm) }
    if !to.isEmpty  { lines.append("To:      " + to) }
    if !cc.isEmpty  { lines.append("Cc:      " + cc) }
    if !dt.isEmpty  { lines.append("Date:    " + dt) }
    lines.append("Subject: " + subject)

    let out = lines.joined(separator: "\n") + "\n\n" + String(repeating: "-", count: 70) + "\n\n" + bd + "\n"
    return out.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
}
