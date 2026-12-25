/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation

/// How photos are delivered: what kind of file, how large, and where to.
struct Recipe: Codable, Equatable, Identifiable {
    enum Purpose: String, Codable, CaseIterable { case web, print, full, hdr, own }
    enum FileType: String, Codable, CaseIterable { case jpeg, tiff, png, avif, heif, jpegxl }
    enum Size: String, Codable, CaseIterable { case full, longEdge, shortEdge, within, percent }
    enum Space: String, Codable, CaseIterable { case automatic, srgb, displayP3, adobeRGB, proPhoto, hdr }
    enum Border: String, Codable, CaseIterable { case none, even, shape }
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

    var border = Border.none
    /// Of the photo's short edge, in percent.
    var borderWidth = 3
    /// How wide and how high, as 4 and 5.
    var shapeWidth = 4, shapeHeight = 5
    /// Whether wide photos get the shape lying down, and tall ones standing up.
    var turnsShape = false
    /// sRGB, as 0xffffff.
    var borderColor = 0xffffff
    /// A copy of one of Recipes.watermarks, so that a job keeps what it was added with.
    var watermark: Watermark?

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
        case .hdr:
            (type, bits, quality, size, space) = (.avif, 10, 90, .full, .automatic)
            (metadata, hasLocation) = (.all, false)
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
        case .hdr: type.holdsHDR ? .hdr : .displayP3
        }
    }

    mutating func use(_ new: FileType) {
        type = new
        if !new.holdsHDR, space == .hdr { space = .automatic }
        if !new.depths.contains(bits) || realSpace == .hdr { bits = new.depths[0] }
    }
    mutating func use(_ new: Space) {
        space = new
        if realSpace == .hdr { bits = type.depths[0] } // 8 are too few
    }

    static let usual: [Recipe] = {
        var full = Recipe(name: "Full quality", isOn: true, subfolder: "Full"), web = Recipe(name: "Web with border", isOn: true, subfolder: "Web")
        var social = Recipe(name: "Portrait feed 4:5", subfolder: "Social"), hdr = Recipe(name: "HDR", subfolder: "HDR")
        full.fill(for: .full)
        web.fill(for: .web)
        web.border = .even
        social.fill(for: .web)
        (social.size, social.width, social.height) = (.within, 1080, 1350)
        (social.border, social.borderWidth) = (.shape, 0)
        hdr.fill(for: .hdr)
        return [full, web, social, hdr]
    }()

    // MARK: names

    static var usualFolder: String { NSHomeDirectory() + "/Pictures/Metus Obscura Exports" }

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

    /// What the name of a version's file ends with, always: a later export of another version
    /// could replace the file otherwise. The first version has no number.
    static func ending(for photo: Photo) -> String {
        let name = NamePattern.allowed(photo.marks.version).0
        return !name.isEmpty ? " " + name : photo.version > 0 ? " version \(photo.version + 1)" : ""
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
            stem += Self.ending(for: photo)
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
        parts.append(realSpace == .hdr ? "HDR" : realSpace.title)
        switch border {
        case .none: break
        case .even: if borderWidth > 0 { parts.append("\(colorName) border") }
        case .shape: parts.append("\(shapeWidth):\(shapeHeight) on \(colorName)")
        }
        if let watermark { parts.append("“\(watermark.name)” on it") }
        return parts.joined(separator: ", ")
    }

    /// White, black and the grays between them have names; the others are a color.
    static let borderColors: [(name: String, color: Int)] = [("White", 0xffffff), ("Light gray", 0xd9d9d9), ("Dark gray", 0x3a3a3a), ("Black", 0x000000)]
    private var colorName: String { Self.borderColors.first { $0.color == borderColor }?.name.lowercased() ?? "colored" }
    static let shapes = [(1, 1), (4, 5), (3, 4), (2, 3), (9, 16), (16, 9)]

    /// A folder as a person would write it.
    static func shown(_ folder: String) -> String { (folder as NSString).abbreviatingWithTildeInPath }
}

extension Recipe.Purpose {
    var title: String {
        switch self {
        case .web: "Web"
        case .print: "Print"
        case .full: "Full quality"
        case .hdr: "HDR"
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
    /// Highlights that are brighter than white.
    var holdsHDR: Bool { self == .avif || self == .heif || self == .jpegxl }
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
        case .hdr: "HDR (Rec. 2020 PQ)"
        }
    }
}

extension Recipe.Border {
    var title: String {
        switch self {
        case .none: "None"
        case .even: "Even"
        case .shape: "Fit to a shape"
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
        try take(.border, &border); try take(.borderWidth, &borderWidth); try take(.shapeWidth, &shapeWidth); try take(.shapeHeight, &shapeHeight)
        try take(.turnsShape, &turnsShape); try take(.borderColor, &borderColor)
        watermark = try values.decodeIfPresent(Watermark.self, forKey: .watermark)
        pattern = try values.decodeIfPresent(NamePattern.self, forKey: .pattern)
        try take(.job, &job)
        folder = try values.decodeIfPresent(String.self, forKey: .folder)
        try take(.hasShootFolder, &hasShootFolder); try take(.subfolder, &subfolder); try take(.existing, &existing)
        try take(.metadata, &metadata); try take(.hasLocation, &hasLocation); try take(.copyright, &copyright)
    }
}

/// The recipes, in the order that they are shown in, and the watermarks. They are kept in a
/// file, which is replaced as a whole.
struct Recipes {
    private struct Saved: Codable {
        /// Which usual recipes the file has been given.
        var edition = Recipes.edition
        var recipes: [Recipe]
        var watermarks: [Watermark]?
    }
    private static let edition = 2

    var all = Recipe.usual
    private(set) var watermarks: [Watermark] = []
    private var file: URL?

    init() {}

    init(_ file: URL) {
        self.file = file
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        all = saved.recipes
        watermarks = saved.watermarks ?? []
        // the first edition had no borders and no HDR
        if saved.edition < 2 {
            all += Recipe.usual.filter { new in new.name != "Full quality" && !all.contains { $0.name == new.name } }.map { var new = $0; new.isOn = false; return new }
        }
    }

    subscript(id: UUID) -> Recipe? { all.first { $0.id == id } }

    /// Adds it, or changes it here and in the recipes that use it.
    mutating func set(_ mark: Watermark) {
        if let k = watermarks.firstIndex(where: { $0.id == mark.id }) { watermarks[k] = mark } else { watermarks.append(mark) }
        for k in all.indices where all[k].watermark?.id == mark.id { all[k].watermark = mark }
    }
    mutating func remove(_ mark: Watermark) {
        watermarks.removeAll { $0.id == mark.id }
        for k in all.indices where all[k].watermark?.id == mark.id { all[k].watermark = nil }
    }

    /// Returns whether they are on the disk.
    func save() -> Bool {
        guard let file, let data = try? JSONEncoder().encode(Saved(recipes: all, watermarks: watermarks)) else { return false }
        return (try? data.write(to: file, options: .atomic)) != nil
    }
}
