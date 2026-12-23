// Textures.swift - turns a cooked Unreal Texture2D (.uexp + .ubulk) into a PNG.
//
// Layout of the Unreal 4.22 .uexp that Manic Miners uses, found by looking at real files:
//   ... SizeX(4) SizeY(4) PackedData(4) FString PixelFormat FirstMip(4) NumMips(4)
//   then per mip: bCooked(4), bulk header { flags(4) count(4) size(4) offset(8) },
//   the pixels right here when the "separate file" flag (0x100) is clear, then SizeX(4) SizeY(4) SizeZ(4).
// Mips whose flag 0x100 is set live in the .ubulk, one after another, biggest first.

import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

struct DecodedTexture {
    var width: Int
    var height: Int
    var rgba: [UInt8]
}

enum TextureExtract {
    private static func le32(_ b: [UInt8], _ o: Int) -> Int? {
        if o < 0 || o + 4 > b.count { return nil }
        return Int(b[o]) | (Int(b[o + 1]) << 8) | (Int(b[o + 2]) << 16) | (Int(b[o + 3]) << 24)
    }

    /// Decodes the biggest mip. `bulk` is the contents of the matching .ubulk, if there is one.
    static func decode(uexp b: [UInt8], bulk: [UInt8]?) -> DecodedTexture? {
        // find "PF_" and the length that sits right before it
        var p = 12
        var found = -1
        while p + 3 < b.count {
            if b[p] == 0x50 && b[p + 1] == 0x46 && b[p + 2] == 0x5F {
                if let len = le32(b, p - 4), len > 4, len < 40, p + len <= b.count, b[p + len - 1] == 0 {
                    found = p
                    break
                }
            }
            p += 1
        }
        if found < 0 { return nil }
        guard let len = le32(b, found - 4),
              let sx = le32(b, found - 16), let sy = le32(b, found - 12) else { return nil }
        let format = String(decoding: b[found..<(found + len - 1)], as: UTF8.self)
        var o = found + len
        guard let firstMip = le32(b, o), let numMips = le32(b, o + 4), numMips > 0, numMips < 20 else { return nil }
        _ = firstMip
        o += 8
        var bulkPos = 0
        for m in 0..<numMips {
            guard let flags = le32(b, o + 4), let count = le32(b, o + 8) else { return nil }
            o += 4 + 20                      // bCooked + bulk header
            let separate = (flags & 0x100) != 0
            var data: [UInt8]?
            if separate {
                if let bk = bulk, bulkPos + count <= bk.count { data = Array(bk[bulkPos..<(bulkPos + count)]) }
                bulkPos += count
            } else {
                if o + count > b.count { return nil }
                data = Array(b[o..<(o + count)])
                o += count
            }
            guard let w = le32(b, o), let h = le32(b, o + 4) else { return nil }
            o += 12
            if m == 0 {
                guard let d = data, w > 0, h > 0, w <= 8192, h <= 8192 else { return nil }
                _ = (sx, sy)
                guard let rgba = pixels(format: format, data: d, w: w, h: h) else { return nil }
                return DecodedTexture(width: w, height: h, rgba: rgba)
            }
        }
        return nil
    }

    static func pixels(format: String, data d: [UInt8], w: Int, h: Int) -> [UInt8]? {
        switch format {
        case "PF_DXT5": return d.count >= blocks(w, h) * 16 ? bc(d, w, h, 16, alpha: true) : nil
        case "PF_DXT1": return d.count >= blocks(w, h) * 8 ? bc(d, w, h, 8, alpha: false) : nil
        case "PF_BC5": return d.count >= blocks(w, h) * 16 ? bc5(d, w, h) : nil
        case "PF_G8":
            if d.count < w * h { return nil }
            var out = [UInt8](repeating: 255, count: w * h * 4)
            for i in 0..<(w * h) { out[i * 4] = d[i]; out[i * 4 + 1] = d[i]; out[i * 4 + 2] = d[i] }
            return out
        case "PF_B8G8R8A8":
            if d.count < w * h * 4 { return nil }
            var out = d
            var i = 0
            while i + 3 < out.count { out.swapAt(i, i + 2); i += 4 }
            return Array(out[0..<(w * h * 4)])
        default: return nil
        }
    }

    private static func blocks(_ w: Int, _ h: Int) -> Int { max(1, (w + 3) / 4) * max(1, (h + 3) / 4) }

    private static func bc(_ d: [UInt8], _ w: Int, _ h: Int, _ blockSize: Int, alpha: Bool) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * h * 4)
        let bw = max(1, (w + 3) / 4), bh = max(1, (h + 3) / 4)
        var p = 0
        func rgb(_ c: Int) -> (Int, Int, Int) {
            (((c >> 11) & 31) * 255 / 31, ((c >> 5) & 63) * 255 / 63, (c & 31) * 255 / 31)
        }
        for by in 0..<bh {
            for bx in 0..<bw {
                var al = [Int](repeating: 255, count: 8)
                var alphaBits: UInt64 = 0
                var cp = p
                if alpha {
                    let a0 = Int(d[p]), a1 = Int(d[p + 1])
                    al[0] = a0; al[1] = a1
                    if a0 > a1 { for i in 1..<7 { al[i + 1] = ((7 - i) * a0 + i * a1) / 7 } }
                    else {
                        for i in 1..<5 { al[i + 1] = ((5 - i) * a0 + i * a1) / 5 }
                        al[6] = 0; al[7] = 255
                    }
                    for i in 0..<6 { alphaBits |= UInt64(d[p + 2 + i]) << UInt64(8 * i) }
                    cp = p + 8
                }
                let c0 = Int(d[cp]) | (Int(d[cp + 1]) << 8)
                let c1 = Int(d[cp + 2]) | (Int(d[cp + 3]) << 8)
                let bits = UInt32(d[cp + 4]) | (UInt32(d[cp + 5]) << 8) | (UInt32(d[cp + 6]) << 16) | (UInt32(d[cp + 7]) << 24)
                let r0 = rgb(c0), r1 = rgb(c1)
                var cols: [(Int, Int, Int, Int)]
                if alpha || c0 > c1 {
                    cols = [(r0.0, r0.1, r0.2, 255), (r1.0, r1.1, r1.2, 255),
                            ((2 * r0.0 + r1.0) / 3, (2 * r0.1 + r1.1) / 3, (2 * r0.2 + r1.2) / 3, 255),
                            ((r0.0 + 2 * r1.0) / 3, (r0.1 + 2 * r1.1) / 3, (r0.2 + 2 * r1.2) / 3, 255)]
                } else {
                    cols = [(r0.0, r0.1, r0.2, 255), (r1.0, r1.1, r1.2, 255),
                            ((r0.0 + r1.0) / 2, (r0.1 + r1.1) / 2, (r0.2 + r1.2) / 2, 255), (0, 0, 0, 0)]
                }
                for py in 0..<4 {
                    for px in 0..<4 {
                        let x = bx * 4 + px, y = by * 4 + py
                        if x >= w || y >= h { continue }
                        let k = py * 4 + px
                        let c = cols[Int((bits >> UInt32(2 * k)) & 3)]
                        let a = alpha ? al[Int((alphaBits >> UInt64(3 * k)) & 7)] : c.3
                        let o = (y * w + x) * 4
                        out[o] = UInt8(c.0); out[o + 1] = UInt8(c.1); out[o + 2] = UInt8(c.2); out[o + 3] = UInt8(a)
                    }
                }
                p += blockSize
            }
        }
        return out
    }

    /// BC5 (two-channel, used for normal maps): red and green are stored, blue is rebuilt.
    private static func bc5(_ d: [UInt8], _ w: Int, _ h: Int) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: w * h * 4)
        let bw = max(1, (w + 3) / 4), bh = max(1, (h + 3) / 4)
        func channel(_ p: Int) -> [Int] {
            let a0 = Int(d[p]), a1 = Int(d[p + 1])
            var al = [a0, a1, 0, 0, 0, 0, 0, 0]
            if a0 > a1 { for i in 1..<7 { al[i + 1] = ((7 - i) * a0 + i * a1) / 7 } }
            else {
                for i in 1..<5 { al[i + 1] = ((5 - i) * a0 + i * a1) / 5 }
                al[6] = 0; al[7] = 255
            }
            var bits: UInt64 = 0
            for i in 0..<6 { bits |= UInt64(d[p + 2 + i]) << UInt64(8 * i) }
            return (0..<16).map { al[Int((bits >> UInt64(3 * $0)) & 7)] }
        }
        var p = 0
        for by in 0..<bh {
            for bx in 0..<bw {
                let r = channel(p), g = channel(p + 8)
                for py in 0..<4 {
                    for px in 0..<4 {
                        let x = bx * 4 + px, y = by * 4 + py
                        if x >= w || y >= h { continue }
                        let k = py * 4 + px
                        let nx = Double(r[k]) / 127.5 - 1, ny = Double(g[k]) / 127.5 - 1
                        let nz = (max(0, 1 - nx * nx - ny * ny)).squareRoot()
                        let o = (y * w + x) * 4
                        out[o] = UInt8(r[k]); out[o + 1] = UInt8(g[k])
                        out[o + 2] = UInt8(max(0, min(255, (nz + 1) * 127.5)))
                    }
                }
                p += 16
            }
        }
        return out
    }

    /// A one-line description of a texture file, for the report when it cannot be converted.
    static func describe(uexp b: [UInt8]) -> String {
        var p = 12
        while p + 3 < b.count {
            if b[p] == 0x50 && b[p + 1] == 0x46 && b[p + 2] == 0x5F, let len = le32(b, p - 4), len > 4, len < 40,
               p + len <= b.count, b[p + len - 1] == 0 {
                let format = String(decoding: b[p..<(p + len - 1)], as: UTF8.self)
                var s = "format=\(format)"
                var o = p + len
                if let nm = le32(b, o + 4) {
                    s += " mips=\(nm)"
                    o += 8
                    if let fl = le32(b, o + 4), let cnt = le32(b, o + 8) {
                        s += String(format: " flags=0x%x count=%d", fl, cnt)
                    }
                }
                return s
            }
            p += 1
        }
        return "no PF_ format found"
    }

    /// PNG file bytes for a decoded texture.
    static func png(_ t: DecodedTexture) -> Data? {
        let data = Data(t.rgba)
        guard let provider = CGDataProvider(data: data as CFData),
              let img = CGImage(width: t.width, height: t.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                bytesPerRow: t.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: false,
                                intent: .defaultIntent) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}
