// App.swift - a small iPhone app to browse an Unreal .pak and unpack folders from it.

import SwiftUI
import UniformTypeIdentifiers

// MARK: folder tree

final class Node: Identifiable {
    let name: String
    var children: [String: Node] = [:]
    var entry: PakEntry?
    var files = 0
    var bytes: UInt64 = 0
    var id: String { name + (entry == nil ? "/" : "") }

    init(name: String) { self.name = name }

    var isFolder: Bool { entry == nil }

    var sortedChildren: [Node] {
        children.values.sorted {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func allFiles() -> [(String, PakEntry)] {
        var out: [(String, PakEntry)] = []
        func walk(_ n: Node, _ prefix: String) {
            for c in n.children.values {
                let p = prefix.isEmpty ? c.name : prefix + "/" + c.name
                if let e = c.entry { out.append((p, e)) } else { walk(c, p) }
            }
        }
        walk(self, "")
        return out
    }
}

func buildTree(_ pak: Pak) -> Node {
    let root = Node(name: "Pak contents")
    for e in pak.entries {
        let parts = pak.fullPath(e).split(separator: "/").map(String.init)
        guard let last = parts.last else { continue }
        var cur = root
        cur.files += 1
        cur.bytes += e.uncompressed
        for p in parts.dropLast() {
            if let n = cur.children[p] {
                cur = n
            } else {
                let n = Node(name: p)
                cur.children[p] = n
                cur = n
            }
            cur.files += 1
            cur.bytes += e.uncompressed
        }
        let leaf = Node(name: last)
        leaf.entry = e
        leaf.files = 1
        leaf.bytes = e.uncompressed
        cur.children[last] = leaf
    }
    return root
}

func sizeText(_ n: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
}

// MARK: model

final class Model: ObservableObject {
    @Published var pak: Pak?
    @Published var root: Node?
    @Published var pakName = ""
    @Published var errorText: String?
    @Published var loading = false
    @Published var convertSounds = true
    @Published var convertFonts = true
    @Published var convertTextures = true
    @Published var organize = true

    // unpacking
    @Published var unpacking = false
    @Published var statusText = ""
    @Published var finishedText: String?
    private var cancelled = false
    private var scopedURL: URL?
    private var folderScope: URL?
    @Published var candidates: [URL] = []

    /// The user picked the folder that holds the pak(s); find them inside it.
    func openFolder(_ folder: URL) {
        if let old = folderScope { old.stopAccessingSecurityScopedResource() }
        folderScope = folder.startAccessingSecurityScopedResource() ? folder : nil
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let paks = files.filter { $0.pathExtension.lowercased() == "pak" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        if paks.isEmpty {
            errorText = "No .pak files were found in that folder."
        } else if paks.count == 1 {
            open(paks[0])
        } else {
            candidates = paks
        }
    }

    func open(_ url: URL) {
        if let old = scopedURL { old.stopAccessingSecurityScopedResource() }
        scopedURL = nil
        if url.startAccessingSecurityScopedResource() { scopedURL = url }
        loading = true
        errorText = nil
        pak = nil
        root = nil
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let p = try Pak(url: url)
                let tree = buildTree(p)
                DispatchQueue.main.async {
                    self.pak = p
                    self.root = tree
                    self.pakName = url.deletingPathExtension().lastPathComponent
                    self.loading = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.errorText = error.localizedDescription
                    self.loading = false
                }
            }
        }
    }

    func cancel() { cancelled = true }

    func unpack(_ node: Node, folderPath: String) {
        guard let pak = pak else { return }
        let convert = convertSounds
        let convertTex = convertTextures
        let convertFont = convertFonts
        let organized = organize
        let name = pakName
        // .uexp files first, so their .uasset partners can be skipped when they turn out to be sounds
        func rank(_ p: String) -> Int {
            let l = p.lowercased()
            return l.hasSuffix(".ufont") ? 0 : (l.hasSuffix(".uexp") ? 1 : 2)
        }
        let files = node.allFiles().sorted { rank($0.0) < rank($1.0) }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let base = docs
        let total = files.reduce(UInt64(0)) { $0 + $1.1.uncompressed }
        cancelled = false
        unpacking = true
        finishedText = nil
        statusText = "Starting..."
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var done = 0
            var converted = 0
            var skipped = 0
            var failed = 0
            var firstError = ""
            var bytes: UInt64 = 0
            var lastUpdate = Date.distantPast
            var soundBases = Set<String>()
            var textureBases = Set<String>()
            var fontBases = Set<String>()
            var unconverted: [(String, Int)] = []
            let byPath = Dictionary(files.map { ($0.0.lowercased(), $0.1) }, uniquingKeysWith: { a, _ in a })

            func tick() {
                if Date().timeIntervalSince(lastUpdate) > 0.5 {
                    lastUpdate = Date()
                    let text = "\(done + converted + skipped + failed) of \(files.count) files, \(sizeText(bytes)) of \(sizeText(total))"
                    DispatchQueue.main.async { self.statusText = text }
                }
            }
            func decodeTex(_ stemRel: String, _ raw: [UInt8]) -> DecodedTexture? {
                var bulk: [UInt8]?
                if let be = byPath[(stemRel + ".ubulk").lowercased()] {
                    var bd = Data()
                    try? pak.extract(be) { bd.append($0) }
                    bulk = [UInt8](bd)
                }
                return TextureExtract.decode(uexp: raw, bulk: bulk)
            }
            func writeData(_ d: Data, to url: URL) throws {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try d.write(to: url, options: .atomic)
            }

            for (rel, e) in files {
                if self.cancelled { break }
                let lower = rel.lowercased()
                let full = folderPath.isEmpty ? rel : folderPath + "/" + rel
                var target = base
                for part in MMLayout.path(for: full, organize: organized, pakName: name).split(separator: "/") {
                    target.appendPathComponent(String(part))
                }

                // Unreal files left over in the sound and texture folders go to MM/raw instead.
                let routed = MMLayout.path(for: full, organize: organized, pakName: name)
                var rawURL = base
                for part in ("MM/raw/" + full).split(separator: "/") { rawURL.appendPathComponent(String(part)) }
                let isLeftover = organized && (routed.hasPrefix("MM/sound/") || routed.hasPrefix("MM/textures/"))
                    && (lower.hasSuffix(".uasset") || lower.hasSuffix(".uexp") || lower.hasSuffix(".ubulk"))

                // A .ufont file is the font itself (plain TrueType). Save it as .ttf or .otf.
                if convertFont && lower.hasSuffix(".ufont") {
                    let stemRel = String(rel.dropLast(6))
                    do {
                        var data = Data()
                        try pak.extract(e) { data.append($0) }
                        if let font = FontExtract.font(in: [UInt8](data)) {
                            let dest = target.deletingPathExtension().appendingPathExtension(font.ext)
                            if let a = try? fm.attributesOfItem(atPath: dest.path), (a[.size] as? Int) == font.data.count {
                                skipped += 1
                            } else {
                                try writeData(Data(font.data), to: dest)
                                converted += 1
                            }
                            fontBases.insert(stemRel)
                        } else {
                            try writeData(data, to: target)
                            done += 1
                        }
                    } catch {
                        failed += 1
                        if firstError.isEmpty { firstError = error.localizedDescription }
                    }
                    bytes += e.uncompressed
                    tick()
                    continue
                }
                // The .uasset and .uexp beside a saved font hold only settings.
                if convertFont && (lower.hasSuffix(".uasset") || lower.hasSuffix(".uexp")),
                   fontBases.contains(String(rel.dropLast(lower.hasSuffix(".uasset") ? 7 : 5))) {
                    bytes += e.uncompressed
                    continue
                }

                // The .uasset next to a converted sound adds nothing.
                if lower.hasSuffix(".uasset") || lower.hasSuffix(".ubulk") {
                    let stem = String(rel.dropLast(lower.hasSuffix(".uasset") ? 7 : 6))
                    if (convert && soundBases.contains(stem)) || (convertTex && textureBases.contains(stem)) || (convertFont && fontBases.contains(stem)) {
                        bytes += e.uncompressed
                        continue
                    }
                }

                // Sounds: keep only the Ogg audio.
                if (convert || convertTex || convertFont) && lower.hasSuffix(".uexp") {
                    let stemRel = String(rel.dropLast(5))
                    let oggTarget = target.deletingPathExtension().appendingPathExtension("ogg")
                    let wavTarget = target.deletingPathExtension().appendingPathExtension("wav")
                    let pngTarget = target.deletingPathExtension().appendingPathExtension("png")
                    let ttfTarget = target.deletingPathExtension().appendingPathExtension("ttf")
                    let otfTarget = target.deletingPathExtension().appendingPathExtension("otf")
                    if convert && (fm.fileExists(atPath: oggTarget.path) || fm.fileExists(atPath: wavTarget.path)) {
                        soundBases.insert(stemRel)
                        skipped += 1
                        bytes += e.uncompressed
                        continue
                    }
                    do {
                        var data = Data()
                        try pak.extract(e) { data.append($0) }
                        let raw = [UInt8](data)
                        if convertTex && fm.fileExists(atPath: pngTarget.path) {
                            textureBases.insert(stemRel)
                            skipped += 1
                        } else if convertFont && (fm.fileExists(atPath: ttfTarget.path) || fm.fileExists(atPath: otfTarget.path)) {
                            fontBases.insert(stemRel)
                            skipped += 1
                        } else if convert, let sound = SoundExtract.audio(in: raw) {
                            try writeData(Data(sound.data), to: sound.ext == "wav" ? wavTarget : oggTarget)
                            soundBases.insert(stemRel)
                            converted += 1
                        } else if convertTex, let tex = decodeTex(stemRel, raw), let png = TextureExtract.png(tex) {
                            try writeData(png, to: pngTarget)
                            textureBases.insert(stemRel)
                            converted += 1
                        } else if convertFont, let font = FontExtract.font(in: raw) {
                            try writeData(Data(font.data), to: font.ext == "otf" ? otfTarget : ttfTarget)
                            fontBases.insert(stemRel)
                            converted += 1
                        } else {
                            try writeData(data, to: isLeftover ? rawURL : target)
                            if isLeftover && raw.count > 2000 {
                                let why = routed.hasPrefix("MM/textures/") ? TextureExtract.describe(uexp: raw) : "no audio found"
                                unconverted.append((full + "  [" + why + "]", raw.count))
                            }
                            done += 1
                        }
                    } catch {
                        failed += 1
                        if firstError.isEmpty { firstError = error.localizedDescription }
                    }
                    bytes += e.uncompressed
                    tick()
                    continue
                }

                if isLeftover { target = rawURL }
                if let attrs = try? fm.attributesOfItem(atPath: target.path),
                   let size = attrs[.size] as? UInt64, size == e.uncompressed {
                    skipped += 1
                    bytes += e.uncompressed
                    continue
                }
                do {
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let part = target.appendingPathExtension("part")
                    fm.createFile(atPath: part.path, contents: nil)
                    let out = try FileHandle(forWritingTo: part)
                    do {
                        try pak.extract(e, to: out) { n in
                            bytes += UInt64(n)
                            tick()
                        }
                        try out.close()
                    } catch {
                        try? out.close()
                        try? fm.removeItem(at: part)
                        throw error
                    }
                    if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                    try fm.moveItem(at: part, to: target)
                    done += 1
                } catch {
                    failed += 1
                    if firstError.isEmpty { firstError = error.localizedDescription }
                }
            }
            if organized && !self.cancelled {
                var report = "This run: converted \(converted) sounds and pictures, \(skipped) were already done.\n"
                report += "Leftover Unreal files from the sound and texture folders are in MM/raw.\n"
                report += "Files over 2 KB that could not be converted (\(unconverted.count)):\n"
                for (path, size) in unconverted.prefix(500) { report += "\(size)\t\(path)\n" }
                try? report.write(to: base.appendingPathComponent("MM/convert-report.txt"), atomically: true, encoding: .utf8)
                let readme = base.appendingPathComponent("MM/media/movies/README.txt")
                try? fm.createDirectory(at: readme.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? MMLayout.moviesReadme.write(to: readme, atomically: true, encoding: .utf8)
            }
            let summary = "Unpacked \(done) files"
                + (converted > 0 ? ", converted \(converted) sounds and pictures" : "")
                + ", skipped \(skipped) already there, \(failed) failed"
                + (self.cancelled ? " (stopped early)" : "")
                + (firstError.isEmpty ? "." : ". First problem: \(firstError)")
                + "\nFiles app > On My iPhone > Pak Tool > " + (organized ? "MM" : self.pakName)
            DispatchQueue.main.async {
                self.unpacking = false
                self.finishedText = summary
            }
        }
    }
}

// MARK: views

struct FolderView: View {
    @ObservedObject var model: Model
    let node: Node
    let path: String

    var body: some View {
        List {
            Section {
                Toggle("Save sounds as playable .ogg files", isOn: $model.convertSounds)
                Toggle("Save textures as .png pictures", isOn: $model.convertTextures)
                Toggle("Save fonts as .ttf or .otf files", isOn: $model.convertFonts)
                Toggle("Sort into MM folders (textures, sound, meshes...)", isOn: $model.organize)
            }
            Section {
                ForEach(node.sortedChildren) { child in
                    if child.isFolder {
                        NavigationLink {
                            FolderView(model: model, node: child,
                                       path: path.isEmpty ? child.name : path + "/" + child.name)
                        } label: {
                            HStack {
                                Image(systemName: "folder")
                                VStack(alignment: .leading) {
                                    Text(child.name)
                                    Text("\(child.files) files, \(sizeText(child.bytes))")
                                        .font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                    } else {
                        HStack {
                            Image(systemName: "doc")
                            Text(child.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(sizeText(child.bytes)).font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
            } footer: {
                Text("\(node.files) files, \(sizeText(node.bytes)) in this folder")
            }
        }
        .navigationTitle(path.isEmpty ? "Pak contents" : node.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Unpack this folder") { model.unpack(node, folderPath: path) }
                    .disabled(model.unpacking)
            }
        }
    }
}

let pakType = UTType(importedAs: "io.github.907470.pak", conformingTo: .data)

struct ContentView: View {
    @StateObject var model = Model()
    @State private var picking = false
    @State private var pickFolder = false

    var body: some View {
        NavigationStack {
            Group {
                if let root = model.root, let pak = model.pak {
                    VStack(spacing: 0) {
                        Text("Pak version \(pak.version), \(root.files) files, \(sizeText(root.bytes))")
                            .font(.caption).foregroundColor(.secondary).padding(6)
                        FolderView(model: model, node: root, path: "")
                    }
                } else if model.loading {
                    ProgressView("Reading the pak index...")
                } else if !model.candidates.isEmpty {
                    List(model.candidates, id: \.self) { u in
                        Button(u.lastPathComponent) {
                            model.candidates = []
                            model.open(u)
                        }
                    }
                } else {
                    VStack(spacing: 16) {
                        Image(systemName: "shippingbox").font(.system(size: 56))
                        Text("Pak Tool").font(.title)
                        Text("Open an Unreal Engine .pak file, browse it and unpack folders into the Files app.")
                            .multilineTextAlignment(.center).foregroundColor(.secondary)
                        if let err = model.errorText {
                            Text(err).foregroundColor(.red).multilineTextAlignment(.center)
                        }
                    }.padding()
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu("Open") {
                        Button("Choose a .pak file") {
                            pickFolder = false
                            picking = true
                        }
                        Button("Choose the folder that holds it") {
                            pickFolder = true
                            picking = true
                        }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .fileImporter(isPresented: $picking,
                      allowedContentTypes: pickFolder ? [.folder] : [.item, .data, pakType]) { result in
            switch result {
            case .success(let url):
                if pickFolder { model.openFolder(url) } else { model.open(url) }
            case .failure(let err):
                model.errorText = err.localizedDescription
            }
        }
        .onOpenURL { url in model.open(url) }
        .sheet(isPresented: .constant(model.unpacking || model.finishedText != nil)) {
            VStack(spacing: 16) {
                if model.unpacking {
                    ProgressView()
                    Text(model.statusText).multilineTextAlignment(.center)
                    Button("Stop") { model.cancel() }
                } else if let text = model.finishedText {
                    Image(systemName: "checkmark.circle").font(.system(size: 44))
                    Text(text).multilineTextAlignment(.center)
                    Button("Done") { model.finishedText = nil }
                }
            }
            .padding()
            .presentationDetents([.medium])
            .interactiveDismissDisabled(true)
        }
    }
}

@main
struct PakToolApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
