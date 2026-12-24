// Fonts.swift - pulls a TrueType or OpenType font out of a cooked Unreal FontFace (.uexp).
//
// A FontFace asset keeps the whole font file inline as plain bytes. The bytes start with
// an sfnt header (00 01 00 00 for TrueType, "OTTO" for OpenType with CFF outlines, or
// "true"), followed by a table directory. The directory tells how long the font is, so
// no Unreal header has to be understood.

import Foundation

enum FontExtract {
    private static func be16(_ b: [UInt8], _ o: Int) -> Int { return (Int(b[o]) << 8) | Int(b[o + 1]) }
    private static func be32(_ b: [UInt8], _ o: Int) -> Int {
        return (Int(b[o]) << 24) | (Int(b[o + 1]) << 16) | (Int(b[o + 2]) << 8) | Int(b[o + 3])
    }

    /// The font file inside `b` and its extension ("ttf" or "otf"), or nil when there is none.
    static func font(in b: [UInt8]) -> (ext: String, data: [UInt8])? {
        let n = b.count
        if n < 64 { return nil }
        var i = 0
        while i + 12 <= n {
            let isTrueType = b[i] == 0 && b[i + 1] == 1 && b[i + 2] == 0 && b[i + 3] == 0
            let isOpen = b[i] == 0x4F && b[i + 1] == 0x54 && b[i + 2] == 0x54 && b[i + 3] == 0x4F // OTTO
            let isTrue = b[i] == 0x74 && b[i + 1] == 0x72 && b[i + 2] == 0x75 && b[i + 3] == 0x65 // true
            if isTrueType || isOpen || isTrue, let len = sfntLength(b, i) {
                return (isOpen ? "otf" : "ttf", Array(b[i..<(i + len)]))
            }
            i += 1
        }
        return nil
    }

    /// Length of the font that starts at `s`, from its table directory, or nil if it is not one.
    private static func sfntLength(_ b: [UInt8], _ s: Int) -> Int? {
        let avail = b.count - s
        let tables = be16(b, s + 4)
        if tables < 4 || tables > 64 || 12 + 16 * tables > avail { return nil }
        var end = 12 + 16 * tables
        var hasHead = false
        var hasCmap = false
        for t in 0..<tables {
            let r = s + 12 + 16 * t
            for k in 0..<4 where b[r + k] < 0x20 || b[r + k] > 0x7E { return nil }
            let tag = String(bytes: b[r..<(r + 4)], encoding: .ascii) ?? ""
            let off = be32(b, r + 8)
            let len = be32(b, r + 12)
            if off < 12 + 16 * tables || len < 0 || off + len > avail { return nil }
            if tag == "head" { hasHead = true }
            if tag == "cmap" { hasCmap = true }
            end = max(end, off + len)
        }
        if !hasHead || !hasCmap { return nil }
        return min(avail, (end + 3) & ~3)
    }
}
