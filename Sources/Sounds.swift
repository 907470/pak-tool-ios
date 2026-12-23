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
}
