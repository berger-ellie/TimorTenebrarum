/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation

/// Gives files other names in their folders, and takes it back. Only this and the Copier
/// change anything in a photo folder, and the Copier only adds files.
///
/// A list of all files with their old and new names is on the disk before the
/// first file changes, and says at any time what is going on. If the app or the
/// Mac stops halfway, recover() finds each file by its number on the disk and
/// brings the rename to an end. No file is ever replaced: macOS itself refuses a
/// name that is taken.
///
/// Everything here runs inside Engine.between().
final class Renamer {
    enum Goal: String, Codable { case new, old }

    struct File: Codable {
        let folder: String, old: String, new: String
        var photo: Int32?
        let isSidecar: Bool
        /// Counts with its raw file. Older lists don't have it.
        var isPaired: Bool?
        var isPhoto: Bool { !isSidecar && isPaired != true }
        /// The name it has, except while a rename runs; and one for in between.
        var now: String
        var parked: String?
        /// How to know it again.
        let number: UInt64, size: Int64, written: Int64
        func name(_ goal: Goal) -> String { goal == .new ? new : old }
    }

    struct Record: Codable {
        let id: Int, date: Date
        var files: [File]
        /// Where it is going. nil when it has got there.
        var running: Goal?
        var hasNewNames = false
    }

    struct Outcome {
        var record = 0
        var goal = Goal.new
        /// Photos that have the names now, without files with edits.
        var photos = 0
        /// What every photo's file is called now.
        var names: [(id: Int32, name: String)] = []
        /// Files that could not follow, with the reason, and files that somebody
        /// changed since.
        var left: [(name: String, reason: String)] = [], changed: [String] = []
        /// Why nothing was done. If isStuck, some files are between names.
        var failure: String?
        var isStuck = false
        var wasInterrupted = false
        /// Cannot be finished before this folder is there again.
        var waitsFor: String?
    }

    /// What the library knows now: names with their folders, by number. A list
    /// can be older than the library, and its numbers then mean other photos.
    var known: [Int32: String] = [:] { didSet { numbers = Dictionary(known.map { ($1, $0) }, uniquingKeysWith: { a, _ in a }) } }
    private var numbers: [String: Int32] = [:]
    /// Stores names in the library: all of them or none.
    var store: ([(id: Int32, name: String)]) -> Bool = { _ in true }
    /// For tests, which stop here or let something go wrong.
    var reached: (String) -> Void = { _ in }
    var canMove: (String) -> Int32 = { _ in 0 }
    var isSimpleDisk = false

    private let place: URL
    private(set) var records: [Record] = []
    /// How many renames can be undone.
    static let most = 10

    init(_ place: URL) {
        self.place = place
        try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? []
        records = files.filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) } }.sorted { $0.id < $1.id }
    }

    /// The last rename that was not undone.
    var last: Record? { records.last { $0.hasNewNames && $0.running == nil } }

    // MARK: what it does

    /// All or nothing.
    func rename(_ rows: [RenamePlan.Row]) -> Outcome {
        var files: [File] = []
        for row in rows where row.changes {
            guard let info = Self.info(row.file.folder + "/" + row.file.name) else {
                return Outcome(failure: "\(row.file.name) is not in its folder any more.")
            }
            files.append(File(folder: row.file.folder, old: row.file.name, new: row.new, photo: row.file.photo, isSidecar: row.file.kind == .sidecar, isPaired: row.file.isPaired,
                              now: row.file.name, number: info.number, size: info.size, written: info.written))
        }
        let outcome = run(Record(id: (records.last?.id ?? 0) + 1, date: Date(), files: files), to: .new, partly: false)
        let old = records.filter { $0.running == nil }
        for record in old.prefix(max(0, old.count - Self.most)) { forget(record.id) }
        return outcome
    }

    /// Back to the old names, or once more to the new ones. Files that somebody
    /// moved stay where they are, and the others still get their names.
    func turn(_ id: Int, to goal: Goal) -> Outcome {
        guard let record = records.first(where: { $0.id == id }), record.running == nil else { return Outcome(failure: "This rename is not known any more.") }
        if let gone = Self.missingFolder(record) {
            return Outcome(record: id, goal: goal, failure: "The folder “\((gone as NSString).lastPathComponent)” can’t be found. Connect its disk and try again.")
        }
        return run(record, to: goal, partly: true)
    }

    /// Ends what was interrupted. Goes on if it can, else back to the old names.
    func recover() -> [Outcome] {
        records.filter { $0.running != nil }.map { record in
            if let gone = Self.missingFolder(record) {
                return Outcome(record: record.id, goal: record.running!, wasInterrupted: true, waitsFor: gone)
            }
            var outcome = run(record, to: record.running!, partly: record.running == .old)
            if outcome.failure != nil, record.running == .new {
                let reason = outcome.failure
                outcome = run(record, to: .old, partly: true)
                if outcome.failure == nil, let reason { outcome.left.insert(("", reason), at: 0) }
            }
            outcome.wasInterrupted = true
            return outcome
        }
    }

    private static func missingFolder(_ record: Record) -> String? {
        Set(record.files.map(\.folder)).sorted().first { !FileManager.default.fileExists(atPath: $0) }
    }

    // MARK: one run

    private struct Step { var file: Int, from: String, to: String }

    private func run(_ original: Record, to goal: Goal, partly: Bool) -> Outcome {
        let isKnown = records.contains { $0.id == original.id }
        var excluded: [Int: String] = [:]
        while true {
            var record = original, outcome = Outcome(record: original.id, goal: goal), files = record.files
            let places = Self.locate(files)
            for k in files.indices {
                let file = files[k], paths = [file.now, file.new, file.old].map { file.folder + "/" + $0 }
                // the number it had, if that is still this photo, or its number after a new import
                if let id = file.photo, let path = known[id], paths.contains(path) { continue }
                files[k].photo = file.isSidecar ? nil : paths.lazy.compactMap { self.numbers[$0] }.first
            }
            var left = excluded, movers: Set<Int> = []
            for k in files.indices {
                guard let found = places[k] else { left[k] = "it was moved or deleted"; continue }
                if left[k] == nil, found.name != files[k].name(goal) { movers.insert(k) }
                if found.isChanged { outcome.changed.append(found.name) }
            }
            // names of files that stay; one that has to stay can be in the way of others
            var taken: [String: Set<String>] = [:]
            for folder in Set(files.map(\.folder)) {
                let moving = Set(movers.filter { files[$0].folder == folder }.map { RenameSource.key(places[$0]!.name) })
                let all = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
                taken[folder] = Set(all.map(RenameSource.key)).subtracting(moving)
            }
            while true {
                let blocked = movers.filter { taken[files[$0].folder]!.contains(RenameSource.key(files[$0].name(goal))) }
                if blocked.isEmpty { break }
                for k in blocked {
                    movers.remove(k)
                    left[k] = "\(files[k].name(goal)) is in the folder already"
                    taken[files[k].folder]!.insert(RenameSource.key(places[k]!.name))
                }
            }
            outcome.left = left.keys.sorted().map { (places[$0]?.name ?? files[$0].now, left[$0]!) }
            // half a rename is only wanted when going back, and not if it would do nothing
            if let first = outcome.left.first, !partly || movers.isEmpty && original.running == nil {
                outcome.failure = "\(first.name) can’t be renamed: \(first.reason)."
                return outcome
            }

            let steps = order(movers.sorted(), &files, places.map { $0?.name ?? "" }, goal, record.id)
            for k in files.indices { if let found = places[k] { files[k].now = found.name } }
            record.files = files
            record.running = goal
            guard save(record) else {
                outcome.failure = "The list of the old names can’t be stored. Is the disk full?"
                return outcome
            }
            reached("list")
            var done = 0, trouble: (file: Int, reason: String)?
            for step in steps {
                let error = move(files[step.file].folder, step.from, step.to)
                if error != 0 { trouble = (step.file, String(cString: strerror(error)).lowercased()); break }
                done += 1
                reached("file")
            }
            for folder in Set(steps.map { files[$0.file].folder }) { Self.flush(folder) }
            reached("files")
            func ends(_ k: Int) -> String? { movers.contains(k) ? files[k].name(goal) : places[k]?.name }
            let names: [(id: Int32, name: String)] = files.indices.compactMap { k in files[k].photo.flatMap { id in ends(k).map { (id, $0) } } }
            if trouble == nil, !store(names) { trouble = (-1, "the library can’t store the names. Is the disk full?") }

            if let trouble { // back to where it began
                for step in steps[..<done].reversed() where move(files[step.file].folder, step.to, step.from) != 0 { outcome.isStuck = true }
                let name = trouble.file < 0 ? "" : places[trouble.file]!.name
                outcome.failure = trouble.file < 0 ? "Nothing was renamed: \(trouble.reason)" : "\(name) can’t be renamed: \(trouble.reason)."
                if outcome.isStuck { return outcome } // the list stays as it is, for recover()
                if isKnown { _ = save(original) } else { forget(record.id) }
                if partly, trouble.file >= 0 { excluded[trouble.file] = trouble.reason; continue }
                return outcome
            }
            reached("library")
            for k in files.indices { files[k].now = ends(k) ?? files[k].now; files[k].parked = nil }
            record.files = files
            record.running = nil
            record.hasNewNames = goal == .new
            _ = save(record) // if not, the next start finds everything in its place
            reached("end")
            outcome.names = names
            outcome.photos = files.indices.filter { files[$0].isPhoto && (original.running == nil ? movers.contains($0) : ends($0) == files[$0].name(goal)) }.count
            return outcome
        }
    }

    /// Each step's new name is free when its turn comes. Where files change places
    /// in a circle, one of them waits under a name in between.
    private func order(_ movers: [Int], _ files: inout [File], _ places: [String], _ goal: Goal, _ id: Int) -> [Step] {
        var steps: [Step] = [], owners: [String: Int] = [:], isDone: Set<Int> = []
        func place(_ k: Int, _ name: String) -> String { files[k].folder + "/" + RenameSource.key(name) }
        for k in movers { owners[place(k, places[k])] = k }
        for first in movers where !isDone.contains(first) {
            var chain = [first], known: Set = [first], parked: Int?
            while let next = owners[place(chain.last!, files[chain.last!].name(goal))], next != chain.last!, !isDone.contains(next) {
                guard known.insert(next).inserted else { parked = next == first ? first : nil; break }
                chain.append(next)
            }
            if let parked {
                let ending = RenameSource.ending(places[parked]), stem = String(RenameSource.stem(places[parked]).prefix(80))
                // a person who finds it after a crash can still tell what it is
                let between = "\(stem) (new name follows \(id)-\(parked))" + (ending.isEmpty ? "" : "." + ending)
                files[parked].parked = between
                steps.append(Step(file: parked, from: places[parked], to: between))
            }
            for k in chain.reversed() {
                steps.append(Step(file: k, from: k == parked ? files[k].parked! : places[k], to: files[k].name(goal)))
                isDone.insert(k)
            }
        }
        return steps
    }

    // MARK: files

    private struct Info { var number: UInt64, size: Int64, written: Int64 }

    private static func info(_ path: String) -> Info? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFDIR else { return nil }
        return Info(number: info.st_ino, size: info.st_size, written: Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec))
    }

    /// The name each file has now. Its number on the disk is the best sign, then
    /// size and time; or else it is what has its name, changed by somebody.
    private static func locate(_ files: [File]) -> [(name: String, isChanged: Bool)?] {
        var found: [(name: String, isChanged: Bool)?] = Array(repeating: nil, count: files.count), claimed: Set<String> = []
        func isSame(_ info: Info, _ file: File) -> Bool { info.size == file.size && info.written == file.written }
        func look(_ matches: (Info, File) -> Bool, onlyNow: Bool = false) {
            for (k, file) in files.enumerated() where found[k] == nil {
                for name in onlyNow ? [file.now] : [file.now, file.new, file.old] + (file.parked.map { [$0] } ?? []) {
                    guard let info = info(file.folder + "/" + name), matches(info, file),
                          claimed.insert(file.folder + "/" + RenameSource.key(name)).inserted else { continue }
                    found[k] = (name, !isSame(info, file))
                    break
                }
            }
        }
        look { $0.number == $1.number }
        look(isSame)
        look({ _, _ in true }, onlyNow: true)
        return found
    }

    private func move(_ folder: String, _ from: String, _ to: String) -> Int32 {
        let refused = canMove(from)
        return refused != 0 ? refused : Self.move(folder + "/" + from, folder + "/" + to, isSimpleDisk: isSimpleDisk)
    }

    /// Never replaces a file. Returns 0 or what went wrong.
    static func move(_ old: String, _ new: String, isSimpleDisk: Bool = false) -> Int32 {
        if !isSimpleDisk {
            if renamex_np(old, new, UInt32(RENAME_EXCL)) == 0 { return 0 }
            guard errno == ENOTSUP || errno == EINVAL else { return errno }
        }
        // some network disks cannot check it themselves, so look first
        if let there = info(new), there.number != info(old)?.number { return EEXIST }
        return Darwin.rename(old, new) == 0 ? 0 : errno
    }

    /// Onto the disk, in case the power goes.
    static func flush(_ path: String) {
        let file = open(path, O_RDONLY)
        guard file >= 0 else { return }
        if fcntl(file, F_FULLFSYNC) != 0 { fsync(file) }
        close(file)
    }

    private func file(_ id: Int) -> URL { place.appendingPathComponent("rename-\(NamePattern.number(id, digits: 6)).json") }

    private func save(_ record: Record) -> Bool {
        guard let data = try? JSONEncoder().encode(record), (try? data.write(to: file(record.id), options: .atomic)) != nil else { return false }
        Self.flush(file(record.id).path)
        Self.flush(place.path)
        if let k = records.firstIndex(where: { $0.id == record.id }) { records[k] = record } else { records.append(record) }
        return true
    }

    private func forget(_ id: Int) {
        try? FileManager.default.removeItem(at: file(id))
        records.removeAll { $0.id == id }
    }
}

// MARK: in words

extension Renamer.Outcome {
    private func photos(_ n: Int) -> String { n == 1 ? "1 photo" : "\(n.formatted()) photos" }
    private var has: String { photos == 1 ? "has its" : "have their" }

    /// What happened, for the person at the screen.
    var words: String {
        if let waitsFor {
            return "Metus Obscura was closed in the middle of a rename, and the folder “\((waitsFor as NSString).lastPathComponent)” can’t be found now. Connect its disk and start Metus Obscura again. The rename is finished then."
        }
        var parts: [String] = []
        if wasInterrupted { parts.append("Metus Obscura was closed in the middle of a rename.") }
        if let failure {
            parts.append(failure)
            if isStuck { parts.append("Some files are between their names. Metus Obscura tries again when it starts the next time.") }
            else if !failure.hasPrefix("Nothing") { parts.append("Nothing was renamed.") }
            return parts.joined(separator: " ")
        }
        var left = left
        if wasInterrupted, goal == .old, let first = left.first, first.name.isEmpty {
            parts.append("It could not be finished: \(first.reason)")
            left.removeFirst()
        }
        switch (goal, wasInterrupted) {
        case (.new, false): parts.append(photos == 0 ? "No photo was renamed." : "Renamed \(photos(photos)).")
        case (.new, true): parts.append("It is finished now: \(photos(photos)) \(has) new name\(photos == 1 ? "" : "s").")
        case (.old, _): parts.append(photos == 0 ? "No photo got its old name back." : "\(photos(photos)) \(has) old name\(photos == 1 ? "" : "s") again.")
        }
        if !left.isEmpty {
            let shown = left.prefix(3).map { "\($0.name), because \($0.reason)" }.joined(separator: "; ")
            parts.append((left.count == 1 ? "1 file keeps its name: " : "\(left.count.formatted()) files keep their names: ") + shown + (left.count > 3 ? "; and \(left.count - 3) more." : "."))
        }
        if !changed.isEmpty {
            let shown = changed.prefix(3).joined(separator: ", ") + (changed.count > 3 ? " and \(changed.count - 3) more" : "")
            parts.append((changed.count == 1 ? "1 file was" : "\(changed.count.formatted()) files were") + " changed by another program since the rename (\(shown)). The changes are kept.")
        }
        return parts.joined(separator: " ")
    }
}
