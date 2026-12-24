// Layout.swift - where unpacked Manic Miners files go.
//
// The "MM" layout sorts the pak's contents into folders by kind of asset, so a
// remake can find them without knowing Unreal's folder structure:
//
//   MM/textures/...   pictures (Interface, Miners, World, ...), same sub-folders as the pak
//   MM/sound/...      music, voices and sound effects
//   MM/meshes/...     3D models (raw Unreal files for now)
//   MM/materials/...  materials (raw)
//   MM/effects/...    particle effects (raw)
//   MM/animations/... animations (raw)
//   MM/fonts/...      fonts, saved as .ttf or .otf
//   MM/media/movies/  the MP4 cutscenes, named after the original game's AVI files
//   MM/raw/...        everything else, with its original pak path

import Foundation

enum MMLayout {
    /// Top-level pak folders under ManicMiners/Content that get their own MM folder.
    private static let folders: [(String, String)] = [
        ("textures", "textures"),
        ("sounds", "sound"),
        ("meshes", "meshes"),
        ("materials", "materials"),
        ("effects", "effects"),
        ("animations", "animations"),
        ("fonts", "fonts"),
    ]

    /// The path under the output folder for a pak path.
    static func path(for pakPath: String, organize: Bool, pakName: String) -> String {
        if !organize { return pakName + "/" + pakPath }
        let parts = pakPath.split(separator: "/").map(String.init)
        if parts.count >= 4, parts[0] == "ManicMiners", parts[1] == "Content" {
            let top = parts[2].lowercased()
            if top == "textures", parts.count >= 5, parts[3].lowercased() == "fonts" {
                return "MM/fonts/" + parts[4...].joined(separator: "/")
            }
            for (from, to) in folders where top == from {
                return "MM/" + to + "/" + parts[3...].joined(separator: "/")
            }
        }
        return "MM/raw/" + pakPath
    }

    /// Movie names the game looks for, and the Manic Miners video that goes with each.
    static let movies: [(String, String)] = [
        ("INTRO", "intro"), ("BATS", "mbats"),
        ("SLUGS1", "slugs1"), ("SLUGS2", "slugs2"), ("SLUGS3", "slugs3"),
        ("SLIDE", "landslid"), ("WATER", "waterfal"),
        ("ROCK1", "rock1"), ("ROCK2", "rock2"),
        ("OUTRO1", "outro1"), ("OUTRO2", "outro2"),
        ("LAVAJUG1", "lavajug1"), ("LAVAJUG2", "lavajug2"),
        ("LAVACH1", "lavacha1"), ("LAVACH2", "lavacha2"),
    ]

    static var moviesReadme: String {
        var s = "Put the Manic Miners movies in this folder, renamed to the original game's names.\n"
        s += "The game looks for <name>.mp4 first and then the original <name>.avi.\n\n"
        for (mm, original) in movies { s += "\(mm).mp4  ->  \(original).mp4\n" }
        s += "\n(Lego Fan Game Intro Animation_V3.mp4 has no original; keep it as it is.)\n"
        return s
    }
}
