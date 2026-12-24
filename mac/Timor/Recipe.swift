/*
    Timor: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation

/// How photos are delivered: what kind of file, how large, and where to.
struct Recipe: Codable, Equatable, Identifiable {
    enum Purpose: String, Codable, CaseIterable { case web, print, full, own }
    enum FileType: String, Codable, CaseIterable { case jpeg, tiff, png, avif, heif, jpegxl }
    enum Size: String, Codable, CaseIterable { case full, longEdge, shortEdge, within, percent }
    enum Space: String, Codable, CaseIterable { case automatic, srgb, displayP3, adobeRGB, proPhoto }
    enum Metadata: String, Codable, CaseIterable { case all, copyright, none }
    /// What to do if there is a file with this name already.
    enum Existing: String, Codable, CaseIterable { case keepBoth, replace, skip }

    var id = UUID()
    var name = "New recipe"
    /// Whether the next batch uses it.
    var isOn = false
    var purpose = Purpose.own

    var type = FileType.jpeg
    /// For each color. Only what the type has, see FileType.depths.
    var bits = 8
    var quality = 90
    var size = Size.full
    var edge = 2048, width = 1080, height = 1350, percent = 50
    var enlarges = false
    var space = Space.automatic

    /// nil if a photo's file keeps its name.
    var pattern: NamePattern?
    var job = ""
    /// Where the folders go; nil is Recipe.usualFolder.
    var folder: String?
    /// A folder with the name of the photo's own, and one in it for this recipe.
    var hasShootFolder = true
    var subfolder = ""
    var existing = Existing.keepBoth

    var metadata = Metadata.all
    var hasLocation = false
    /// In place of what the photo says; empty for that.
    var copyright = ""

    // MARK: what a purpose means

    /// Values that make sense for it. Everything can still be changed.
    mutating func fill(for new: Purpose) {
        purpose = new
        switch new {
        case .web:
            (type, bits, quality, size, edge, enlarges, space) = (.jpeg, 8, 85, .longEdge, 2048, false, .automatic)
            (metadata, hasLocation) = (.copyright, false)
        case .print:
            (type, bits, quality, size, space) = (.jpeg, 8, 97, .full, .automatic)
            (metadata, hasLocation) = (.all, false)
        case .full:
            (type, bits, size, space) = (.tiff, 16, .full, .automatic)
            (metadata, hasLocation) = (.all, true)
        case .own: break
        }
    }

    /// Never automatic.
    var realSpace: Space {
        guard space == .automatic else { return space }
        return switch purpose {
        case .web, .own: .srgb
        case .print: .adobeRGB
        case .full: bits > 8 ? .proPhoto : .adobeRGB // 8 bits are too few for ProPhoto
        }
    }

    mutating func use(_ new: FileType) {
        type = new
        if !new.depths.contains(bits) { bits = new.depths[0] }
    }

    static let usual: [Recipe] = {
        var full = Recipe(name: "Full quality", isOn: true, subfolder: "Full"), web = Recipe(name: "Web", isOn: true, subfolder: "Web")
        full.fill(for: .full)
        web.fill(for: .web)
        return [full, web]
    }()

    // MARK: names

    static var usualFolder: String { NSHomeDirectory() + "/Pictures/Timor Exports" }

    /// Where a photo from this folder goes.
    func place(for photoFolder: String) -> String {
        var parts = [folder ?? Self.usualFolder]
        if hasShootFolder { parts.append(Self.allowed((photoFolder as NSString).lastPathComponent, else: "Photos")) }
        parts += subfolder.split(separator: "/").map { Self.allowed(String($0), else: "") }.filter { !$0.isEmpty }
        return parts.joined(separator: "/")
    }
    private static func allowed(_ name: String, else other: String) -> String {
        let name = NamePattern.allowed(name).0
        return name.isEmpty ? other : name
    }

    /// The names of these photos' files, without endings. No two files get the same one, as
    /// a raw file and its JPEG might, or two recipes with the same folder. `taken` are names
    /// that wait in the queue.
    func names(for photos: [Photo], taken: inout Set<String>) -> [String] {
        photos.enumerated().map { k, photo in
            var stem = RenameSource.stem(photo.name)
            if let pattern {
                let made = pattern.name(NameFacts(photo), job: job, index: k, count: photos.count).stem
                if !made.isEmpty { stem = made }
            }
            let folder = place(for: photo.folder)
            var name = stem, number = 2
            while !taken.insert(key(folder, name)).inserted { name = "\(stem) \(number)"; number += 1 }
            return name
        }
    }
    func key(_ folder: String, _ name: String) -> String { RenameSource.key("\(folder)/\(name).\(type.ending)") }

    // MARK: in words

    /// "TIFF, full size, 16 bits"
    var summary: String {
        var parts = [type.title]
        switch size {
        case .full: parts.append("full size")
        case .longEdge: parts.append("\(edge.formatted(.number.grouping(.never))) pixels on the long edge")
        case .shortEdge: parts.append("\(edge.formatted(.number.grouping(.never))) pixels on the short edge")
        case .within: parts.append("fits into \(width) × \(height)")
        case .percent: parts.append("\(percent)% of the size")
        }
        if bits > 8 { parts.append("\(bits) bits") }
        parts.append(realSpace.title)
        return parts.joined(separator: ", ")
    }

    /// A folder as a person would write it.
    static func shown(_ folder: String) -> String { (folder as NSString).abbreviatingWithTildeInPath }
}

extension Recipe.Purpose {
    var title: String {
        switch self {
        case .web: "Web"
        case .print: "Print"
        case .full: "Full quality"
        case .own: "Your own"
        }
    }
}

extension Recipe.FileType {
    var title: String {
        switch self {
        case .jpeg: "JPEG"
        case .tiff: "TIFF"
        case .png: "PNG"
        case .avif: "AVIF"
        case .heif: "HEIF"
        case .jpegxl: "JPEG XL"
        }
    }

    var words: String {
        switch self {
        case .jpeg: "Opens everywhere. Small files."
        case .tiff: "Loses nothing. Large files, for more editing or for a print shop."
        case .png: "Loses nothing. Large files that also open in browsers."
        case .avif: "Smaller than JPEG at the same quality. Opens in newer programs and browsers."
        case .heif: "Smaller than JPEG at the same quality. Best for Apple devices."
        case .jpegxl: "Smaller than JPEG at the same quality. Few programs open it yet."
        }
    }

    var ending: String {
        switch self {
        case .jpeg: "jpg"
        case .tiff: "tif"
        case .png: "png"
        case .avif: "avif"
        case .heif: "heic"
        case .jpegxl: "jxl"
        }
    }

    /// The best one first.
    var depths: [Int] {
        switch self {
        case .jpeg: [8]
        case .tiff, .png, .jpegxl: [16, 8]
        case .avif, .heif: [10, 8]
        }
    }
    var hasQuality: Bool { self != .tiff && self != .png }
}

extension Recipe.Size {
    var title: String {
        switch self {
        case .full: "Full size"
        case .longEdge: "Long edge"
        case .shortEdge: "Short edge"
        case .within: "Width and height"
        case .percent: "Percent"
        }
    }
}

extension Recipe.Space {
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .srgb: "sRGB"
        case .displayP3: "Display P3"
        case .adobeRGB: "Adobe RGB"
        case .proPhoto: "ProPhoto RGB"
        }
    }
}

extension Recipe.Metadata {
    var title: String {
        switch self {
        case .all: "All"
        case .copyright: "Copyright only"
        case .none: "None"
        }
    }
}

extension Recipe.Existing {
    var title: String {
        switch self {
        case .keepBoth: "Keep both"
        case .replace: "Replace it"
        case .skip: "Skip the photo"
        }
    }
}

extension Recipe {
    /// Recipes and jobs from an older version of the app do not have everything.
    init(from decoder: Swift.Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func take<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws { value = try values.decodeIfPresent(T.self, forKey: key) ?? value }
        self.init()
        try take(.id, &id); try take(.name, &name); try take(.isOn, &isOn); try take(.purpose, &purpose)
        try take(.type, &type); try take(.bits, &bits); try take(.quality, &quality); try take(.size, &size)
        try take(.edge, &edge); try take(.width, &width); try take(.height, &height); try take(.percent, &percent)
        try take(.enlarges, &enlarges); try take(.space, &space)
        pattern = try values.decodeIfPresent(NamePattern.self, forKey: .pattern)
        try take(.job, &job)
        folder = try values.decodeIfPresent(String.self, forKey: .folder)
        try take(.hasShootFolder, &hasShootFolder); try take(.subfolder, &subfolder); try take(.existing, &existing)
        try take(.metadata, &metadata); try take(.hasLocation, &hasLocation); try take(.copyright, &copyright)
    }
}

/// The recipes, in the order that they are shown in. They are kept in a file, which is
/// replaced as a whole.
struct Recipes {
    private struct Saved: Codable {
        /// Which usual recipes the file has been given.
        var edition = Recipes.edition
        var recipes: [Recipe]
    }
    private static let edition = 1

    var all = Recipe.usual
    private var file: URL?

    init() {}

    init(_ file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) { all = saved.recipes }
    }

    subscript(id: UUID) -> Recipe? { all.first { $0.id == id } }

    /// Returns whether they are on the disk.
    func save() -> Bool {
        guard let file, let data = try? JSONEncoder().encode(Saved(recipes: all)) else { return false }
        return (try? data.write(to: file, options: .atomic)) != nil
    }
}
