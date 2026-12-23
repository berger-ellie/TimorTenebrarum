/*
    Timor: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import SwiftUI

/// The library as the window shows it: photos, selection, marks and imports.
@MainActor
final class Library: ObservableObject {
    let engine = Engine()
    let thumbnails = Thumbnails()

    @Published private(set) var isReady = false
    @Published private(set) var problem: String?
    /// How many photos there are, are shown, and are selected.
    @Published private(set) var counts = (all: 0, shown: 0, selected: 0)
    /// The photo in the sidebar, where the arrow keys start.
    @Published private(set) var current: Photo?
    @Published private(set) var large: CGImage?
    @Published var showsRejected = false { didSet { if showsRejected != oldValue { save(); filter() } } }
    @Published var movesOn = true { didSet { if movesOn != oldValue { save() } } }

    @Published var tab = AppView.Tab.culling

    /// The import that runs or has just ended.
    @Published private(set) var importing: ImportNews?
    @Published private(set) var unreadable: [(path: String, reason: String)] = []

    /// The grid. It is told about every change, so it does not have to compare.
    weak var grid: GridView?
    var onMarked: () -> Void = {} // for the measurements

    private(set) var photos: [Photo] = []     // by folder and name
    private(set) var shown: [Int] = []        // the ones in the grid, as places in photos
    private(set) var selection: Set<Int32> = []
    private var places: [Int32: Int] = [:]    // where each photo is in photos
    private var shownPlaces: [Int32: Int] = [:]
    private var anchor: Int32?
    private var steps = (undo: 0, redo: 0)
    private var settingsFile: URL?

    // MARK: start and end

    func start(_ folders: Engine.Folders) {
        settingsFile = URL(fileURLWithPath: folders.data + "/app.json")
        if let data = settingsFile.flatMap({ try? Data(contentsOf: $0) }),
           let settings = try? JSONDecoder().decode(Settings.self, from: data) {
            showsRejected = settings.showsRejected
            movesOn = settings.movesOn
        }
        engine.onStarted = { [weak self] error in
            guard let self else { return }
            if let error { problem = "The photo library can’t be opened: \(error)."; return }
            isReady = true
            add(engine.library())
            if let first = shown.first { select(photos[first].id) }
        }
        engine.onImport = { [weak self] in self?.imported($0) }
        engine.onThumbnail = { [weak self] in self?.thumbnails.rendered($0, $1) }
        engine.onUnsaved = { [weak self] id in
            guard let self, let place = places[id] else { return }
            problem = "The marks of \(photos[place].name) could not be stored. Is the disk full?"
        }
        thumbnails.render = { [weak self] in self?.engine.renderThumbnail($0, atLeast: $1) }
        thumbnails.onLoaded = { [weak self] ids in
            guard let self else { return }
            grid?.refresh(ids)
            // until the large picture is there, or if there is none
            if large == nil, let current, ids.contains(current.id), case .image(let small)? = thumbnails[current.id] { large = small }
        }
        if !engine.start(folders) { problem = "The photo library can’t be opened: a folder is missing." }
    }

    private struct Settings: Codable {
        var showsRejected: Bool, movesOn: Bool
    }

    private func save() {
        guard let settingsFile else { return }
        try? JSONEncoder().encode(Settings(showsRejected: showsRejected, movesOn: movesOn)).write(to: settingsFile)
    }

    // MARK: the list

    private func isBefore(_ a: Photo, _ b: Photo) -> Bool {
        if a.folder != b.folder { return a.folder.localizedStandardCompare(b.folder) == .orderedAscending }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }

    private func add(_ new: [Photo]) {
        let new = new.filter { places[$0.id] == nil }
        guard !new.isEmpty else { return }
        // an import adds in this order already, so this is mostly a check
        let ordered = zip(new, new.dropFirst()).allSatisfy { !isBefore($1, $0) }
        let sorted = ordered ? new : new.sorted(by: isBefore)
        if let last = photos.last, isBefore(sorted[0], last) {
            var all: [Photo] = [], rest = sorted[...]
            all.reserveCapacity(photos.count + sorted.count)
            for photo in photos {
                while let next = rest.first, isBefore(next, photo) { all.append(rest.removeFirst()) }
                all.append(photo)
            }
            photos = all + rest
        } else {
            photos += sorted
        }
        places = Dictionary(uniqueKeysWithValues: photos.indices.map { (photos[$0].id, $0) })
        filter()
    }

    private func filter() {
        shown = photos.indices.filter { showsRejected || !photos[$0].marks.rejected }
        shownPlaces = Dictionary(uniqueKeysWithValues: shown.indices.map { (photos[shown[$0]].id, $0) })
        let left = selection.filter { shownPlaces[$0] != nil }
        if left.count != selection.count || (current.map { shownPlaces[$0.id] == nil } ?? false) {
            selection = left
            if current.map({ shownPlaces[$0.id] == nil }) ?? false {
                setCurrent(left.min { shownPlaces[$0]! < shownPlaces[$1]! })
            }
        }
        grid?.reload()
        count()
    }

    private func count() {
        let new = (all: photos.count, shown: shown.count, selected: selection.count)
        if new != counts { counts = new }
    }

    /// The photo at this place in the grid.
    func photo(at place: Int) -> Photo { photos[shown[place]] }
    func place(of id: Int32) -> Int? { shownPlaces[id] }

    // MARK: selection

    func select(_ id: Int32?, reveal: Bool = true) {
        selection = id.map { [$0] } ?? []
        anchor = id
        setCurrent(id)
        grid?.selectionChanged(reveal: reveal ? id : nil)
        count()
    }

    /// Cmd and a click.
    func toggle(_ id: Int32) {
        if selection.remove(id) == nil { selection.insert(id); setCurrent(id) }
        else if current?.id == id { setCurrent(selection.min { shownPlaces[$0]! < shownPlaces[$1]! }) }
        anchor = id
        grid?.selectionChanged(reveal: nil)
        count()
    }

    /// Shift: everything from where the selection began.
    func extend(to id: Int32) {
        guard let from = (anchor ?? current?.id).flatMap({ shownPlaces[$0] }), let to = shownPlaces[id] else {
            select(id)
            return
        }
        selection = Set((min(from, to)...max(from, to)).map { photo(at: $0).id })
        setCurrent(id)
        grid?.selectionChanged(reveal: id)
        count()
    }

    func selectAll() {
        guard !shown.isEmpty else { return }
        selection = Set(shown.map { photos[$0].id })
        if current == nil { setCurrent(photo(at: 0).id) }
        grid?.selectionChanged(reveal: nil)
        count()
    }

    /// Arrow keys. Stays at the first and the last photo.
    func move(by step: Int, extending: Bool = false) {
        guard !shown.isEmpty else { return }
        guard let id = current?.id, let place = shownPlaces[id] else { return select(photo(at: 0).id) }
        let target = place + step
        // up from the first row and down from the last one do nothing
        if !shown.indices.contains(target), abs(step) > 1 { return }
        let next = photo(at: min(max(target, 0), shown.count - 1)).id
        extending ? extend(to: next) : select(next)
    }

    private func setCurrent(_ id: Int32?) {
        let photo = id.flatMap { places[$0] }.map { photos[$0] }
        if photo?.id != current?.id { loadLarge(photo) }
        current = photo
    }

    // MARK: marks

    enum Mark {
        case stars(Int), label(Photo.Label)
        /// Rejects, or takes it back if all of them are rejected.
        case reject
    }

    /// A key or a menu: marks the selection, and one photo moves on to the next.
    func mark(_ mark: Mark) {
        guard !selection.isEmpty else { return }
        apply(mark, to: Array(selection), moving: movesOn && selection.count == 1)
    }

    /// A click under a photo: marks that one, or the selection it belongs to.
    func mark(_ mark: Mark, clicked id: Int32) {
        if !selection.contains(id) { select(id, reveal: false) }
        apply(mark, to: Array(selection), moving: false)
    }

    private func apply(_ mark: Mark, to ids: [Int32], moving: Bool) {
        let place = ids.compactMap { shownPlaces[$0] }.min() ?? 0
        let changes: Engine.Changes
        switch mark {
        case .stars(let stars): changes = engine.setStars(stars, of: ids)
        case .label(let label): changes = engine.setLabel(label, of: ids)
        case .reject:
            let all = ids.allSatisfy { places[$0].map { photos[$0].marks.rejected } ?? true }
            changes = engine.setRejected(!all, of: ids)
        }
        if !changes.isEmpty {
            steps = (steps.undo + 1, 0)
            onMarked()
        }
        if take(changes) { // some left the grid: go on with the one that took their place
            select(shown.isEmpty ? nil : photo(at: min(place, shown.count - 1)).id)
        } else if moving {
            move(by: 1)
        }
    }

    var canUndo: Bool { steps.undo > 0 }
    var canRedo: Bool { steps.redo > 0 }

    func undo() {
        guard canUndo else { return }
        steps = (steps.undo - 1, steps.redo + 1)
        returnTo(engine.undo())
    }

    func redo() {
        guard canRedo else { return }
        steps = (steps.undo + 1, steps.redo - 1)
        returnTo(engine.redo())
    }

    /// Show the marks that changed, and go to the photos they belong to.
    private func returnTo(_ changes: Engine.Changes) {
        take(changes)
        let ids = changes.map(\.id).filter { shownPlaces[$0] != nil }
        guard let first = ids.min(by: { shownPlaces[$0]! < shownPlaces[$1]! }) else { return }
        select(first)
        if ids.count > 1 {
            selection = Set(ids)
            grid?.selectionChanged(reveal: first)
            count()
        }
    }

    /// Returns whether photos came into the grid or left it.
    @discardableResult
    private func take(_ changes: Engine.Changes) -> Bool {
        var moved = false
        for (id, marks) in changes {
            guard let place = places[id] else { continue }
            moved = moved || photos[place].marks.rejected != marks.rejected && !showsRejected
            photos[place].marks = marks
            if current?.id == id { current = photos[place] }
        }
        if moved { filter() } else { grid?.refresh(changes.map(\.id)) }
        return moved
    }

    // MARK: import

    func chooseFolder() {
        guard isReady else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Import"
        panel.message = "Choose a folder. Its photos are added where they are: nothing is copied or changed."
        if panel.runModal() == .OK { panel.urls.forEach { importFolder($0.path) } }
    }

    func importFolder(_ path: String) {
        if importing?.finished ?? true {
            importing = ImportNews(folder: path)
            unreadable = []
        }
        engine.importFolder(path)
    }

    func stopImport() { engine.stopImport() }
    func closeImport() { importing = nil; unreadable = [] }

    private func imported(_ news: ImportNews) {
        add(news.photos)
        if current == nil, let first = shown.first { select(photos[first].id) }
        unreadable += news.problems
        var news = news
        news.photos = []
        importing = news
    }

    // MARK: the larger picture

    private let decoding = DispatchQueue(label: "large picture", qos: .userInteractive)
    private var ahead: [(id: Int32, image: CGImage)] = [] // the last few, and the next one

    private func loadLarge(_ photo: Photo?) {
        guard let photo else { large = nil; return }
        if let ready = ahead.first(where: { $0.id == photo.id }) {
            large = ready.image
        } else {
            // the small one until the large one is there
            if case .image(let small)? = thumbnails[photo.id] { large = small } else { large = nil }
            decode(photo)
        }
        if let place = shownPlaces[photo.id], place + 1 < shown.count {
            let next = self.photo(at: place + 1)
            if !ahead.contains(where: { $0.id == next.id }) { decode(next) }
        }
    }

    private func decode(_ photo: Photo) {
        decoding.async { [weak self] in
            // skip it if the selection has gone on in the meantime
            let wanted = DispatchQueue.main.sync { () -> Bool in
                guard let self, let current = self.current?.id, let place = self.shownPlaces[current] else { return false }
                return photo.id == current || self.shownPlaces[photo.id] == place + 1
            }
            guard wanted, case .image(let image) = Decoder.picture(of: photo, pixels: 800) else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.ahead = self.ahead.suffix(7) + [(photo.id, image)]
                if self.current?.id == photo.id { self.large = image }
            }
        }
    }
}
