/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/
import Foundation

/// Where every file from a card goes, and under which name.
struct CopyPlan {
    struct File: Codable, Equatable {
        var from: String, to: String
        var size: Int64
        /// Something for the library.
        var isPhoto: Bool
        /// The name on the card.
        var original: String { (from as NSString).lastPathComponent }
    }

    /// How many photos these are. A JPEG or HEIF counts with its raw file, if that is among them.
    static func count(_ files: some Sequence<File>) -> Int {
        let photos = files.filter(\.isPhoto), raws = Set(photos.lazy.filter { !CardSource.isOrdinary($0.to) }.map { RenameSource.stem($0.to) })
        return photos.filter { !RenameSource.isPicture($0.to) || !raws.contains(RenameSource.stem($0.to)) }.count
    }

    struct Row: Identifiable, Equatable {
        var id: Int
        var old: String
        /// With its subfolder.
        var new: String
    }

    /// Files that belong together, the photo first.
    private(set) var groups: [[File]] = []
    /// Photos that are in their place already, but not in the library.
    private(set) var there: [File] = []
    private(set) var rows: [Row] = []
    /// What is left out, substitutes and such, in words.
    private(set) var notes: [String] = []
    /// What stands in the way.
    private(set) var problem: String?
    /// Photos to copy, and photos that were copied before.
    private(set) var photos = 0, before = 0
    /// Of all files to copy.
    private(set) var bytes: Int64 = 0
    /// Where they go, in the same order.
    private(set) var folders: [String] = []

    var isEmpty: Bool { groups.isEmpty && there.isEmpty }

    init() {}

    /// Into subfolders of `base` that are named like `subfolder`. With `names` the photos get new names.
    init(_ source: CardSource, to base: String, subfolder: NamePattern, names: NamePattern?, job: String, _ twins: Twins) {
        var inUse: [String: Set<String>] = [:], new: [(group: CardSource.Group, folder: String)] = []
        var missing: [NamePattern.Kind: Set<Int>] = [:], replaced: Set<Character> = [], tooLong = 0
        /// Names that can't be used in a folder, see RenameSource.Folder.
        func taken(_ folder: String) -> Set<String> {
            if let known = inUse[folder] { return known }
            let all = Set(RenameSource.Folder(folder).taken(without: []).keys)
            inUse[folder] = all
            return all
        }
        func keys(_ stem: String, _ files: [CardSource.File]) -> [String] {
            [RenameSource.key(stem) + "/"] + files.map { RenameSource.key(stem + $0.tail) }
        }
        /// Together with what is there already.
        func put(_ group: CardSource.Group, _ copy: CardSource.Copy) {
            var files: [File] = [], known: [File] = []
            for file in group.files {
                let file = File(from: group.path(file), to: copy.path(file), size: file.size, isPhoto: file.isPhoto)
                if access(file.to, F_OK) != 0 { files.append(file) }
                else if file.isPhoto { if source.known.contains(file.to) { known.append(file) } else { there.append(file) } }
            }
            before += Self.count(known)
            _ = taken(copy.folder)
            inUse[copy.folder]!.formUnion(keys(copy.stem, group.files))
            guard !files.isEmpty else { return }
            groups.append(files)
            if !folders.contains(copy.folder) { folders.append(copy.folder) }
            photos += Self.count(files)
            for file in files {
                bytes += file.size
                if (file.to as NSString).lastPathComponent.utf8.count > RenamePlan.longest { tooLong += 1 }
                let path = file.to.hasPrefix(base + "/") ? String(file.to.dropFirst(base.count + 1)) : (file.to as NSString).abbreviatingWithTildeInPath
                rows.append(Row(id: rows.count, old: file.original, new: path))
            }
        }

        for group in source.groups where group.copy == nil {
            let name = subfolder.name(group.facts, job: job, index: 0, count: 1)
            for kind in name.missing { missing[kind, default: []].insert(new.count) }
            replaced.formUnion(name.replaced)
            new.append((group, name.stem.isEmpty ? base : base + "/" + name.stem))
        }
        // every folder has its own numbers, and they go on after those that are there
        var counts = Dictionary(grouping: new, by: \.folder).mapValues { (first: 1, done: 0, all: $0.count) }, goesOn: Set<Int> = []
        if let names, let first = names[.sequence]?.start {
            let facts = source.groups.map(\.facts)
            for folder in counts.keys {
                let stems = RenameSource.Folder(folder).names.filter(RenameSource.isPhoto).map(RenameSource.stem)
                let last = names.highest(in: stems, like: facts, job: job)
                counts[folder]!.first = max(first, (last ?? 0) + 1)
                if let last, last >= first { goesOn.insert(last) }
            }
        }

        var place = 0, tries: [String: Int] = [:], sameNames = 0
        for group in source.groups {
            if let copy = group.copy { put(group, copy); continue }
            let folder = new[place].folder
            var stem = RenameSource.stem(group.files[0].name)
            if var pattern = names {
                let count = counts[folder]!
                pattern[.sequence]?.start = count.first
                let name = pattern.name(group.facts, job: job, index: count.done, count: count.all)
                counts[folder]!.done += 1
                for kind in name.missing { missing[kind, default: []].insert(place) }
                replaced.formUnion(name.replaced)
                stem = name.stem
            }
            place += 1
            if stem.isEmpty { problem = "The new names are empty. Add a block, or keep the names."; continue }
            func isTaken(_ stem: String) -> Bool { !taken(folder).isDisjoint(with: keys(stem, group.files)) }
            if isTaken(stem) {
                // it may be there without the library, put there by hand
                let copy = CardSource.Copy(folder: folder, stem: stem), same = group.files.filter { access(copy.path($0), F_OK) == 0 }
                if names == nil, same.contains(where: \.isPhoto), same.allSatisfy({ !$0.isPhoto || twins.isSame(group.path($0), copy.path($0), $0.size) }) {
                    put(group, copy)
                    continue
                }
                sameNames += 1
                let key = folder + "/" + RenameSource.key(stem)
                var number = tries[key] ?? 2
                while isTaken("\(stem)-\(number)") { number += 1 }
                tries[key] = number + 1
                stem = "\(stem)-\(number)"
            }
            put(group, CardSource.Copy(folder: folder, stem: stem))
        }

        func several(_ n: Int, _ one: String, _ more: String) -> String { n == 1 ? "1 \(one)" : "\(n.formatted()) \(more)" }
        if tooLong > 0 { problem = several(tooLong, "name is too long. Use fewer blocks or less text.", "names are too long. Use fewer blocks or less text.") }
        if before > 0 { notes.append(several(before, "photo was copied before and is left out.", "photos were copied before and are left out.")) }
        if !there.isEmpty { notes.append(several(Self.count(there), "photo is on this Mac already. It is only added to the library.", "photos are on this Mac already. They are only added to the library.")) }
        if source.movies > 0 { notes.append(several(source.movies, "movie is not copied, because Metus Obscura is for photos. It stays on the card.", "movies are not copied, because Metus Obscura is for photos. They stay on the card.")) }
        if source.closed > 0 { notes.append(several(source.closed, "folder on the card can’t be opened.", "folders on the card can’t be opened.")) }
        if sameNames > 0 {
            notes.append(several(sameNames, "photo gets a number after its name, because another one has the name already.",
                                 "photos get a number after their names, because others have the names already."))
        }
        if let last = goesOn.first { notes.append(goesOn.count == 1 ? "The numbers go on from \(last + 1), because the folder has photos up to \(last)." : "The numbers go on after the ones that are in the folders already.") }
        let more = groups.joined().count - photos
        if more > 0 { notes.append(several(more, "more file belongs to a photo and goes along.", "more files belong to photos and go along.")) }
        notes += (names ?? subfolder).notes(missing: missing.mapValues(\.count), replaced: replaced, count: counts.values.map(\.all).max() ?? 0)
    }
}
