// Pak.swift - reads Unreal Engine .pak files (versions 3 to 11).
//
// A port of the Python tool pakextract.py, which was checked against the
// sample paks of the open-source `repak` project. Supports uncompressed and
// zlib-compressed files. Encrypted paks are reported, not opened.
//
// Foundation and Compression only, so the same file builds for iOS and macOS.

import Compression
import Foundation

struct PakError: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct PakEntry {
    var path: String
    var offset: UInt64
    var compressed: UInt64
    var uncompressed: UInt64
    var slot: Int?               // compression slot, nil when stored as is
    var encrypted: Bool
    var blockSize: UInt32
    var blocks: [(UInt64, UInt64)]
    var blocksRelative: Bool     // true: blocks are relative to the start of the data
}

struct ByteReader {
    let b: [UInt8]
    var pos: Int

    init(_ b: [UInt8], pos: Int = 0) {
        self.b = b
        self.pos = pos
    }

    private func need(_ n: Int) throws {
        if n < 0 || pos + n > b.count {
            throw PakError("Unexpected end of data (damaged or not a pak?)")
        }
    }

    mutating func skip(_ n: Int) throws {
        try need(n)
        pos += n
    }

    mutating func u8() throws -> UInt8 {
        try need(1)
        let v = b[pos]
        pos += 1
        return v
    }

    mutating func u32() throws -> UInt32 {
        try need(4)
        var v: UInt32 = 0
        for i in 0..<4 { v |= UInt32(b[pos + i]) << UInt32(8 * i) }
        pos += 4
        return v
    }

    mutating func i32() throws -> Int32 {
        let v = try u32()
        return Int32(bitPattern: v)
    }

    mutating func u64() throws -> UInt64 {
        try need(8)
        var v: UInt64 = 0
        for i in 0..<8 { v |= UInt64(b[pos + i]) << UInt64(8 * i) }
        pos += 8
        return v
    }

    mutating func bytes(_ n: Int) throws -> [UInt8] {
        try need(n)
        let out = Array(b[pos..<(pos + n)])
        pos += n
        return out
    }

    mutating func string() throws -> String {
        let n32 = try i32()
        let n = Int(n32)
        if n == 0 { return "" }
        if n < 0 {
            let count = -n
            let raw = try bytes(count * 2)
            var units = [UInt16]()
            units.reserveCapacity(count)
            for i in 0..<count {
                units.append(UInt16(raw[2 * i]) | (UInt16(raw[2 * i + 1]) << 8))
            }
            if let z = units.firstIndex(of: 0) { units = Array(units[..<z]) }
            return String(decoding: units, as: UTF16.self)
        }
        let raw = try bytes(n)
        let end = raw.firstIndex(of: 0) ?? raw.count
        return String(decoding: raw[..<end], as: UTF8.self)
    }
}

final class Pak {
    let url: URL
    let size: UInt64
    private let handle: FileHandle

    private(set) var version = 0
    private(set) var v8a = false
    private(set) var indexEncrypted = false
    private(set) var mount = ""
    private(set) var compression: [String] = []
    private(set) var entries: [PakEntry] = []
    private(set) var namesKnown = true
    private var indexOffset: UInt64 = 0
    private var indexSize: UInt64 = 0

    // (version, number of compression-name slots in the footer)
    private static let candidates: [(Int, Int)] = [
        (11, 5), (10, 5), (9, 5), (8, 5), (8, 4), (7, 0), (6, 0), (5, 0), (4, 0), (3, 0),
    ]

    private static func footerSize(_ ver: Int, _ names: Int) -> Int {
        var size = 4 + 4 + 8 + 8 + 20
        if ver >= 7 { size += 16 }
        if ver >= 4 { size += 1 }
        if ver == 9 { size += 1 }
        return size + 32 * names
    }

    init(url: URL) throws {
        self.url = url
        self.handle = try FileHandle(forReadingFrom: url)
        self.size = try handle.seekToEnd()
        try readFooter()
        try readIndex()
    }

    deinit {
        try? handle.close()
    }

    // MARK: reading helpers

    private func read(at offset: UInt64, count: Int) throws -> [UInt8] {
        try handle.seek(toOffset: offset)
        guard let d = try handle.read(upToCount: count) else { return [] }
        return [UInt8](d)
    }

    // MARK: footer

    private func readFooter() throws {
        for (ver, names) in Pak.candidates {
            let fs = Pak.footerSize(ver, names)
            if UInt64(fs) > size { continue }
            let raw = try read(at: size - UInt64(fs), count: fs)
            if raw.count != fs { continue }
            var r = ByteReader(raw)
            if ver >= 7 { try r.skip(16) }
            var enc = false
            if ver >= 4 { enc = try r.u8() == 1 }
            let magic = try r.u32()
            let v = try r.u32()
            if magic != 0x5A6F_12E1 || Int(v) != ver { continue }
            indexOffset = try r.u64()
            indexSize = try r.u64()
            try r.skip(20)
            if ver == 9 { try r.skip(1) }
            var slots: [String] = []
            for _ in 0..<names {
                let nb = try r.bytes(32)
                let end = nb.firstIndex(of: 0) ?? 32
                slots.append(String(decoding: nb[..<end], as: UTF8.self))
            }
            if ver < 8 { slots = ["Zlib", "Gzip", "Oodle"] }
            version = ver
            v8a = (ver == 8 && names == 4)
            indexEncrypted = enc
            compression = slots
            return
        }
        throw PakError("Not an Unreal .pak file (no valid footer found).")
    }

    // MARK: entries

    private func readFullEntry(_ r: inout ByteReader) throws -> PakEntry {
        let offset = try r.u64()
        let comp = try r.u64()
        let unc = try r.u64()
        let slotRaw: UInt32
        if v8a {
            slotRaw = UInt32(try r.u8())
        } else {
            slotRaw = try r.u32()
        }
        try r.skip(20)
        let slot: Int? = slotRaw == 0 ? nil : Int(slotRaw) - 1
        var blocks: [(UInt64, UInt64)] = []
        if slot != nil {
            let count = Int(try r.u32())
            for _ in 0..<count {
                let s = try r.u64()
                let e = try r.u64()
                blocks.append((s, e))
            }
        }
        let flags = try r.u8()
        let bs = try r.u32()
        return PakEntry(path: "", offset: offset, compressed: comp, uncompressed: unc, slot: slot,
                        encrypted: (flags & 1) != 0, blockSize: bs, blocks: blocks, blocksRelative: false)
    }

    private func readEncodedEntry(_ buf: [UInt8], _ at: Int) throws -> PakEntry {
        var r = ByteReader(buf, pos: at)
        let bits = try r.u32()
        let slotBits = Int((bits >> 23) & 0x3F)
        let slot: Int? = slotBits == 0 ? nil : slotBits - 1
        let encrypted = (bits & (1 << 22)) != 0
        let count = Int((bits >> 6) & 0xFFFF)
        var bsize = bits & 0x3F
        if bsize == 0x3F {
            bsize = try r.u32()
        } else {
            bsize <<= 11
        }
        func varint(_ bit: UInt32, _ r: inout ByteReader) throws -> UInt64 {
            if (bits & (UInt32(1) << bit)) != 0 {
                let v = try r.u32()
                return UInt64(v)
            }
            return try r.u64()
        }
        let offset = try varint(31, &r)
        let unc = try varint(30, &r)
        var comp = unc
        if slot != nil { comp = try varint(29, &r) }
        var blocks: [(UInt64, UInt64)] = []
        if count == 1 && !encrypted {
            blocks = [(0, comp)]
        } else if count > 0 {
            var idx: UInt64 = 0
            for _ in 0..<count {
                let sz = UInt64(try r.u32())
                blocks.append((idx, idx + sz))
                idx += encrypted ? ((sz + 15) & ~UInt64(15)) : sz
            }
        }
        return PakEntry(path: "", offset: offset, compressed: comp, uncompressed: unc, slot: slot,
                        encrypted: encrypted, blockSize: bsize, blocks: blocks, blocksRelative: true)
    }

    // MARK: index

    private func readIndex() throws {
        let raw = try read(at: indexOffset, count: Int(indexSize))
        if raw.count != Int(indexSize) {
            throw PakError("The pak is truncated (its index runs past the end of the file).")
        }
        if indexEncrypted {
            throw PakError("This pak has an encrypted index. Encrypted paks are not supported yet.")
        }
        var idx = ByteReader(raw)
        mount = try idx.string()
        let count = Int(try idx.u32())
        if version < 10 {
            entries.reserveCapacity(count)
            for _ in 0..<count {
                let name = try idx.string()
                var e = try readFullEntry(&idx)
                e.path = name
                entries.append(e)
            }
            return
        }
        _ = try idx.u64()  // path hash seed
        var phi: (UInt64, UInt64)?
        var fdi: (UInt64, UInt64)?
        if try idx.u32() != 0 {
            let o = try idx.u64()
            let s = try idx.u64()
            try idx.skip(20)
            phi = (o, s)
        }
        if try idx.u32() != 0 {
            let o = try idx.u64()
            let s = try idx.u64()
            try idx.skip(20)
            fdi = (o, s)
        }
        let encSize = Int(try idx.u32())
        let encoded = try idx.bytes(encSize)
        let plainCount = Int(try idx.u32())
        var plain: [PakEntry] = []
        for _ in 0..<plainCount { plain.append(try readFullEntry(&idx)) }

        func resolve(_ offset: Int32) throws -> PakEntry {
            if offset >= 0 { return try readEncodedEntry(encoded, Int(offset)) }
            let i = -Int(offset) - 1
            if i >= plain.count { throw PakError("Bad entry reference in the index.") }
            return plain[i]
        }

        if let fdi = fdi {
            let data = try read(at: fdi.0, count: Int(fdi.1))
            if data.count != Int(fdi.1) { throw PakError("The pak is truncated (directory index).") }
            var d = ByteReader(data)
            let dirs = Int(try d.u32())
            entries.reserveCapacity(count)
            for _ in 0..<dirs {
                let dname = try d.string()
                let nfiles = Int(try d.u32())
                for _ in 0..<nfiles {
                    let fname = try d.string()
                    let off = try d.i32()
                    if off == Int32.min { continue }  // deleted
                    var e = try resolve(off)
                    let dir = dname.hasPrefix("/") ? String(dname.dropFirst()) : dname
                    e.path = dir + fname
                    entries.append(e)
                }
            }
        } else if let phi = phi {
            namesKnown = false
            let data = try read(at: phi.0, count: Int(phi.1))
            var d = ByteReader(data)
            let n = Int(try d.u32())
            for _ in 0..<n {
                let h = try d.u64()
                let off = try d.i32()
                if off == Int32.min { continue }
                var e = try resolve(off)
                e.path = "unnamed/" + String(format: "%016llx", h)
                entries.append(e)
            }
        } else {
            throw PakError("The index has neither file names nor hashes.")
        }
    }

    /// Path relative to the game root: the mount point without its leading ../ parts, plus the file path.
    func fullPath(_ e: PakEntry) -> String {
        let parts = mount.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { $0 != "." && $0 != ".." }
        return (parts + [e.path]).joined(separator: "/")
    }

    // MARK: data

    private func decompress(_ name: String, _ data: [UInt8], capacity: Int) throws -> [UInt8] {
        switch name.lowercased() {
        case "zlib":
            // Unreal stores zlib streams: a 2-byte header, deflate data, a 4-byte checksum.
            // The Compression framework wants the bare deflate data.
            if data.count < 6 { throw PakError("A compressed block is too short.") }
            let src = Array(data[2..<(data.count - 4)])
            var out = [UInt8](repeating: 0, count: max(capacity, 1))
            let n = src.withUnsafeBufferPointer { sp in
                out.withUnsafeMutableBufferPointer { op in
                    compression_decode_buffer(op.baseAddress!, op.count, sp.baseAddress!, sp.count, nil,
                                              COMPRESSION_ZLIB)
                }
            }
            if n == 0 { throw PakError("A compressed block could not be unpacked.") }
            return Array(out[0..<n])
        case "oodle":
            throw PakError("This pak uses Oodle compression, which this app cannot unpack.")
        default:
            throw PakError("This pak uses \(name) compression, which this app cannot unpack.")
        }
    }

    /// Writes the file's contents to `out`. `onBytes` is called as data is written.
    func extract(_ e: PakEntry, to out: FileHandle, onBytes: (Int) -> Void = { _ in }) throws {
        try extract(e, onBytes: onBytes) { try out.write(contentsOf: $0) }
    }

    /// Hands the file's contents to `sink` in pieces, in order.
    func extract(_ e: PakEntry, onBytes: (Int) -> Void = { _ in }, sink: (Data) throws -> Void) throws {
        if e.encrypted { throw PakError("\(e.path) is encrypted. Encrypted paks are not supported yet.") }
        if e.uncompressed == 0 { return }
        // Work out where the data starts: the record has its own header first.
        let fixed = v8a ? 45 : 48
        let hdr = try read(at: e.offset, count: fixed + 4)
        if hdr.count < fixed + 4 { throw PakError("The pak is truncated inside \(e.path).") }
        var hr = ByteReader(hdr)
        try hr.skip(24)
        let slotRaw: UInt32
        if v8a {
            slotRaw = UInt32(try hr.u8())
        } else {
            slotRaw = try hr.u32()
        }
        try hr.skip(20)
        var headerLen = fixed
        if slotRaw != 0 {
            let c = Int(try hr.u32())
            headerLen += 4 + 16 * c
        }
        headerLen += 5
        let dataStart = e.offset + UInt64(headerLen)

        var written: UInt64 = 0
        if e.slot == nil {
            var pos = dataStart
            var remaining = e.compressed
            while remaining > 0 {
                let take = Int(min(UInt64(1 << 20), remaining))
                let buf = try read(at: pos, count: take)
                if buf.count != take { throw PakError("The pak is truncated inside \(e.path).") }
                try sink(Data(buf))
                written += UInt64(take)
                pos += UInt64(take)
                remaining -= UInt64(take)
                onBytes(take)
            }
        } else {
            guard let slot = e.slot, slot < compression.count, !compression[slot].isEmpty else {
                throw PakError("Unknown compression in \(e.path).")
            }
            let name = compression[slot]
            for (s, t) in e.blocks {
                var rel: Int64
                var relEnd: Int64
                if e.blocksRelative {
                    rel = Int64(s)
                    relEnd = Int64(t)
                } else {
                    let base: Int64 = version >= 5 ? Int64(e.offset) : 0
                    rel = base + Int64(s) - Int64(dataStart)
                    relEnd = base + Int64(t) - Int64(dataStart)
                }
                if rel < 0 || relEnd < rel { throw PakError("Bad block range in \(e.path).") }
                let size = Int(relEnd - rel)
                let buf = try read(at: dataStart + UInt64(rel), count: size)
                if buf.count != size { throw PakError("The pak is truncated inside \(e.path).") }
                let cap = e.blockSize > 0 ? Int(e.blockSize) : Int(min(e.uncompressed, 1 << 28))
                let piece = try decompress(name, buf, capacity: cap)
                try sink(Data(piece))
                written += UInt64(piece.count)
                onBytes(piece.count)
            }
        }
        if written != e.uncompressed {
            throw PakError("\(e.path): got \(written) bytes, expected \(e.uncompressed).")
        }
    }
}
