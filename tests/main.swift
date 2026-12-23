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
