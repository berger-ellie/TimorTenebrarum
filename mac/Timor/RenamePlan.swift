/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation

/// The files that a rename is about, as they are on the disk now. Made once, on
/// any thread; the names come later and change with every letter that is typed.
struct RenameSource {
    struct File {
        enum Kind { case photo, companion, sidecar }

        var folder: String, name: String
        /// What follows the part that changes: ".CR3", or "_01.CR3.xmp".
        var tail: String
        var kind: Kind
        /// The library's photo, if it knows the file.
        var photo: Int32?
        /// A JPEG or HEIF that goes along with its raw file. Both are one photo.
        var isPaired = false
    }

    /// Files that belong together, such as a raw file, a JPEG and their .xmp
    /// files. They get the same new name.
    struct Group {
        var files: [File]
        var facts: NameFacts
        var folder: String { files[0].folder }
    }

    /// A photo of the library.
    struct Known {
        var id: Int32
        /// It is hidden, because it is one photo with its raw file.
        var isPaired = false
    }

    enum Reason: CaseIterable {
        case missing, locked, folder

        func words(_ count: Int) -> String {
            let one = count == 1
            let reason = switch self {
            case .missing: one ? "the file is not in its folder any more." : "the files are not in their folders any more."
            case .locked: one ? "the file is locked." : "the files are locked."
            case .folder: "the folder can’t be changed."
            }
            return (one ? "1 photo keeps its name: " : "\(count.formatted()) photos keep their names: ") + reason
        }
    }

    struct LeftOut {
        var name: String, folder: String, reason: Reason
    }

    /// In the order of the photos.
    private(set) var groups: [Group] = []
    private(set) var leftOut: [LeftOut] = []
    /// How many photos this was asked for. The versions of one photo have one file, so they count once.
    private(set) var asked = 0
    /// By folder: names that are taken by files that stay. See Folder.taken().
    fileprivate var taken: [String: [String: String]] = [:]

    init() {}

    /// `known` are the library's photos in these folders, by path.
    init(_ photos: [Photo], known: [String: Known]) {
        asked = Set(photos.map(\.path)).count
        var folders: [String: Folder] = [:], places: [String: Int] = [:]
        var all: [(files: [File], photos: [Photo], reason: Reason?)] = []
        for photo in photos {
            let folder = folders[photo.folder] ?? Folder(photo.folder), stem = Self.stem(photo.name), key = Self.key(stem)
            folders[photo.folder] = folder
            if let at = places[photo.folder + "/" + key] {
                if !all[at].photos.contains(where: { $0.path == photo.path }) { all[at].photos.append(photo) }
                continue
            }
            let length = stem.count
            func file(_ name: String, _ kind: File.Kind) -> File {
                File(folder: photo.folder, name: name, tail: String(name.dropFirst(length)), kind: kind, photo: known[photo.folder + "/" + name]?.id)
            }
            let others = (folder.photos[key] ?? []).filter { $0 != photo.name }
            let files = [file(photo.name, .photo)] + others.map { file($0, .companion) } + (folder.sidecars[key] ?? []).map { file($0, .sidecar) }
            places[photo.folder + "/" + key] = all.count
            all.append((files, [photo], nil))
        }
        for k in all.indices {
            let files = all[k].files, folder = folders[files[0].folder]!
            if !folder.isWritable, folder.isThere { all[k].reason = .folder }
            // one that has to stay keeps the others with it
            for file in files where all[k].reason == nil {
                var info = stat()
                if lstat(file.folder + "/" + file.name, &info) != 0 { all[k].reason = .missing }
                else if info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND) != 0 { all[k].reason = .locked }
            }
            if let reason = all[k].reason {
                leftOut += all[k].photos.map { LeftOut(name: $0.name, folder: $0.folder, reason: reason) }
            } else {
                // a JPEG or HEIF that is shown as a photo of its own counts as one
                let asked = Set(all[k].photos.map(\.name)), hasRaw = all[k].photos.contains(where: \.isRaw)
                let files = files.map { file in
                    var file = file
                    file.isPaired = hasRaw && file.kind == .companion && !asked.contains(file.name) && Self.isPicture(file.name)
                        && known[file.folder + "/" + file.name]?.isPaired ?? true
                    return file
                }
                // the raw file knows best
                groups.append(Group(files: files, facts: NameFacts(all[k].photos.first(where: \.isRaw) ?? all[k].photos[0])))
            }
        }
        let moving = Dictionary(grouping: groups.flatMap(\.files), by: \.folder).mapValues { Set($0.map(\.name)) }
        for (path, folder) in folders { taken[path] = folder.taken(without: moving[path] ?? []) }
    }

    // MARK: names

    static func ending(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...])
    }

    static func stem(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
        return String(name[..<dot])
    }

    /// The same for all names that a Mac or Windows takes for one.
    static func key(_ name: String) -> String {
        name.utf8.allSatisfy { $0 < 128 } ? name.lowercased() : name.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Photos, and what a camera writes with them under the same name: movies of
    /// live photos, spoken notes, small copies.
    static func isPhoto(_ name: String) -> Bool { photoEndings.contains(ending(name).lowercased()) }
    private static let photoEndings = Set(["mov", "mp4", "wav", "thm", "lrv", "aae"] + Engine.photoEndings)

    /// What a camera can write next to a raw file, so that both are one photo.
    static func isPicture(_ name: String) -> Bool { ["jpg", "jpeg", "hif", "heic", "heif"].contains(ending(name).lowercased()) }

    struct Folder {
        let isThere: Bool, isWritable: Bool
        let names: [String]
        /// Files that belong together, by their name without an ending.
        private(set) var photos: [String: [String]] = [:], sidecars: [String: [String]] = [:]

        init(_ path: String) {
            let all = try? FileManager.default.contentsOfDirectory(atPath: path)
            isThere = all != nil
            isWritable = access(path, W_OK | X_OK) == 0
            names = (all ?? []).sorted()
            var keys: Set<String> = []
            for name in names where RenameSource.isPhoto(name) {
                keys.insert(RenameSource.key(name))
                photos[RenameSource.key(RenameSource.stem(name)), default: []].append(name)
            }
            for name in names {
                guard let owner = Sidecar.owner(name) else { continue }
                if let photo = owner.photos.first(where: { keys.contains(RenameSource.key($0)) }) {
                    sidecars[RenameSource.key(RenameSource.stem(photo)), default: []].append(name)
                } else if let stem = owner.stem, photos[RenameSource.key(stem)] != nil {
                    sidecars[RenameSource.key(stem), default: []].append(name)
                }
            }
        }

        /// Whole names, and with a slash behind them names without an ending. A new
        /// photo must not look like the other half of an old one, and not like the
        /// owner of somebody else's edits.
        func taken(without moving: Set<String>) -> [String: String] {
            var taken: [String: String] = [:]
            for name in names where !moving.contains(name) {
                if RenameSource.isPhoto(name) { taken[RenameSource.key(RenameSource.stem(name)) + "/"] = name }
                guard let owner = Sidecar.owner(name) else { continue }
                for photo in owner.photos { taken[RenameSource.key(photo)] = name }
                if let stem = owner.stem { taken[RenameSource.key(stem) + "/"] = name }
            }
            for name in names where !moving.contains(name) { taken[RenameSource.key(name)] = name }
            return taken
        }
    }
}

extension NameFacts {
    init(_ photo: Photo) {
        self.init(taken: photo.taken, maker: photo.maker, camera: photo.camera, lens: photo.lens,
                  original: photo.original.isEmpty ? photo.name : photo.original, stars: photo.marks.stars)
    }
}

/// The new names, and what stands in their way.
struct RenamePlan {
    enum Problem: Equatable {
        /// Another photo gets the same name, or a file that stays has it.
        case twice(String), taken(String)
        case tooLong, empty

        var words: String {
            switch self {
            case .twice(let other): "\(other) would get the same name"
            case .taken(let name): "\(name) is in the folder already"
            case .tooLong: "This name is too long"
            case .empty: "This name is empty"
            }
        }
    }

    struct Row: Identifiable {
        var id: Int
        var file: RenameSource.File
        var new: String
        var problem: Problem?
        var changes: Bool { new != file.name }
    }

    private(set) var rows: [Row] = []
    /// Substitutes, replaced characters and such, in words.
    private(set) var notes: [String] = []
    /// Files that cannot get their names, and files that get another one.
    private(set) var problems = 0, changes = 0
    /// Photos that get another name, with those that go along.
    private(set) var photos = 0

    var canRename: Bool { problems == 0 && changes > 0 }

    /// In bytes. Longer names make trouble on some servers, and other programs
    /// add their own endings.
    static let longest = 240

    init() {}

    init(_ source: RenameSource, _ pattern: NamePattern, job: String) {
        let groups = source.groups, count = groups.count
        var missing: [NamePattern.Kind: Int] = [:], replaced: Set<Character> = []
        var names: [String] = [], keys: [String] = [], same: [String: [Int]] = [:], claimed: [String: (by: Int, file: String)] = [:]
        for (k, group) in groups.enumerated() {
            let name = pattern.name(group.facts, job: job, index: k, count: count)
            for kind in name.missing { missing[kind, default: 0] += 1 }
            replaced.formUnion(name.replaced)
            names.append(name.stem)
            keys.append(RenameSource.key(name.stem))
            same[group.folder + "/" + keys[k], default: []].append(k)
            for file in group.files where file.kind == .sidecar {
                for photo in Sidecar.owner(name.stem + file.tail)?.photos ?? [] {
                    let key = group.folder + "/" + RenameSource.key(photo)
                    if claimed[key] == nil { claimed[key] = (k, name.stem + file.tail) }
                }
            }
        }
        var goingAlong = 0, edits = 0
        for (k, group) in groups.enumerated() {
            let others = same[group.folder + "/" + keys[k]]!
            // the same name in other letters: nothing new can be in its way
            let isOld = keys[k] == RenameSource.key(String(group.files[0].name.dropLast(group.files[0].tail.count)))
            let taken = isOld ? [:] : source.taken[group.folder] ?? [:]
            var own: Set<String> = []
            var problem: Problem?
            if names[k].isEmpty { problem = .empty }
            else if others.count > 1 { problem = .twice(groups[others.first { $0 != k }!].files[0].name) }
            else if let other = taken[keys[k] + "/"] { problem = .taken(other) }
            for file in group.files {
                let new = names[k] + file.tail, key = RenameSource.key(new)
                var problem = problem
                if problem == nil, let other = taken[key] { problem = .taken(other) }
                // the second version of one photo and another photo can have the same name
                if problem == nil, file.kind == .sidecar, let other = Sidecar.owner(new)?.photos.lazy.compactMap({ taken[RenameSource.key($0)] }).first { problem = .taken(other) }
                if problem == nil, file.kind != .sidecar, let claim = claimed[group.folder + "/" + key], claim.by != k { problem = .twice(claim.file) }
                // only where a.jpg and A.jpg can be two files
                if !own.insert(key).inserted, problem == nil { problem = .twice(group.files[0].name) }
                if problem == nil, new.utf8.count > Self.longest { problem = .tooLong }
                rows.append(Row(id: rows.count, file: file, new: new, problem: problem))
                if problem != nil { problems += 1 }
                if new == file.name { continue }
                changes += 1
                switch file.kind {
                case .photo: photos += 1
                case .companion: if file.photo == nil || file.isPaired { goingAlong += 1 } else { photos += 1 }
                case .sidecar: edits += 1
                }
            }
        }

        func several(_ n: Int, _ one: String, _ more: String) -> String { n == 1 ? "1 \(one)" : "\(n.formatted()) \(more)" }
        notes = pattern.notes(missing: missing, replaced: replaced, count: count)
        if edits > 0 { notes.append(several(edits, "file with edits, such as .xmp, gets the new name of its photo.", "files with edits, such as .xmp, get the new names of their photos.")) }
        if goingAlong > 0 { notes.append(several(goingAlong, "more file has the same name as a photo and goes along.", "more files have the same names as photos and go along.")) }
        // more photos than were asked for: the other half of a raw file and a JPEG
        let extra = groups.flatMap(\.files).filter { $0.kind != .sidecar && $0.photo != nil && !$0.isPaired }.count + source.leftOut.count - source.asked
        if extra > 0 { notes.append(several(extra, "photo that isn’t selected goes along, so that raw and JPEG keep the same name.", "photos that aren’t selected go along, so that raw and JPEG keep the same name.")) }
    }
}
