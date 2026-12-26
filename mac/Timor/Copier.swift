/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/
import CryptoKit
import Foundation

/// Copies photos from a memory card, on a queue of its own. It only reads the card, and
/// never replaces a file.
///
/// Each file is first written under a hidden name, brought onto the disk, read again, and
/// compared with what the card gave. Files that belong together get their names when all of
/// them are complete. So a file that has its name is whole, whatever happens.
///
/// A list of all files is on the disk before the first one is written. If the app or the Mac
/// stops halfway, recover() gives the complete ones their names and takes the others away.
/// The rest is still on the card, and the next copy goes on there.
///
/// One thing after the other, on any thread: recover(), copy(), forget(). Only isStopped can change meanwhile.
final class Copier: @unchecked Sendable {
    typealias File = CopyPlan.File

    struct Record: Codable {
        let id: Int
        /// The card's name, and the folder that was chosen.
        let card: String, base: String
        /// All photos belong to one import.
        let imported: Date
        let groups: [[File]]
        /// Folders that were not there before.
        let made: [String]
        var photos: Int { CopyPlan.count(groups.joined()) }
    }

    enum End: Equatable {
        case done, stopped, cardGone, full
        case folderGone, failed(String)
    }

    struct Outcome {
        var record = 0
        var card = ""
        var end = End.done
        /// Photos that have their names now, of how many.
        var photos = 0, total = 0
        /// Files that are only on the card, with the reason.
        var problems: [(path: String, reason: String)] = []
        var wasInterrupted = false
        /// Cannot be finished before this folder is there again.
        var waitsFor: String?
    }

    /// Files that belong together have their names now. Comes on the copier's queue, as the next one does.
    var placed: ([File]) -> Void = { _ in }
    /// How many photos and bytes are copied.
    var goesOn: (Int, Int64) -> Void = { _, _ in }
    /// For tests, which stop here or let something go wrong.
    var reached: (String) -> Void = { _ in }
    var cannotRead: (String, Int64) -> Int32 = { _, _ in 0 }
    var cannotWrite: (String, Int64) -> Int32 = { _, _ in 0 }
    var isSimpleDisk = false

    private let place: URL
    private(set) var records: [Record] = []

    init(_ place: URL) {
        self.place = place
        try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? []
        records = files.filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) } }.sorted { $0.id < $1.id }
    }

    private let lock = NSLock()
    private var hasToStop = false
    /// From any thread. The file that is being copied is left out.
    var isStopped: Bool {
        get { lock.withLock { hasToStop } }
        set { lock.withLock { hasToStop = newValue } }
    }

    // MARK: copying

    private enum Trouble: Error {
        case end(End), file(String)
    }

    /// Returns when it is done or can't go on. The list stays until forget(), so that the library can take the photos first.
    func copy(_ groups: [[File]], card: String, to base: String, imported: Date) -> Outcome {
        let folders = Set(groups.joined().map { ($0.to as NSString).deletingLastPathComponent }).sorted()
        let record = Record(id: (records.last?.id ?? 0) + 1, card: card, base: base, imported: imported, groups: groups,
                            made: folders.filter { !FileManager.default.fileExists(atPath: $0) })
        var outcome = Outcome(record: record.id, card: card, total: record.photos)
        guard save(record) else {
            outcome.end = .failed("the list of the photos can’t be stored")
            return outcome
        }
        reached("list")
        do {
            for folder in record.made { try make(folder, base) }
            var bytes: Int64 = 0
            for group in groups {
                if isStopped { throw Trouble.end(.stopped) }
                let whole = bytes + group.reduce(0) { $0 + $1.size }
                let count = try copy(group, base, &outcome) { [goesOn, photos = outcome.photos] in goesOn(photos, bytes + $0) }
                outcome.photos += count
                bytes = whole
                goesOn(outcome.photos, bytes)
            }
        } catch Trouble.end(let end) {
            outcome.end = end
        } catch {
            outcome.end = .failed(error.localizedDescription)
        }
        tidy(record)
        reached("end")
        return outcome
    }

    private func make(_ folder: String, _ base: String) throws {
        do { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false) } catch {
            throw Trouble.end(FileManager.default.fileExists(atPath: base) ? .failed("the folder “\((folder as NSString).lastPathComponent)” can’t be made there") : .folderGone)
        }
    }

    /// Files that belong together. Returns how many photos have their names now.
    private func copy(_ group: [File], _ base: String, _ outcome: inout Outcome, _ goesOn: (Int64) -> Void) throws -> Int {
        var ready: [File] = [], bytes: Int64 = 0
        do {
            for file in group {
                do {
                    try write(file, base) { goesOn(bytes + $0) }
                    ready.append(file)
                } catch Trouble.file(let reason) { // the others are still worth having
                    unlink(Self.hidden(file.to, .part))
                    outcome.problems.append((file.from, reason))
                }
                bytes += file.size
                reached("file")
            }
            guard let folder = ready.first.map({ ($0.to as NSString).deletingLastPathComponent }) else { return 0 }
            Renamer.flush(folder)
            reached("complete")
            for (k, file) in ready.enumerated().reversed() { // the photo last
                let error = Renamer.move(Self.hidden(file.to, .copy), file.to, isSimpleDisk: isSimpleDisk)
                if error == 0 { reached("name"); continue }
                for file in ready[(k + 1)...] { _ = Renamer.move(file.to, Self.hidden(file.to, .copy), isSimpleDisk: isSimpleDisk) }
                guard error == EEXIST else { throw unwritable(error, base) }
                for file in ready { unlink(Self.hidden(file.to, .copy)) }
                outcome.problems.append((ready[0].from, "a file with its new name has come into the folder"))
                return 0
            }
            Renamer.flush(folder)
            reached("names")
            placed(ready)
            return CopyPlan.count(ready)
        } catch {
            for file in group { Step.allCases.forEach { unlink(Self.hidden(file.to, $0)) } }
            throw error
        }
    }

    /// While a file is written, and when it is complete but others of its group are not.
    private enum Step: String, CaseIterable { case part, copy }

    /// Next to where it goes, so that it only needs its name. Finder and every import leave out such files.
    private static func hidden(_ path: String, _ step: Step) -> String {
        "\((path as NSString).deletingLastPathComponent)/.\((path as NSString).lastPathComponent).timor-\(step.rawValue)"
    }

    private static let piece = 8 << 20
    /// Lies as the disk wants it, so that macOS does not have to keep a copy of everything.
    private let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: piece, alignment: 16384)
    deinit { buffer.deallocate() }

    private func write(_ file: File, _ base: String, _ goesOn: (Int64) -> Void) throws {
        let source = open(file.from, O_RDONLY | O_CLOEXEC)
        guard source >= 0 else { throw unreadable(file, errno) }
        defer { close(source) }
        var info = stat()
        guard fstat(source, &info) == 0 else { throw unreadable(file, errno) }
        guard Int64(info.st_size) == file.size else { throw Trouble.file("it has changed on the card") }
        let part = Self.hidden(file.to, .part)
        unlink(part)
        let copy = open(part, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
        guard copy >= 0 else { throw unwritable(errno, base) }
        var isOpen = true
        defer { if isOpen { close(copy) } }
        for each in [source, copy] { _ = fcntl(each, F_NOCACHE, 1) }

        var sum = SHA256(), done: Int64 = 0
        while done < file.size {
            if isStopped { throw Trouble.end(.stopped) }
            let refused = cannotRead(file.from, done)
            if refused != 0 { throw unreadable(file, refused) }
            let count = read(source, buffer.baseAddress!, Self.piece)
            if count < 0 {
                if errno == EINTR { continue }
                throw unreadable(file, errno)
            }
            if count == 0 { throw Trouble.file("the card gives only a part of it") }
            sum.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
            var written = 0
            while written < count {
                let refused = cannotWrite(file.to, done + Int64(written))
                if refused != 0 { throw unwritable(refused, base) }
                let more = Darwin.write(copy, buffer.baseAddress! + written, count - written)
                if more < 0, errno != EINTR { throw unwritable(errno, base) }
                written += max(more, 0)
            }
            done += Int64(count)
            goesOn(done)
            reached("piece")
        }
        // the day it was taken, for files that don't tell it themselves
        futimens(copy, [info.st_atimespec, info.st_mtimespec])
        if fcntl(copy, F_FULLFSYNC) != 0, fsync(copy) != 0 { throw unwritable(errno, base) }
        isOpen = false
        if close(copy) != 0 { throw unwritable(errno, base) }
        reached("written")
        guard try check(part, base) == sum.finalize() else { throw Trouble.file("its copy is not the same") }
        let error = rename(part, Self.hidden(file.to, .copy))
        if error != 0 { throw unwritable(errno, base) }
    }

    /// From the disk itself, not from what macOS still has in memory.
    private func check(_ path: String, _ base: String) throws -> SHA256.Digest {
        let file = open(path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { throw unwritable(errno, base) }
        defer { close(file) }
        _ = fcntl(file, F_NOCACHE, 1)
        var sum = SHA256()
        while true {
            if isStopped { throw Trouble.end(.stopped) }
            let count = read(file, buffer.baseAddress!, Self.piece)
            if count == 0 { return sum.finalize() }
            if count < 0 {
                if errno == EINTR { continue }
                throw unwritable(errno, base)
            }
            sum.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
        }
    }

    /// A card that was pulled, or a file that is damaged.
    private func unreadable(_ file: File, _ error: Int32) -> Trouble {
        let folder = (file.from as NSString).deletingLastPathComponent
        func isGone() -> Bool { access(folder, F_OK) != 0 }
        if error == ENXIO || error == ENODEV || isGone() { return .end(.cardGone) }
        if error == ENOENT { return .file("it is not on the card any more") }
        for _ in 0..<10 { // macOS needs a moment to see that the card is out
            usleep(200_000)
            if isGone() { return .end(.cardGone) }
        }
        return .file("the card can’t read it: \(String(cString: strerror(error)).lowercased())")
    }

    private func unwritable(_ error: Int32, _ base: String) -> Trouble {
        if error == ENOSPC || error == EDQUOT { return .end(.full) }
        if access(base, F_OK) != 0 { return .end(.folderGone) }
        return .end(.failed(String(cString: strerror(error)).lowercased()))
    }

    /// Folders that nothing came into.
    private func tidy(_ record: Record) {
        for folder in record.made { rmdir(folder) } // refuses one that has something in it
    }

    // MARK: after a forced quit

    /// Returns what became of each copy that did not end, and the photos that are there.
    func recover() -> [(outcome: Outcome, record: Record, photos: [File])] {
        records.map { record in
            var outcome = Outcome(record: record.id, card: record.card, end: .stopped, total: record.photos, wasInterrupted: true)
            guard FileManager.default.fileExists(atPath: record.base) else {
                outcome.waitsFor = record.base
                return (outcome, record, [])
            }
            func isThere(_ path: String) -> Bool { access(path, F_OK) == 0 }
            for group in record.groups {
                // names are only given when all are complete, or as many as the card could read
                let isNaming = group.contains { isThere($0.to) }
                if isNaming || group.allSatisfy({ isThere(Self.hidden($0.to, .copy)) }) {
                    for file in group.reversed() where isThere(Self.hidden(file.to, .copy)) {
                        _ = Renamer.move(Self.hidden(file.to, .copy), file.to, isSimpleDisk: isSimpleDisk)
                        reached("name")
                    }
                }
                for file in group { Step.allCases.forEach { unlink(Self.hidden(file.to, $0)) } }
            }
            for folder in Set(record.groups.joined().map { ($0.to as NSString).deletingLastPathComponent }) where isThere(folder) { Renamer.flush(folder) }
            tidy(record)
            let photos = record.groups.joined().filter { $0.isPhoto && isThere($0.to) }
            outcome.photos = CopyPlan.count(photos)
            if photos.count == record.groups.joined().filter(\.isPhoto).count { outcome.end = .done }
            return (outcome, record, photos)
        }
    }

    // MARK: the list

    private func file(_ id: Int) -> URL { place.appendingPathComponent("copy-\(NamePattern.number(id, digits: 6)).json") }

    private func save(_ record: Record) -> Bool {
        guard let data = try? JSONEncoder().encode(record), (try? data.write(to: file(record.id), options: .atomic)) != nil else { return false }
        Renamer.flush(file(record.id).path)
        Renamer.flush(place.path)
        records.append(record)
        return true
    }

    /// The library has the photos.
    func forget(_ id: Int) {
        try? FileManager.default.removeItem(at: file(id))
        records.removeAll { $0.id == id }
    }
}

// MARK: in words

extension Copier.Outcome {
    /// What happened, for the person at the screen. `folder` is where the photos went, and
    /// `damaged` of them have a problem.
    func words(_ folder: String, before: Int = 0, damaged: Int = 0) -> String {
        func count(_ n: Int) -> String { n == 1 ? "1 photo" : "\(n.formatted()) photos" }
        func files(_ n: Int) -> String { n == 1 ? "1 file" : "\(n.formatted()) files" }
        if let waitsFor {
            return "Metus Obscura was closed while it copied photos from “\(card)”, and the folder “\((waitsFor as NSString).lastPathComponent)” can’t be found now. Connect its disk and start Metus Obscura again."
        }
        var parts: [String] = []
        switch end {
        case .done: if photos > 0 || total > 0 { parts.append("Copied \(count(photos)) from “\(card)” to “\(folder)”.") }
        case .stopped where wasInterrupted: parts.append("Metus Obscura was closed while it copied photos from “\(card)”.")
        case .stopped: parts.append("Stopped.")
        case .cardGone: parts.append("The card “\(card)” was taken out.")
        case .full: parts.append("The disk is full.")
        case .folderGone: parts.append("The folder “\(folder)” can’t be found any more.")
        case .failed(let reason): parts.append("The photos can’t be copied to “\(folder)”: \(reason).")
        }
        if end != .done {
            parts.append(photos == 0 ? "No photo was copied." : "\(photos.formatted()) of \(count(total)) \(photos == 1 ? "was" : "were") copied, and \(photos == 1 ? "it is" : "they are") complete.")
            parts.append("Import the card again to go on.")
        }
        if before > 0 { parts.append("\(count(before)) \(before == 1 ? "was" : "were") copied before.") }
        if !problems.isEmpty { parts.append("\(files(problems.count)) \(problems.count == 1 ? "is" : "are") only on the card\(damaged > 0 ? "." : ":")") }
        if damaged > 0 { parts.append("\(files(damaged)) \(damaged == 1 ? "has" : "have") a problem:") }
        return parts.joined(separator: " ")
    }
}
