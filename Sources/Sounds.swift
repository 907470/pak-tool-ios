// Sounds.swift - pulls the Ogg Vorbis audio out of a cooked Unreal SoundWave (.uexp).
//
// In the Manic Miners files (Unreal 4.22) the audio is stored inline as plain
// Ogg Vorbis. Just before the "OggS" marker sits a small bulk-data header:
// flags (4 bytes), element count (4), size on disk (4) and file offset (8).
// The count and the size are equal and give the length of the Ogg data.

import Foundation

enum SoundExtract {
    private static func le32(_ b: [UInt8], _ o: Int) -> Int {
        return Int(b[o]) | (Int(b[o + 1]) << 8) | (Int(b[o + 2]) << 16) | (Int(b[o + 3]) << 24)
    }

    /// The Ogg data inside `b`, or nil when this file holds no audio.
    static func ogg(in b: [UInt8]) -> [UInt8]? {
        let n = b.count
        if n < 64 { return nil }
        var i = 20
        while i + 4 <= n {
            if b[i] == 0x4F && b[i + 1] == 0x67 && b[i + 2] == 0x67 && b[i + 3] == 0x53 {
                let count = le32(b, i - 16)
                let size = le32(b, i - 12)
                if count == size && count > 27 && i + count <= n {
                    return Array(b[i..<(i + count)])
                }
            }
            i += 1
        }
        return nil
    }

    /// Walks Ogg pages from `start` until the one marked end-of-stream.
    /// Works whatever the bulk-data header around the audio looks like.
    static func oggByPages(in b: [UInt8], from start: Int) -> [UInt8]? {
        var p = start
        while p + 27 <= b.count {
            if !(b[p] == 0x4F && b[p + 1] == 0x67 && b[p + 2] == 0x67 && b[p + 3] == 0x53) { return nil }
            let type = b[p + 5]
            let segments = Int(b[p + 26])
            if p + 27 + segments > b.count { return nil }
            var body = 0
            for i in 0..<segments { body += Int(b[p + 27 + i]) }
            let end = p + 27 + segments + body
            if end > b.count { return nil }
            p = end
            if type & 0x04 != 0 { return Array(b[start..<p]) }
        }
        return nil
    }

    /// Plain PCM audio stored as a RIFF/WAVE file.
    static func wav(in b: [UInt8]) -> [UInt8]? {
        var i = 0
        while i + 12 <= b.count {
            if b[i] == 0x52 && b[i + 1] == 0x49 && b[i + 2] == 0x46 && b[i + 3] == 0x46
                && b[i + 8] == 0x57 && b[i + 9] == 0x41 && b[i + 10] == 0x56 && b[i + 11] == 0x45,
               let len = le32opt(b, i + 4), len >= 4, i + 8 + len <= b.count {
                return Array(b[i..<(i + 8 + len)])
            }
            i += 1
        }
        return nil
    }

    private static func le32opt(_ b: [UInt8], _ o: Int) -> Int? {
        if o + 4 > b.count { return nil }
        return le32(b, o)
    }

    /// The audio inside a cooked SoundWave: its file extension and bytes.
    static func audio(in b: [UInt8]) -> (ext: String, data: [UInt8])? {
        if let o = ogg(in: b) { return ("ogg", o) }
        var i = 0
        while i + 4 <= b.count {
            if b[i] == 0x4F && b[i + 1] == 0x67 && b[i + 2] == 0x67 && b[i + 3] == 0x53,
               let o = oggByPages(in: b, from: i) {
                return ("ogg", o)
            }
            i += 1
        }
        if let w = wav(in: b) { return ("wav", w) }
        return nil
    }
}

