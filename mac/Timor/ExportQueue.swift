/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import SwiftUI
import TimorBridge

/// Photos and one recipe. Both, and the photos' edits, are kept as they were when the job
/// was added.
struct ExportJob: Codable, Identifiable {
    struct File: Codable {
        enum State: String, Codable { case waiting, done, skipped, failed }

        let photo: Int32
        /// Where the photo was, in case it is not in the library any more.
        var path: String
        /// Where its file goes, without an ending.
        let folder: String, name: String
        var state = State.waiting
        /// Why there is no file.
        var problem: String?
        /// The file, as it is really called.
        var output: String?
        /// The finished file's number on the disk, noted before it gets its name.
        var number: UInt64?
    }

    let id: UUID
    let name: String
    var recipe: Recipe
    /// The folder with the edits. Jobs that were added together share it.
    let edits: String
    /// The edits are there.
    var isFrozen = false
    var isPaused = false
    var files: [File]

    var isFinished: Bool { !files.contains { $0.state == .waiting } }
    func count(_ state: File.State) -> Int { files.lazy.filter { $0.state == state }.count }
    /// The folders that the files go to, in order.
    var folders: [String] {
        var seen: Set<String> = []
        return files.map(\.folder).filter { seen.insert($0).inserted }
    }
}

/// Exports one photo after the other, in the background. Everything is on the disk before it
/// is shown, so that nothing is lost when the app ends, whatever the reason: the next start
/// goes on with the photo that was not finished.
///
///   export/recipes.json      the recipes and the watermarks
///   export/watermarks/       the pictures of the watermarks
///   export/queue.json        the jobs' order, and whether the queue is paused
///   export/jobs/ID.json      a job
///   export/edits/ID/         the edits of the photos that were added together
@MainActor
final class ExportQueue: ObservableObject {
    @Published private(set) var recipes = Recipes()
    @Published private(set) var jobs: [ExportJob] = []
    @Published private(set) var isPaused = false
    /// Why it waits, if nobody has asked it to.
    @Published private(set) var notice: String?
    /// The job whose photo is being exported.
    @Published private(set) var current: UUID?
    /// What is open in the tab; it still is when one comes back to it.
    struct Edited { var recipe: UUID?, isMark = false }
    @Published var edited = Edited()
    /// Kinds of files that the engine can write.
    @Published private(set) var types = Set(Recipe.FileType.allCases)

    /// A photo that takes longer than this has got stuck.
    var patience = 600.0
    /// With less room on the disk than this, the queue waits.
    var leastRoom = 500 << 20
    /// How long the helper stays when there is nothing to do.
    var rest = 20.0

    /// For the measurements.
    let worker = ExportWorker()

    private struct Running {
        let job: UUID, file: Int
        /// Where the photo was, and the file before it gets its name.
        let path: String, unfinished: String
        let number: Int
        /// The job was removed meanwhile.
        var isUnwanted = false
        let since = Date()
    }
    private var running: Running? { didSet { if running?.job != current { current = running?.job } } }
    private var number = 0
    /// How often in a row the helper ended by itself, with a photo and without.
    private var crashes = 0, falseStarts = 0
    private var activity: NSObjectProtocol?
    private var place: URL?
    private var folders = Engine.Folders(engine: "", data: "", library: "")
    private unowned let library: Library
    private var engine: Engine { library.engine }
    private var isOpen = false

    init(_ library: Library) {
        self.library = library
        worker.onStarted = { [weak self] in self?.falseStarts = 0; self?.go() }
        worker.onAnswer = { [weak self] in self?.answered($0) }
        worker.onEnded = { [weak self] in self?.ended($0) }
    }

    // MARK: on the disk

    private struct List: Codable { var order: [UUID], isPaused: Bool }
    private var list: URL? { place?.appendingPathComponent("queue.json") }
    private func file(_ id: UUID) -> URL? { place?.appendingPathComponent("jobs/\(id.uuidString).json") }
    private func edits(_ name: String) -> String { (place?.path ?? "") + "/edits/" + name }

    /// Read everything. The library does not have to be there yet.
    func open(_ folders: Engine.Folders) {
        self.folders = folders
        let place = URL(fileURLWithPath: folders.data).appendingPathComponent("export")
        self.place = place
        let files = FileManager.default
        for name in ["jobs", "edits"] { try? files.createDirectory(at: place.appendingPathComponent(name), withIntermediateDirectories: true) }
        recipes = Recipes(place.appendingPathComponent("recipes.json"))
        let saved = list.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(List.self, from: $0) }
        var known: [UUID: ExportJob] = [:]
        for file in (try? files.contentsOfDirectory(at: place.appendingPathComponent("jobs"), includingPropertiesForKeys: nil)) ?? [] {
            if let data = try? Data(contentsOf: file), let job = try? JSONDecoder().decode(ExportJob.self, from: data) { known[job.id] = job }
        }
        let order = saved?.order ?? []
        jobs = order.compactMap { known.removeValue(forKey: $0) } + known.values
        isPaused = saved?.isPaused ?? false
        for j in jobs.indices {
            for k in jobs[j].files.indices where jobs[j].files[k].state == .waiting { recover(j, k) }
        }
        clean()
    }

    /// The library is there.
    func start() {
        isOpen = true
        types = Set(Recipe.FileType.allCases.filter { engine.canWrite(tt_file_type($0)) })
        for name in Set(jobs.filter { !$0.isFrozen }.map(\.edits)) { freeze(name) }
        go()
    }

    /// Whether this photo was finished just before the app ended.
    private func recover(_ j: Int, _ k: Int) {
        let file = jobs[j].files[k]
        unlink(unfinished(jobs[j], k))
        guard let number = file.number else { return }
        for tries in 1... {
            let path = name(jobs[j], k, tries)
            guard let there = Self.number(of: path) else { break }
            if there == number {
                jobs[j].files[k].state = .done
                jobs[j].files[k].output = path
                store(j)
                return
            }
        }
    }

    /// Edits that no job needs any more.
    private func clean() {
        guard let folder = place?.appendingPathComponent("edits").path else { return }
        let needed = Set(jobs.map(\.edits))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where !needed.contains(name) {
            try? FileManager.default.removeItem(atPath: folder + "/" + name)
        }
    }

    @discardableResult
    private func store(_ j: Int) -> Bool {
        let isStored = file(jobs[j].id).flatMap { file in (try? JSONEncoder().encode(jobs[j])).map { (try? $0.write(to: file, options: .atomic)) != nil } } ?? false
        if !isStored { notice = "The queue could not be stored. Is the disk full?" }
        return isStored
    }

    private func storeList() {
        guard let list, let data = try? JSONEncoder().encode(List(order: jobs.map(\.id), isPaused: isPaused)) else { return }
        try? data.write(to: list, options: .atomic)
    }

    // MARK: recipes

    /// They are stored a moment later, as a slider changes one many times.
    func setRecipes(_ new: [Recipe]) {
        guard new != recipes.all else { return }
        recipes.all = new
        saveSoon()
    }
    private func saveSoon() {
        guard !isUnsaved else { return }
        isUnsaved = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.saveRecipes() }
    }
    private var isUnsaved = false

    private func saveRecipes() {
        guard isUnsaved else { return }
        isUnsaved = false
        if !recipes.save() { notice = "The recipes could not be stored. Is the disk full?" }
    }

    func change(_ recipe: Recipe) {
        setRecipes(recipes.all.map { $0.id == recipe.id ? recipe : $0 })
    }

    // MARK: watermarks

    var watermarkFolder: String { ExportHelper.watermarks(in: folders.data) }

    /// A new one, or changes to one in all recipes that have it. Jobs keep what they were added with.
    func set(_ mark: Watermark) { recipes.set(mark); saveSoon() }
    func remove(_ mark: Watermark) { recipes.remove(mark); saveSoon() }

    /// Keeps a copy of a picture, and returns its name. Copies stay, as a job may still need one.
    func keep(_ picture: URL) -> String? {
        guard NSImage(contentsOf: picture)?.isValid == true else { return nil }
        let name = UUID().uuidString + "." + picture.pathExtension.lowercased(), files = FileManager.default
        try? files.createDirectory(atPath: watermarkFolder, withIntermediateDirectories: true)
        return (try? files.copyItem(atPath: picture.path, toPath: watermarkFolder + "/" + name)) == nil ? nil : name
    }

    // MARK: jobs

    /// One job for each recipe, at the end of the queue.
    func add(_ photos: [Photo], _ recipes: [Recipe]) {
        guard !photos.isEmpty, !recipes.isEmpty else { return }
        let batch = UUID().uuidString
        do { try FileManager.default.createDirectory(atPath: edits(batch), withIntermediateDirectories: true) }
        catch { notice = "The queue could not be stored. Is the disk full?"; return }
        // two jobs must not write the same file
        var taken: Set<String> = []
        for job in jobs { for file in job.files where file.state == .waiting { taken.insert(job.recipe.key(file.folder, file.name)) } }
        let shoots = Set(photos.map(\.folder)), shoot = (photos[0].folder as NSString).lastPathComponent
        for recipe in recipes {
            let names = recipe.names(for: photos, taken: &taken)
            let files = zip(photos, names).map { ExportJob.File(photo: $0.id, path: $0.path, folder: recipe.place(for: $0.folder), name: $1) }
            jobs.append(ExportJob(id: UUID(), name: (shoots.count == 1 ? shoot : "\(shoots.count) folders") + ", " + recipe.name,
                                  recipe: recipe, edits: batch, files: files))
            if !store(jobs.count - 1) { jobs.removeLast() }
        }
        storeList()
        freeze(batch)
    }

    /// Have the engine write down the edits that are not there yet.
    private func freeze(_ name: String) {
        let folder = edits(name)
        func isThere(_ id: Int32) -> Bool { access("\(folder)/\(id).xmp", F_OK) == 0 }
        let missing = Set(jobs.filter { $0.edits == name && !$0.isFrozen }.flatMap(\.files).filter { $0.state == .waiting }.map(\.photo)).filter { !isThere($0) }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        engine.freeze(missing.filter { library.photo(with: $0) != nil }, into: folder) { [weak self] in
            guard let self else { return }
            for j in jobs.indices where jobs[j].edits == name && !jobs[j].isFrozen {
                for k in jobs[j].files.indices where jobs[j].files[k].state == .waiting && !isThere(jobs[j].files[k].photo) {
                    jobs[j].files[k].state = .failed
                    jobs[j].files[k].problem = library.photo(with: jobs[j].files[k].photo) == nil ? "the photo is not in the library any more"
                        : access(library.photo(with: jobs[j].files[k].photo)!.path, F_OK) != 0 ? "the photo’s file is not there" : "its edits could not be stored"
                }
                jobs[j].isFrozen = true
                store(j)
            }
            go()
        }
    }

    private func place(of id: UUID) -> Int? { jobs.firstIndex { $0.id == id } }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        notice = nil
        (crashes, falseStarts) = (0, 0)
        storeList()
        go()
    }

    func setPaused(_ id: UUID, _ paused: Bool) {
        guard let j = place(of: id) else { return }
        jobs[j].isPaused = paused
        store(j)
        go()
    }

    func move(_ id: UUID, by step: Int) {
        guard let j = place(of: id), jobs.indices.contains(j + step) else { return }
        jobs.swapAt(j, j + step)
        storeList()
    }

    /// Files that are there already stay.
    func remove(_ id: UUID) {
        guard let j = place(of: id) else { return }
        if running?.job == id { running?.isUnwanted = true }
        let job = jobs.remove(at: j)
        file(job.id).map { _ = unlink($0.path) }
        storeList()
        clean()
    }

    func removeFinished() { for job in jobs where job.isFinished && job.count(.failed) == 0 { remove(job.id) } }

    /// The photos that did not work, with the edits they had when they were added.
    func retry(_ id: UUID) {
        guard let j = place(of: id) else { return }
        for k in jobs[j].files.indices where jobs[j].files[k].state == .failed {
            jobs[j].files[k].state = .waiting
            jobs[j].files[k].problem = nil
        }
        jobs[j].isFrozen = false // some may have failed because their edits are missing
        jobs[j].isPaused = false
        store(j)
        freeze(jobs[j].edits)
    }

    /// The same photos and recipe once more, with the edits that the photos have now.
    func again(_ id: UUID) {
        guard let job = place(of: id).map({ jobs[$0] }) else { return }
        let photos = job.files.compactMap { library.photo(with: $0.photo) }.filter { !$0.marks.removed }
        if photos.isEmpty { notice = "These photos are not in the library any more." }
        add(photos, [job.recipe])
    }

    var isBusy: Bool { running != nil }
    /// Photos that quitting would leave for the next start.
    var waiting: Int { isPaused ? 0 : jobs.filter { !$0.isPaused }.reduce(0) { $0 + $1.count(.waiting) } }

    /// About how long this job still takes, once it is known.
    func timeLeft(_ job: ExportJob) -> TimeInterval? {
        guard current == job.id, let speed, speed.count >= 3 else { return nil }
        return speed.seconds / Double(speed.count) * Double(job.count(.waiting))
    }
    private var speed: (job: UUID, count: Int, seconds: Double)?

    // MARK: one photo after the other

    /// Begin with the next photo if there is one and nothing speaks against it.
    func go() {
        guard isOpen, running == nil, !library.isRenaming else { return } // the library calls again
        let next = isPaused ? nil : jobs.firstIndex { $0.isFrozen && !$0.isPaused && !$0.isFinished }
        guard let j = next, let k = jobs[j].files.firstIndex(where: { $0.state == .waiting }) else { return relax() }
        if activity == nil { // the Mac does not go to sleep, and does not slow the app down
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Exporting photos")
        }
        guard worker.isReady else { return worker.start(folders) }

        let job = jobs[j], file = job.files[k], path = library.photo(with: file.photo)?.path ?? file.path
        if job.recipe.existing == .skip, Self.number(of: name(job, k, 1)) != nil {
            finish(j, k, .skipped, output: name(job, k, 1))
            return DispatchQueue.main.async { self.go() }
        }
        if let problem = makeFolder(file.folder) {
            finish(j, k, .failed, problem: problem)
            return DispatchQueue.main.async { self.go() }
        }
        guard hasRoom(file.folder) else { return wait("The disk is almost full. Make some room, then press Resume.") }

        jobs[j].files[k].path = path
        number += 1
        running = Running(job: job.id, file: k, path: path, unfinished: unfinished(job, k), number: number)
        worker.send(ExportOrder(photo: path, settings: edits(job.edits) + "/\(file.photo).xmp", path: running!.unfinished, recipe: job.recipe))
        let number = number
        DispatchQueue.main.asyncAfter(deadline: .now() + patience) { [weak self] in
            guard let self, let running = self.running, running.number == number else { return }
            worker.stop()
            unlink(running.unfinished)
            self.running = nil
            fail(running, "it took too long, so it was stopped")
            go()
        }
    }

    /// Pause it because something is wrong.
    private func wait(_ reason: String) {
        isPaused = true
        notice = reason
        storeList()
        relax()
    }

    /// Nothing to do. The helper goes after a while, and with it the memory it has.
    private func relax() {
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
        guard worker.isRunning else { return }
        let number = number
        DispatchQueue.main.asyncAfter(deadline: .now() + rest) { [weak self] in
            guard let self, running == nil, self.number == number else { return }
            worker.stop()
        }
    }

    private func answered(_ answer: ExportAnswer) {
        guard let running else { return }
        self.running = nil
        crashes = 0
        defer { go() }
        guard !running.isUnwanted, let j = place(of: running.job) else { unlink(running.unfinished); return }
        let k = running.file
        if let problem = answer.problem {
            unlink(running.unfinished)
            // it was renamed just then, or there is no room any more: that is not the photo's fault
            if let now = library.photo(with: jobs[j].files[k].photo)?.path, now != running.path { return }
            if !hasRoom(jobs[j].files[k].folder) { return wait("The disk is almost full. Make some room, then press Resume.") }
            return fail(running, problem)
        }
        // from here on the next start knows the file again
        jobs[j].files[k].number = Self.number(of: running.unfinished)
        store(j)
        let result = give(j, k, running.unfinished)
        guard let output = result.path else {
            unlink(running.unfinished)
            return fail(running, result.problem ?? "the file could not get its name")
        }
        finish(j, k, .done, output: output)
        let last = speed?.job == running.job ? speed : nil
        speed = (running.job, (last?.count ?? 0) + 1, (last?.seconds ?? 0) + Date().timeIntervalSince(running.since))
        library.exported(jobs[j].files[k].photo)
    }

    /// The helper is gone. With another one the photo gets a second chance.
    private func ended(_ reason: String?) {
        guard let running else {
            falseStarts += 1
            if falseStarts < 3 { return go() }
            return wait("Exports can’t start" + (reason.map { ": \($0)." } ?? ".") + " Press Resume to try again.")
        }
        self.running = nil
        unlink(running.unfinished)
        crashes += 1
        if crashes > 1, !running.isUnwanted {
            crashes = 0
            fail(running, "the export stopped halfway, twice. Maybe there is not enough memory for this photo")
        }
        go()
    }

    private func fail(_ running: Running, _ problem: String) {
        if let j = place(of: running.job) { finish(j, running.file, .failed, problem: problem) }
    }

    private func finish(_ j: Int, _ k: Int, _ state: ExportJob.File.State, output: String? = nil, problem: String? = nil) {
        jobs[j].files[k].state = state
        jobs[j].files[k].output = output
        jobs[j].files[k].problem = problem
        store(j)
    }

    /// The app is about to end. What is not finished is done after the next start.
    func stop() {
        saveRecipes()
        isOpen = false
        worker.stop()
        if let running { unlink(running.unfinished) }
        running = nil
    }

    // MARK: files

    /// What a file is called at the first try, or at a later one if the name was taken.
    private func name(_ job: ExportJob, _ k: Int, _ tries: Int) -> String {
        "\(job.files[k].folder)/\(job.files[k].name)\(tries == 1 ? "" : " \(tries)").\(job.recipe.type.ending)"
    }

    /// In the same folder, so that it only has to get another name. Finder does not show it.
    private func unfinished(_ job: ExportJob, _ k: Int) -> String {
        "\(job.files[k].folder)/.timor-\(job.id.uuidString.prefix(8))-\(k).\(job.recipe.type.ending)"
    }

    private static func number(of path: String) -> UInt64? {
        var info = stat()
        return lstat(path, &info) == 0 ? UInt64(info.st_ino) : nil
    }

    private func makeFolder(_ folder: String) -> String? {
        let parts = folder.split(separator: "/", maxSplits: 2)
        if parts.first == "Volumes", parts.count > 1, access("/Volumes/" + parts[1], F_OK) != 0 { return "the disk “\(parts[1])” is not connected" }
        do { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        catch { return "the folder “\((folder as NSString).lastPathComponent)” can’t be made" }
        return access(folder, W_OK) == 0 ? nil : "the folder “\((folder as NSString).lastPathComponent)” can’t be written to"
    }

    private func hasRoom(_ folder: String) -> Bool {
        var disk = statfs()
        return statfs(folder, &disk) != 0 || Int(clamping: disk.f_bavail) * Int(disk.f_bsize) >= leastRoom
    }

    /// Give the finished file its name. A photo of the library is never replaced.
    private func give(_ j: Int, _ k: Int, _ from: String) -> (path: String?, problem: String?) {
        let job = jobs[j]
        for tries in 1...10_000 {
            let path = name(job, k, tries), there = Self.number(of: path)
            if tries == 1, there != nil, job.recipe.existing == .replace, !library.has(path), there != Self.number(of: job.files[k].path) {
                if rename(from, path) == 0 { return (path, nil) }
            } else if there != nil {
                continue
            } else if renamex_np(from, path, UInt32(RENAME_EXCL)) == 0 { // refuses a name that was taken just now
                return (path, nil)
            } else if errno == EEXIST {
                continue
            } else if errno == ENOTSUP || errno == EINVAL, rename(from, path) == 0 { // some network disks cannot do that
                return (path, nil)
            }
            return (nil, errno == ENAMETOOLONG ? "its name is too long" : "the file could not get its name")
        }
        return (nil, "too many files have this name")
    }
}
