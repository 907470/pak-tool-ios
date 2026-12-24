// Self-test: runs Pak.swift against the sample paks of the `repak` project and
// compares every extracted file with the original.
//   selftest <dir with the original files> <pak> [<pak> ...]
import Foundation

// Sound extraction on a synthetic cooked SoundWave: junk, bulk header, Ogg data, trailer.
func le32(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8((v >> 8) & 255), UInt8((v >> 16) & 255), UInt8((v >> 24) & 255)] }
let fakeOgg: [UInt8] = Array("OggS".utf8) + [UInt8](repeating: 7, count: 996)
var fakeUexp: [UInt8] = [UInt8](repeating: 1, count: 130)
fakeUexp += le32(0x48) + le32(fakeOgg.count) + le32(fakeOgg.count) + le32(0x399) + le32(0)
fakeUexp += fakeOgg + [UInt8](repeating: 2, count: 20)
if SoundExtract.ogg(in: fakeUexp) == fakeOgg && SoundExtract.ogg(in: [UInt8](repeating: 9, count: 500)) == nil {
    print("PASS sound extraction")
} else {
    print("FAIL sound extraction")
    exit(1)
}

// Audio found by walking Ogg pages, with a header that lies about the size, and plain WAV.
func page(_ type: UInt8, _ body: [UInt8]) -> [UInt8] {
    var p: [UInt8] = Array("OggS".utf8) + [0, type] + [UInt8](repeating: 0, count: 8)
    p += [1, 2, 3, 4, 0, 0, 0, 0, 0, 0, 0, 0, 1, UInt8(body.count)]
    return p + body
}
let pages: [UInt8] = page(2, [UInt8](repeating: 5, count: 40)) + page(4, [UInt8](repeating: 6, count: 30))
var odd: [UInt8] = [UInt8](repeating: 1, count: 100) + le32(7) + le32(9) + le32(3) + pages + [UInt8](repeating: 2, count: 12)
if let a = SoundExtract.audio(in: odd), a.ext == "ogg", a.data == pages {
    print("PASS audio by pages")
} else {
    print("FAIL audio by pages")
    exit(1)
}
odd = [UInt8](repeating: 1, count: 50) + Array("RIFF".utf8) + le32(8) + Array("WAVE".utf8) + [1, 2, 3, 4] + [UInt8](repeating: 9, count: 9)
if let a = SoundExtract.audio(in: odd), a.ext == "wav", a.data.count == 16 {
    print("PASS audio wav")
} else {
    print("FAIL audio wav")
    exit(1)
}

// Texture decoding on a synthetic 8x8 DXT5 texture (solid red, opaque), one inline mip.
var tex: [UInt8] = [UInt8](repeating: 1, count: 20)
tex += le32(8) + le32(8) + le32(1) + le32(8) + Array("PF_DXT5".utf8) + [0]
tex += le32(0) + le32(1)                       // FirstMip, NumMips
tex += le32(1) + le32(0x48) + le32(64) + le32(64) + le32(0) + le32(0)
var block: [UInt8] = [255, 0, 0, 0, 0, 0, 0, 0, 0x00, 0xF8, 0, 0, 0, 0, 0, 0]
for _ in 0..<4 { tex += block }
tex += le32(8) + le32(8) + le32(1)
block = []
// BC5: one block with red 255 / green 0 everywhere decodes to red 255, green 0.
var bc5blk: [UInt8] = [255, 0, 0, 0, 0, 0, 0, 0, 0, 255, 0, 0, 0, 0, 0, 0]
if let px = TextureExtract.pixels(format: "PF_BC5", data: bc5blk, w: 4, h: 4), px[0] == 255, px[1] == 0, px[3] == 255 {
    print("PASS bc5")
} else {
    print("FAIL bc5")
    exit(1)
}
bc5blk = []
if let t = TextureExtract.decode(uexp: tex, bulk: nil), t.width == 8, t.height == 8,
   t.rgba[0] == 255, t.rgba[1] == 0, t.rgba[2] == 0, t.rgba[3] == 255, TextureExtract.png(t) != nil {
    print("PASS texture decode")
} else {
    print("FAIL texture decode")
    exit(1)
}

// Fonts: a minimal sfnt (two tables) buried in a fake .uexp.
func be32(_ v: Int) -> [UInt8] { return [UInt8((v >> 24) & 255), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)] }
let headData = [UInt8](repeating: 7, count: 54)
let cmapData = [UInt8](repeating: 8, count: 10)
var sfnt: [UInt8] = [0, 1, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0]
let dirEnd = 12 + 16 * 4
let tabs: [(String, [UInt8])] = [("OS/2", [1, 2, 3, 4]), ("cmap", cmapData), ("glyf", [5, 5, 5, 5]), ("head", headData)]
var off = dirEnd
var body: [UInt8] = []
for (tag, d) in tabs {
    sfnt += Array(tag.utf8) + be32(0) + be32(off) + be32(d.count)
    var padded = d
    while padded.count % 4 != 0 { padded.append(0) }
    body += padded
    off += padded.count
}
sfnt += body
let fakeFont = [UInt8](repeating: 3, count: 40) + sfnt + [UInt8](repeating: 4, count: 20)
if let f = FontExtract.font(in: fakeFont), f.ext == "ttf", f.data == sfnt,
   FontExtract.font(in: [UInt8](repeating: 0, count: 300)) == nil {
    print("PASS font")
} else {
    print("FAIL font")
    exit(1)
}

// MM layout routing.
let layoutCases: [(String, String)] = [
    ("ManicMiners/Content/Textures/Interface/Buttons/Go.uasset", "MM/textures/Interface/Buttons/Go.uasset"),
    ("ManicMiners/Content/Sounds/Music/LRR-Master/A.uexp", "MM/sound/Music/LRR-Master/A.uexp"),
    ("ManicMiners/Content/Meshes/Miners/Chief.uasset", "MM/meshes/Miners/Chief.uasset"),
    ("ManicMiners/Content/Fonts/Roboto.uexp", "MM/fonts/Roboto.uexp"),
    ("ManicMiners/Content/Textures/Fonts/Courier.ufont", "MM/fonts/Courier.ufont"),
    ("Engine/Config/Base.ini", "MM/raw/Engine/Config/Base.ini"),
    ("ManicMiners/Content/Classes/Foo.uasset", "MM/raw/ManicMiners/Content/Classes/Foo.uasset"),
]
for (input, expected) in layoutCases where MMLayout.path(for: input, organize: true, pakName: "X") != expected {
    print("FAIL layout", input)
    exit(1)
}
if MMLayout.path(for: "A/b.txt", organize: false, pakName: "X") != "X/A/b.txt" {
    print("FAIL layout (off)")
    exit(1)
}
print("PASS layout")

let args = CommandLine.arguments
if args.count < 3 {
    print("usage: selftest <expected-files-dir> <pak>...")
    exit(2)
}
let fm = FileManager.default
let rootDir = URL(fileURLWithPath: args[1])
var expected: [String: Data] = [:]
if let en = fm.enumerator(at: rootDir, includingPropertiesForKeys: [.isRegularFileKey]) {
    for case let u as URL in en {
        if (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            let rel = String(u.path.dropFirst(rootDir.path.count + 1))
            expected["mount/point/root/" + rel] = try Data(contentsOf: u)
        }
    }
}
print("expecting \(expected.count) files per pak")
var failures = 0
var passed = 0
let tmp = fm.temporaryDirectory.appendingPathComponent("pak-selftest-\(getpid())")
try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)

for path in args.dropFirst(2) {
    let name = URL(fileURLWithPath: path).lastPathComponent
    let encryptedIndex = name.contains("encryptindex")
    let encryptedData = name.contains("_encrypt") && !encryptedIndex
    var ok = true
    var why = ""
    do {
        let pak = try Pak(url: URL(fileURLWithPath: path))
        if encryptedIndex {
            ok = false
            why = "opened a pak with an encrypted index"
        } else {
            var seen = Set<String>()
            for e in pak.entries {
                let full = pak.fullPath(e)
                seen.insert(full)
                let t = tmp.appendingPathComponent("out.bin")
                fm.createFile(atPath: t.path, contents: nil)
                let h = try FileHandle(forWritingTo: t)
                do {
                    try pak.extract(e, to: h)
                    try h.close()
                    if encryptedData {
                        ok = false
                        why = "extracted encrypted data without error"
                        break
                    }
                    let got = try Data(contentsOf: t)
                    if got != expected[full] {
                        ok = false
                        why = "content differs: \(full)"
                    }
                } catch {
                    try? h.close()
                    if !encryptedData {
                        ok = false
                        why = "\(full): \(error.localizedDescription)"
                    }
                }
            }
            if ok && seen != Set(expected.keys) {
                ok = false
                why = "file list differs: \(seen.sorted())"
            }
        }
    } catch {
        if !encryptedIndex {
            ok = false
            why = "open failed: \(error.localizedDescription)"
        }
    }
    if ok { passed += 1 } else { failures += 1 }
    print((ok ? "PASS " : "FAIL ") + name + (ok ? "" : "  " + why))
}
print("passed \(passed), failed \(failures)")
exit(failures == 0 ? 0 : 1)
