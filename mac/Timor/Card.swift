/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/
import Foundation

/// What can be told about a memory card without looking for photos.
enum Card {
    /// Photos stay where they are, except on a card: a disk that can be taken out, or a
    /// folder as cameras make it, with one in it that is called DCIM.
    static func isCard(_ path: String) -> Bool { volume(path)?.isRemovable ?? false || hasDCIM(path) }

    static func hasDCIM(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return path.split(separator: "/").contains { $0.uppercased() == "DCIM" }
            || FileManager.default.fileExists(atPath: path + "/DCIM", isDirectory: &isFolder) && isFolder.boolValue
    }

    /// For the person who has put it in.
    static func name(_ path: String) -> String {
        if let volume = volume(path), volume.isRemovable || volume.path == path { return volume.name }
        let parts = path.split(separator: "/")
        if let at = parts.firstIndex(where: { $0.uppercased() == "DCIM" }), at > 0 { return String(parts[at - 1]) }
        return parts.last.map(String.init) ?? path
    }

    struct Volume {
        var path: String, name: String, isRemovable: Bool
        /// Bytes. macOS makes some room when it is needed, which counts too.
        var free: Int64
    }

    static func volume(_ path: String) -> Volume? {
        guard let facts = try? URL(fileURLWithPath: path).resourceValues(forKeys: [
            .volumeURLKey, .volumeLocalizedNameKey, .volumeIsRemovableKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let volume = facts.volume?.path else { return nil }
        return Volume(path: volume, name: facts.volumeLocalizedName ?? volume, isRemovable: facts.volumeIsRemovable ?? false,
                      free: max(Int64(facts.volumeAvailableCapacity ?? 0), facts.volumeAvailableCapacityForImportantUsage ?? 0))
    }

    /// What must stay free, so that the Mac and the library can go on.
    static let spare: Int64 = 1_000_000_000

    /// Why the photos can't go into this folder, or nil.
    static func problem(_ folder: String, from sources: [String], bytes: Int64) -> String? {
        let name = (folder as NSString).lastPathComponent
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else {
            return "The folder “\(name)” can’t be found. Choose another one."
        }
        guard let volume = volume(folder) else { return "The disk of “\(name)” can’t be read. Choose another folder." }
        let isOnCard = sources.contains { folder == $0 || folder.hasPrefix($0 + "/") }
            || volume.isRemovable && sources.contains { self.volume($0)?.path == volume.path } || hasDCIM(folder)
        if isOnCard { return "“\(name)” is on the card. Choose a folder somewhere else." }
        if access(folder, W_OK | X_OK) != 0 { return "Metus Obscura can’t save anything in “\(name)”. Choose another folder." }
        if bytes + spare > volume.free {
            return "There is not enough room on “\(volume.name)”: the photos need \(size(bytes)), and \(size(volume.free)) are free. "
                + "\(size(spare)) should stay free. Make room, or choose a folder on another disk."
        }
        return nil
    }

    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    /// Without links, as the library has it: one name for each folder.
    static func real(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }
}

/// What is on a card: its photos with all files that belong to them, and which of them were
/// copied before. Made once, on any thread. The names come later and change with every
/// letter that is typed, see CopyPlan. Nothing on the card is ever changed.
struct CardSource {
    struct File {
        var name: String
        /// What follows the part of the name that changes, as in RenameSource.
        var tail: String
        var size: Int64
        /// Something for the library. Sound, a movie of a live photo and files with edits only go along.
        var isPhoto: Bool
    }

    struct Group {
        var folder: String
        /// Raw files first.
        var files: [File]
        var facts = NameFacts()
        var copy: Copy?
        func path(_ file: File) -> String { folder + "/" + file.name }
    }

    /// Where a photo went when it was copied before.
    struct Copy {
        var folder: String, stem: String
        func path(_ file: File) -> String { folder + "/" + stem + file.tail }
    }

    /// In the order of the folders and names.
    private(set) var groups: [Group] = []
    /// Movies that don't belong to a photo.
    private(set) var movies = 0
    /// Folders that can't be opened.
    private(set) var closed = 0
    /// Paths of the library's photos.
    private(set) var known: Set<String> = []
    let folders: [String]

    init(_ folders: [String]) {
        self.folders = folders
        var seen: Set<String> = []
        folders.forEach { list($0, &seen) }
    }

    private mutating func list(_ path: String, _ seen: inout Set<String>) {
        guard seen.insert(path).inserted else { return }
        let folder = RenameSource.Folder(path)
        guard folder.isThere else { closed += 1; return }
        func file(_ name: String, _ length: Int) -> File? {
            var info = stat()
            guard !name.hasPrefix("."), lstat(path + "/" + name, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return File(name: name, tail: String(name.dropFirst(length)), size: Int64(info.st_size), isPhoto: Self.isPhoto(name))
        }
        var new: [Group] = []
        for (key, names) in folder.photos {
            let length = RenameSource.stem(names[0]).count
            let files = (names + (folder.sidecars[key] ?? [])).compactMap { file($0, length) }
            if files.contains(where: \.isPhoto) {
                func rank(_ file: File) -> Int { !file.isPhoto ? 2 : Self.isOrdinary(file.name) ? 1 : 0 }
                new.append(Group(folder: path, files: files.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)))
            }
        }
        let going = Set(new.flatMap { $0.files.map(\.name) })
        movies += folder.names.filter { Self.isMovie($0) && !$0.hasPrefix(".") && !going.contains($0) }.count
        groups += new.sorted { $0.files[0].name.localizedStandardCompare($1.files[0].name) == .orderedAscending }
        for name in folder.names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) where !name.hasPrefix(".") && !Engine.isDocument(name) {
            var info = stat()
            if lstat(path + "/" + name, &info) == 0, info.st_mode & S_IFMT == S_IFDIR { list(path + "/" + name, &seen) }
        }
    }

    private static func isPhoto(_ name: String) -> Bool { photoEndings.contains(RenameSource.ending(name).lowercased()) }
    private static let photoEndings = Set(Engine.photoEndings)
    private static func isOrdinary(_ name: String) -> Bool { ["jpg", "jpeg", "heic", "heif", "hif", "tif", "tiff", "png"].contains(RenameSource.ending(name).lowercased()) }
    private static func isMovie(_ name: String) -> Bool {
        ["mov", "mp4", "m4v", "avi", "mts", "m2ts", "mxf", "crm", "braw", "r3d", "nev", "insv"].contains(RenameSource.ending(name).lowercased())
    }

    /// Reads when and with what the photos were taken, until `goesOn` says no. It hears how many are done.
    mutating func look(_ read: (String) -> Photo?, goesOn: (Int) -> Bool) {
        for k in groups.indices {
            guard goesOn(k) else { return }
            if let photo = read(groups[k].path(groups[k].files[0])) { groups[k].facts = NameFacts(photo) }
            groups[k].facts.original = groups[k].files[0].name
        }
    }

    /// Finds the photos that are in the library already, with the name they have now or had at first.
    mutating func compare(with photos: [Photo], _ twins: Twins) {
        known = Set(photos.lazy.filter { !$0.marks.removed }.map(\.path))
        var names: [String: [String]] = [:]
        for photo in photos {
            for name in Set([photo.name, photo.original].filter { !$0.isEmpty }.map(RenameSource.key)) where names[name]?.last != photo.path {
                names[name, default: []].append(photo.path)
            }
        }
        for k in groups.indices {
            let group = groups[k]
            groups[k].copy = nil
            for file in group.files where file.isPhoto {
                guard let path = names[RenameSource.key(file.name)]?.first(where: { twins.isSame(group.path(file), $0, file.size) }) else { continue }
                let name = (path as NSString).lastPathComponent
                groups[k].copy = Copy(folder: (path as NSString).deletingLastPathComponent, stem: RenameSource.stem(name))
                break
            }
        }
    }
}

/// Whether two files are the same photo: they have the same size, and both ends are the
/// same. That is where a camera writes what it knows, and where every picture differs.
/// It remembers its answers: use it on one queue.
final class Twins: @unchecked Sendable {
    private var known: [String: Bool] = [:]
    private static let length = 65536

    func isSame(_ a: String, _ b: String, _ size: Int64) -> Bool {
        var info = stat()
        guard stat(b, &info) == 0, Int64(info.st_size) == size else { return false }
        if let known = known[a + "\n" + b] { return known }
        guard let one = Self.ends(a, size), let other = Self.ends(b, size) else { return false }
        known[a + "\n" + b] = one == other
        return one == other
    }

    private static func ends(_ path: String, _ size: Int64) -> Data? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        guard var data = try? file.read(upToCount: length) else { return size == 0 ? Data() : nil }
        if size > length {
            guard (try? file.seek(toOffset: UInt64(size - Int64(length)))) != nil, let end = try? file.read(upToCount: length) else { return nil }
            data += end
        }
        return data
    }
}
