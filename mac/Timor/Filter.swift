/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation

/// Which photos to show. Everything that is set has to match.
struct Filter: Codable, Equatable {
    /// All words have to be found, in any of the places.
    var text = ""
    var place = Place.anywhere
    var stars = 0
    var labels: Set<Int> = []
    var showsRejected = false
    var edited: Bool?, exported: Bool?
    /// Any of the values chosen for a field.
    var values: [Field: Set<String>] = [:]

    enum Place: String, Codable, CaseIterable {
        case anywhere = "Everywhere", name = "File name", title = "Title", text = "Description", tags = "Tags"
    }

    /// What photos can be sorted into groups by.
    enum Field: String, Codable, CaseIterable, CodingKeyRepresentable {
        case date = "Date", camera = "Camera", lens = "Lens", focalLength = "Focal length", aperture = "Aperture"
        case shutter = "Shutter speed", iso = "ISO", orientation = "Orientation", folder = "Folder", town = "Place", imported = "Import"

        static let metadata: [Field] = [.date, .camera, .lens, .focalLength, .aperture, .shutter, .iso, .orientation]
        static let location: [Field] = [.folder, .town, .imported]
    }

    /// Photos that fit nothing the file tells.
    static let unknown = "Not known"

    var isEmpty: Bool { self == Filter() }

    // MARK: matching

    /// Quicker than asking for each photo, because the words are prepared once.
    func matcher(without field: Field? = nil) -> (Photo) -> Bool {
        let words = Self.folded(text).split(separator: " ").map(String.init)
        let values = values.filter { $0.key != field && !$0.value.isEmpty }
        return { photo in
            let marks = photo.marks
            if photo.isHidden || marks.rejected && !showsRejected || marks.stars < stars { return false }
            if !labels.isEmpty, !labels.contains(marks.label.rawValue) { return false }
            if let edited, photo.edited != edited { return false }
            if let exported, photo.exported != exported { return false }
            for (field, chosen) in values where !chosen.contains(field.value(photo)) { return false }
            guard !words.isEmpty else { return true }
            let searched = Self.folded(place.text(photo))
            return words.allSatisfy(searched.contains)
        }
    }

    /// Without capitals and accents.
    static func folded(_ text: String) -> String {
        text.utf8.allSatisfy { $0 < 128 } ? text.lowercased()
            : text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    /// The values that exist, with how many photos would be shown for each.
    /// What is chosen stays in the list, so that it can be taken back.
    func choices(_ field: Field, _ photos: [Photo]) -> [(value: String, count: Int)] {
        let matches = matcher(without: field)
        var counts: [String: Int] = [:], order: [String: Double] = [:]
        for photo in photos where matches(photo) {
            let value = field.value(photo)
            if counts[value] == nil { order[value] = field.order(photo) }
            counts[value, default: 0] += 1
        }
        for value in values[field] ?? [] where counts[value] == nil { counts[value] = 0 }
        return counts.map { ($0.key, $0.value) }.sorted { a, b in
            if (a.value == Self.unknown) != (b.value == Self.unknown) { return b.value == Self.unknown }
            let x = order[a.value] ?? 0, y = order[b.value] ?? 0
            if x != y { return x < y }
            return (field == .town ? field.shown(a.value).localizedStandardCompare(field.shown(b.value))
                    : a.value.localizedStandardCompare(b.value)) == .orderedAscending
        }
    }

    // MARK: in words

    struct Part: Identifiable {
        let id: String, words: String
        let without: Filter
    }

    /// Each thing that is set, and the filter without it. `label` says a color label in words.
    func parts(_ label: (Int) -> String) -> [Part] {
        var parts: [Part] = []
        func add(_ id: String, _ words: String, _ remove: (inout Filter) -> Void) {
            var filter = self
            remove(&filter)
            parts.append(Part(id: id, words: words, without: filter))
        }
        if !text.trimmingCharacters(in: .whitespaces).isEmpty {
            add("text", (place == .anywhere ? "" : place.rawValue + ": ") + "“\(text)”") { $0.text = ""; $0.place = .anywhere }
        }
        if stars > 0 { add("stars", stars == 5 ? "5 stars" : stars == 1 ? "At least 1 star" : "At least \(stars) stars") { $0.stars = 0 } }
        for color in labels.sorted() { add("label\(color)", label(color)) { $0.labels.remove(color) } }
        if let edited { add("edited", edited ? "Edited" : "Not edited") { $0.edited = nil } }
        if let exported { add("exported", exported ? "Exported" : "Not exported") { $0.exported = nil } }
        for field in Field.allCases {
            for value in (values[field] ?? []).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                add(field.rawValue + value, "\(field.rawValue): \(field.shown(value))") {
                    $0.values[field]!.remove(value)
                    if $0.values[field]!.isEmpty { $0.values[field] = nil }
                }
            }
        }
        if showsRejected { add("rejected", "Rejected shown") { $0.showsRejected = false } }
        return parts
    }

    mutating func toggle(_ value: String, _ field: Field) {
        var chosen = values[field] ?? []
        if chosen.remove(value) == nil { chosen.insert(value) }
        values[field] = chosen.isEmpty ? nil : chosen
    }
}

extension Filter.Place {
    fileprivate func text(_ photo: Photo) -> String {
        switch self {
        case .anywhere: "\(photo.name)\n\(photo.marks.version)\n\(photo.title)\n\(photo.text)\n\(photo.marks.tags.joined(separator: "\n"))"
        case .name: photo.name
        case .title: photo.title
        case .text: photo.text
        case .tags: photo.marks.tags.joined(separator: "\n")
        }
    }
}

extension Filter.Field {
    private static let day: DateFormatter = {
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd"
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC") // the camera's own clock
        return format
    }()
    private static let longDay = formatter("UTC", time: .none), moment = formatter(nil, time: .short)

    private static func formatter(_ zone: String?, time: DateFormatter.Style) -> DateFormatter {
        let format = DateFormatter()
        format.dateStyle = .medium
        format.timeStyle = time
        if let zone { format.timeZone = TimeZone(identifier: zone) }
        return format
    }

    /// The group a photo belongs to. Stays the same in all languages, because
    /// smart albums keep it.
    func value(_ p: Photo) -> String {
        func known(_ value: Double, _ text: @autoclosure () -> String) -> String { value > 0 ? text() : Filter.unknown }
        switch self {
        case .date: return p.taken.map(Self.day.string) ?? Filter.unknown
        case .camera: return p.camera.isEmpty ? Filter.unknown : p.camera
        case .lens: return p.lens.isEmpty ? Filter.unknown : p.lens
        case .focalLength: return known(p.focalLength, "\(Int(p.focalLength.rounded())) mm")
        case .aperture: return known(p.aperture, "f/\(Self.short(p.aperture))")
        case .shutter: return known(p.exposure, Self.time(p.exposure))
        case .iso: return known(p.iso, "\(Int(p.iso.rounded()))")
        case .orientation:
            guard p.width > 0, p.height > 0 else { return Filter.unknown }
            if p.width == p.height { return "Square" }
            return (p.width > p.height) == (p.orientation < 5) ? "Landscape" : "Portrait"
        case .folder: return p.folder
        case .town: return p.place.isEmpty ? Filter.unknown : p.place
        case .imported: return "\(Int(p.imported.timeIntervalSince1970))"
        }
    }

    fileprivate func order(_ p: Photo) -> Double {
        switch self {
        case .date: -(p.taken?.timeIntervalSince1970 ?? 0) // the newest first
        case .focalLength: p.focalLength.rounded()
        case .aperture: p.aperture
        case .shutter: p.exposure
        case .iso: p.iso
        case .imported: -p.imported.timeIntervalSince1970
        default: 0
        }
    }

    func shown(_ value: String) -> String {
        switch self {
        case .date: Self.day.date(from: value).map(Self.longDay.string) ?? value
        case .imported: Double(value).map { Self.moment.string(from: Date(timeIntervalSince1970: $0)) } ?? value
        case .folder: (value as NSString).lastPathComponent
        case .town: Self.town(value)
        default: value
        }
    }

    /// "NO//Bergen" is "Bergen, Norway", and "US/Ohio/Dayton" is "Dayton, Ohio, United States". A town can have a slash in its name.
    private static func town(_ value: String) -> String {
        let parts = value.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return value }
        let country = Locale(identifier: "en_US").localizedString(forRegionCode: parts[0]) ?? parts[0]
        return [parts[2], parts[1], country].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    static func short(_ v: Double) -> String {
        let tenths = (v * 10).rounded() / 10
        return tenths == tenths.rounded() ? "\(Int(tenths))" : "\(tenths)"
    }

    static func time(_ seconds: Double) -> String {
        seconds < 0.3 ? "1/\(Int((1 / seconds).rounded())) s" : "\(short(seconds)) s"
    }
}

/// A set of filters with a name. They are kept in a file, which is replaced as
/// a whole, so that it is never half written.
struct SmartAlbums {
    private(set) var filters: [String: Filter] = [:]
    var names: [String] { filters.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    private var file: URL?

    init() {}

    init(_ file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([String: Filter].self, from: data) {
            filters = saved
        }
    }

    subscript(name: String) -> Filter? { filters[name] }
    func name(of filter: Filter) -> String? { names.first { filters[$0] == filter } }

    /// Returns whether it is on the disk. nil takes the album away.
    mutating func set(_ name: String, _ filter: Filter?) -> Bool {
        filters[name] = filter
        guard let file, let data = try? JSONEncoder().encode(filters) else { return false }
        return (try? data.write(to: file, options: .atomic)) != nil
    }
}
