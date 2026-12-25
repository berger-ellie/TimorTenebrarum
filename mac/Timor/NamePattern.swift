/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation

/// What a name can be made of. The same for renaming, import and export.
struct NameFacts {
    var taken: Date?
    var maker = "", camera = "", lens = ""
    /// The first name the file had, with or without its ending.
    var original = ""
    var stars = 0
}

/// How files are named: blocks, with text around and between them.
struct NamePattern: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case date, time, camera, lens, original, sequence, job, stars
    }

    struct Block: Codable, Equatable {
        var kind: Kind
        var format: Format
        /// Only for the sequence number.
        var start = 1

        init(_ kind: Kind, _ format: Format? = nil, start: Int = 1) {
            self.kind = kind
            self.format = format ?? kind.formats[0]
            self.start = start
        }
    }

    enum Format: String, Codable {
        case dashes, plain, words, short, month, year      // date; the first two also for the time
        case minutes                                       // time
        case full, model, joined                           // camera, lens, job; joined has no spaces
        case whole, number                                 // original name; number also for the stars
        case digits1, digits2, digits3, digits4, digits5, digits6
        case spoken                                        // stars
    }

    private(set) var blocks: [Block] = []
    /// One more than there are blocks: before the first, between them, after the last.
    private(set) var texts: [String] = [""]

    /// 2026-12-23_Harbor_001
    static let usual = NamePattern([Block(.date), Block(.job), Block(.sequence)], ["", "_", "_", ""])
    /// 2026-12-23_Harbor
    static let usualFolder = NamePattern([Block(.date), Block(.job)], ["", "_", ""])

    init(_ blocks: [Block], _ texts: [String]) {
        self.blocks = blocks
        self.texts = Array((texts + Array(repeating: "", count: blocks.count + 1)).prefix(blocks.count + 1))
    }

    init(from decoder: Swift.Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try values.decode([Block].self, forKey: .blocks), try values.decode([String].self, forKey: .texts))
    }

    // MARK: changing it

    func has(_ kind: Kind) -> Bool { blocks.contains { $0.kind == kind } }

    subscript(kind: Kind) -> Block? {
        get { blocks.first { $0.kind == kind } }
        set { if let newValue, let at = blocks.firstIndex(where: { $0.kind == kind }) { blocks[at] = newValue } }
    }

    mutating func setText(_ text: String, at place: Int) {
        if texts.indices.contains(place) { texts[place] = text }
    }

    /// At the end, with an underscore before it unless there is a text already.
    mutating func add(_ kind: Kind) {
        guard !has(kind) else { return }
        if !blocks.isEmpty, texts[blocks.count].isEmpty { texts[blocks.count] = "_" }
        blocks.append(Block(kind))
        texts.append("")
    }

    /// The text after it goes too, or the one before it if it is the last.
    mutating func remove(_ kind: Kind) {
        guard let at = blocks.firstIndex(where: { $0.kind == kind }) else { return }
        blocks.remove(at: at)
        let before = texts[at], after = texts[at + 1]
        texts[at] = at == blocks.count ? (at == 0 ? before + after : after) : before
        texts.remove(at: at + 1)
    }

    /// To another place in the row. The texts stay where they are.
    mutating func move(_ kind: Kind, to place: Int) {
        guard let at = blocks.firstIndex(where: { $0.kind == kind }) else { return }
        let block = blocks.remove(at: at)
        blocks.insert(block, at: min(max(place, 0), blocks.count))
    }

    // MARK: making names

    struct Name {
        /// Without an ending.
        var stem: String
        /// Blocks that the photo has no value for.
        var missing: Set<Kind>
        /// What file names cannot have, and what became a dash because of it.
        var replaced: Set<Character>
    }

    /// The name number `index` of `count`, counted from 0.
    func name(_ facts: NameFacts, job: String, index: Int, count: Int) -> Name {
        if has(.job), Kind.job.value(facts, job: job, .full) == nil { // as if the block was not there
            var rest = self
            rest.remove(.job)
            var name = rest.name(facts, job: job, index: index, count: count)
            name.missing.insert(.job)
            return name
        }
        var missing: Set<Kind> = [], result = texts[0]
        for (k, block) in blocks.enumerated() {
            if block.kind == .sequence {
                result += Self.number(block.start + index, digits: digits(count))
            } else if let value = block.kind.value(facts, job: job, block.format) {
                result += value
            } else {
                missing.insert(block.kind)
                result += block.kind.substitute
            }
            result += texts[k + 1]
        }
        let (stem, replaced) = Self.allowed(result)
        return Name(stem: stem, missing: missing, replaced: replaced)
    }

    /// As many as were chosen, or more if the last number needs them: then the
    /// names still sort in order.
    func digits(_ count: Int) -> Int {
        guard let block = self[.sequence] else { return 0 }
        return max(block.format.digits, "\(block.start + max(count, 1) - 1)".count)
    }

    static func number(_ value: Int, digits: Int) -> String {
        let text = String(value)
        return String(repeating: "0", count: max(0, digits - text.count)) + text
    }

    /// Only what macOS, Windows and common servers accept in a file name.
    static func allowed(_ text: String) -> (String, Set<Character>) {
        var (result, replaced) = withoutSigns(text)
        // a dot in front hides a file; Windows drops spaces and dots at the end
        while let first = result.first, first == "." || first.isWhitespace { result.removeFirst() }
        while let last = result.last, last == "." || last.isWhitespace { result.removeLast() }
        // names that Windows keeps for devices, also with an ending
        if let head = result.split(separator: ".", omittingEmptySubsequences: false).first, devices.contains(head.uppercased()) { result = "_" + result }
        return (result, replaced)
    }

    private static func withoutSigns(_ text: String) -> (String, Set<Character>) {
        var result = "", replaced: Set<Character> = []
        for character in text.precomposedStringWithCanonicalMapping {
            if notAllowed.contains(character) || character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
                replaced.insert(character)
                result.append("-")
            } else {
                result.append(character)
            }
        }
        return (result, replaced)
    }

    private static let notAllowed = Set("/\\:*?\"<>|#%")
    private static let devices = Set(["CON", "PRN", "AUX", "NUL"] + (1...9).flatMap { ["COM\($0)", "LPT\($0)"] })
}

// MARK: for several photos

extension NamePattern {
    /// Substitutes, replaced characters and longer numbers, in words. `missing` says how many
    /// photos have no value for a block.
    func notes(missing: [Kind: Int], replaced: Set<Character>, count: Int) -> [String] {
        var notes: [String] = []
        for kind in Kind.allCases {
            guard let n = missing[kind] else { continue }
            let who = n == 1 ? "1 photo doesn’t" : "\(n.formatted()) photos don’t"
            switch kind {
            case .job: notes.append("There is no job name yet, so it is left out.")
            case .date, .time: notes.append("\(who) say when \(n == 1 ? "it was" : "they were") taken. “\(kind.substitute)” is used instead.")
            default: notes.append("\(who) name the \(kind == .lens ? "lens" : "camera"). “\(kind.substitute)” is used instead.")
            }
        }
        if !replaced.isEmpty {
            let list = replaced.sorted().map { $0.unicodeScalars.allSatisfy { $0.value < 32 } ? "line breaks" : "“\($0)”" }
            notes.append("File names can’t have \(list.formatted(.list(type: .or).locale(Locale(identifier: "en_US")))). There is a dash instead.")
        }
        if let block = self[.sequence], digits(count) > block.format.digits {
            notes.append("The numbers have \(digits(count)) digits, so that all names sort in order.")
        }
        return notes
    }

    /// The highest number among these names without endings, as far as this pattern can have
    /// made them, with cameras and lenses like these. nil if there is none.
    func highest(in names: [String], like facts: [NameFacts], job: String) -> Int? {
        guard has(.sequence), !has(.original), !names.isEmpty else { return nil }
        var pattern = self
        if Kind.job.value(NameFacts(), job: job, .full) == nil { pattern.remove(.job) }
        func plain(_ text: String) -> String { NSRegularExpression.escapedPattern(for: Self.withoutSigns(text).0) }
        var rule = "^" + plain(pattern.texts[0])
        for (k, block) in pattern.blocks.enumerated() {
            switch block.kind {
            case .sequence: rule += "([0-9]{1,9})"
            case .date where block.format == .words: rule += "[0-9]{1,2} [a-z]{3} [0-9]{4}"
            case .date, .time: rule += "[0-9-]+"
            case .stars: rule += "[0-9](?: stars?)?"
            default: rule += "(?:" + Set(facts.map { plain(block.kind.value($0, job: job, block.format) ?? block.kind.substitute) }).sorted().joined(separator: "|") + ")"
            }
            rule += plain(pattern.texts[k + 1])
        }
        guard let known = try? NSRegularExpression(pattern: rule + "$", options: .caseInsensitive) else { return nil }
        return names.compactMap { name in
            let name = name.precomposedStringWithCanonicalMapping
            guard let found = known.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
                  let number = Range(found.range(at: 1), in: name) else { return nil }
            return Int(name[number])
        }.max()
    }
}

extension NamePattern.Kind {
    var title: String {
        switch self {
        case .date: "Capture date"
        case .time: "Capture time"
        case .camera: "Camera model"
        case .lens: "Lens"
        case .original: "Original name"
        case .sequence: "Sequence number"
        case .job: "Job name"
        case .stars: "Star rating"
        }
    }

    var formats: [NamePattern.Format] {
        switch self {
        case .date: [.dashes, .words, .plain, .short, .month, .year]
        case .time: [.dashes, .plain, .minutes]
        case .camera: [.full, .model, .joined]
        case .lens, .job: [.full, .joined]
        case .original: [.whole, .number]
        case .sequence: [.digits3, .digits1, .digits2, .digits4, .digits5, .digits6]
        case .stars: [.number, .spoken]
        }
    }

    /// The format in words, for a menu that shows an example next to it.
    func words(_ format: NamePattern.Format) -> String {
        switch (self, format) {
        case (.date, .dashes): "Year, month, day"
        case (.date, .words): "Month in words"
        case (.date, .plain), (.time, .plain): "Without dashes"
        case (.date, .short): "Two digits for the year"
        case (.date, .month): "Year and month"
        case (.date, .year): "Only the year"
        case (.time, .minutes): "Hour and minute"
        case (.time, _): "Hour, minute, second"
        case (.camera, .full): "Maker and model"
        case (.camera, .model): "Only the model"
        case (_, .joined): "Dashes for spaces"
        case (.lens, _): "Full name"
        case (.job, _): "As typed"
        case (.original, .number): "Only its number"
        case (.original, _): "Whole name"
        case (.sequence, _): format.digits == 1 ? "1 digit" : "\(format.digits) digits"
        case (.stars, .spoken): "With the word"
        default: "Number"
        }
    }

    /// For photos that do not tell. A job without a name leaves nothing.
    var substitute: String {
        switch self {
        case .date: "No date"
        case .time: "No time"
        case .camera: "Unknown camera"
        case .lens: "No lens"
        case .original: "No name"
        case .sequence, .job, .stars: ""
        }
    }

    /// nil if the photo does not tell.
    func value(_ facts: NameFacts, job: String, _ format: NamePattern.Format) -> String? {
        func text(_ text: String) -> String? {
            let words = text.split(whereSeparator: \.isWhitespace)
            return words.isEmpty ? nil : words.joined(separator: format == .joined ? "-" : " ")
        }
        switch self {
        case .date, .time:
            guard let taken = facts.taken else { return nil }
            var seconds = time_t(taken.timeIntervalSince1970), t = tm() // the camera's own clock
            gmtime_r(&seconds, &t)
            func two(_ v: Int32) -> String { NamePattern.number(Int(v), digits: 2) }
            let year = NamePattern.number(Int(t.tm_year) + 1900, digits: 4), month = two(t.tm_mon + 1), day = two(t.tm_mday)
            switch (self, format) {
            case (.date, .words): return "\(t.tm_mday) \(Self.months[Int(t.tm_mon)]) \(year)"
            case (.date, .plain): return year + month + day
            case (.date, .short): return year.suffix(2) + month + day
            case (.date, .month): return "\(year)-\(month)"
            case (.date, .year): return year
            case (.date, _): return "\(year)-\(month)-\(day)"
            case (_, .plain): return two(t.tm_hour) + two(t.tm_min) + two(t.tm_sec)
            case (_, .minutes): return "\(two(t.tm_hour))-\(two(t.tm_min))"
            default: return "\(two(t.tm_hour))-\(two(t.tm_min))-\(two(t.tm_sec))"
            }
        case .camera:
            guard format == .model, !facts.maker.isEmpty, facts.camera.hasPrefix(facts.maker + " ") else { return text(facts.camera) }
            return text(String(facts.camera.dropFirst(facts.maker.count))) ?? text(facts.camera)
        case .lens: return text(facts.lens)
        case .original:
            let stem = (facts.original as NSString).deletingPathExtension
            guard !stem.isEmpty else { return nil }
            guard format == .number, let end = stem.lastIndex(where: { $0.isASCII && $0.isNumber }) else { return stem }
            return String(stem[...end].reversed().prefix { $0.isASCII && $0.isNumber }.reversed())
        case .sequence: return nil // only the whole pattern knows it
        case .job: return text(job)
        case .stars: return format == .number ? "\(facts.stars)" : facts.stars == 1 ? "1 star" : "\(facts.stars) stars"
        }
    }

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
}

extension NamePattern.Format {
    var digits: Int {
        switch self {
        case .digits1: 1
        case .digits2: 2
        case .digits4: 4
        case .digits5: 5
        case .digits6: 6
        default: 3
        }
    }
}

/// Patterns with a name, and what was used last. They are kept in a file, which
/// is replaced as a whole, so that it is never half written.
struct NamePatterns {
    private struct Saved: Codable {
        var patterns: [String: NamePattern] = [:]
        var last: NamePattern?
        var job: String?
    }

    private var saved = Saved()
    private var file: URL?
    var names: [String] { saved.patterns.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    var last: NamePattern { saved.last ?? .usual }
    var job: String { saved.job ?? "" }

    init() {}

    init(_ file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file), let known = try? JSONDecoder().decode(Saved.self, from: data) { saved = known }
    }

    subscript(name: String) -> NamePattern? { saved.patterns[name] }
    func name(of pattern: NamePattern) -> String? { names.first { saved.patterns[$0] == pattern } }

    /// Returns whether it is on the disk. nil takes the pattern away.
    mutating func set(_ name: String, _ pattern: NamePattern?) -> Bool {
        saved.patterns[name] = pattern
        return store()
    }

    mutating func use(_ pattern: NamePattern, job: String) {
        saved.last = pattern
        saved.job = job
        _ = store()
    }

    private func store() -> Bool {
        guard let file, let data = try? JSONEncoder().encode(saved) else { return false }
        return (try? data.write(to: file, options: .atomic)) != nil
    }
}
