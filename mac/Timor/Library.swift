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

/// The library as the window shows it: photos, views, selection, marks, filters
/// and imports.
@MainActor
final class Library: ObservableObject {
    enum Tab: String, CaseIterable {
        case culling = "Culling", adjust = "Adjust", edit = "Edit", export = "Export"
    }

    enum Mode: String, CaseIterable {
        case grid = "Grid", single = "Single", compare = "Compare", survey = "Survey"
    }

    let engine: Engine, editor: Editor
    private(set) lazy var strip = Filmstrip(library: self)
    private(set) lazy var queue = ExportQueue(self)
    let shelf = Shelf()
    let thumbnails = Thumbnails(), pictures = Pictures(), zoom = Zoom()

    @Published private(set) var isReady = false
    @Published private(set) var problem: String?
    @Published var tab = Tab.culling { didSet { if tab != oldValue { tabChanged() } } }
    @Published private(set) var mode = Mode.grid
    /// How many photos there are, are shown, are selected, are rejected, and are inside closed stacks.
    @Published private(set) var counts = (all: 0, shown: 0, selected: 0, rejected: 0, inside: 0)
    /// The photo in the sidebar, where the arrow keys start.
    @Published private(set) var current: Photo?
    @Published private(set) var large: CGImage?
    @Published private(set) var isCutOff = false
    /// Compare: what stays, and what it is compared with.
    @Published private(set) var favorite: Photo?
    @Published private(set) var challenger: Photo?
    @Published private(set) var survey: [Photo] = []
    @Published var showsPeaking = false { didSet { for all in [pictures, originals] { all.marks.peaking = showsPeaking }; refreshPictures() } }
    /// Single, Compare and Survey show the photos as the camera made them, without the changes from Adjust and Edit.
    @Published var showsOriginal = false { didSet { if showsOriginal != oldValue { showPictures(); refreshPictures() } } }
    /// Never the engine's pictures, which have the changes.
    private let originals = Pictures()
    var visiblePictures: Pictures { showsOriginal ? originals : pictures }
    @Published var movesOn = true { didSet { if movesOn != oldValue { save() } } }

    @Published var filter = Filter() { didSet { if filter != oldValue { filterChanged() } } }
    @Published private(set) var albums = SmartAlbums()
    /// What the user calls the color labels, by their numbers.
    @Published private(set) var labelNames: [Int: String] = [:]
    /// Which of folders, places and imports the filter bar shows.
    @Published var openLocation = Filter.Field.folder
    /// The colors are getting names, in the sidebar.
    @Published var isNamingLabels = false
    /// All tags with how many photos have them, and the ones used last.
    @Published private(set) var tags: [String: Int] = [:]
    @Published private(set) var recentTags: [String] = []
    /// What was just removed, until something else is done: whole photos, and versions of photos that are still there.
    @Published private(set) var removed = (photos: 0, versions: 0)

    /// While new versions of photos are being stored.
    @Published private(set) var isMaking = false
    /// The version of the current photo is about to get a name, in the tab where one asked for it.
    @Published var isNamingVersion = false

    /// The window for new names, while it is open.
    @Published var renaming: RenameModel?
    /// While files get other names.
    @Published private(set) var isRenaming = false {
        didSet { if !isRenaming { DispatchQueue.main.async { self.queue.go() } } } // it waits for the new names
    }
    /// What the last rename did, in words, and whether it can be undone from there.
    @Published private(set) var renamed: (words: String, canUndo: Bool)?
    /// The library is not shown before an interrupted rename is finished.
    private var renamer: Renamer?
    private(set) var patterns = NamePatterns()
    var onRenamed: (Renamer.Outcome) -> Void = { _ in } // for the measurements

    /// Which filters are open, and requests to type into the two fields.
    @Published var openFilter: FilterBar.Heading?
    /// The filters are about to get a name.
    @Published var isNaming = false
    @Published private(set) var finding = 0
    @Published private(set) var tagging = 0

    /// The import that runs or has just ended.
    @Published private(set) var importing: ImportNews?
    @Published private(set) var troubles: [(path: String, reason: String, isAdded: Bool)] = []

    /// The window for photos on a memory card, while it is open.
    @Published var choosing: CopyModel?
    /// The copy that runs or has just ended.
    @Published private(set) var copying: CopyNews?
    var isCopying: Bool { copying.map { $0.result == nil } ?? false }
    private var copier: Copier?

    /// The grid. It is told about every change, so it does not have to compare.
    weak var grid: GridView?
    var onMarked: () -> Void = {} // for the measurements

    private(set) var photos: [Photo] = []     // by folder and name
    /// The ones that match the filter, as places in photos. Of a closed stack only one.
    private(set) var shown: [Int] = []
    /// Where a photo that is shown is in its stack, and what is inside closed stacks, with the photo that is shown instead.
    private(set) var stackPlaces: [Int32: Stacks.Place] = [:], inside: [Int32: Int32] = [:]
    private var openStacks: Set<Int32> = []
    /// The one that Compare or Survey has opened.
    private var openedStack: Int32?
    /// Looks for shots that could be stacks, while its strip is there.
    @Published private(set) var finder: StackFinder?
    /// What it has found, for the grid: which photos would be one stack.
    private(set) var found: [Int32: Stacks.Place] = [:]
    private(set) var selection: Set<Int32> = []
    /// If several photos were selected in the grid, the other views stay with them.
    @Published private(set) var scope: [Int32]?
    private var places: [Int32: Int] = [:]    // where each photo is in photos
    private var shownPlaces: [Int32: Int] = [:]
    private var anchor: Int32?
    private var direction = 1                 // of the last step, for what is prepared
    private var matches: (Photo) -> Bool = { _ in true }
    /// What Cmd+Z takes back, the last one at the end. Marks have their own list
    /// in the engine, in the same order.
    private enum Step {
        case marks, rename(Int), edit(photo: Int32, before: Edits, after: Edits), looks(Int32)
        /// Also marks, but they stay in Adjust and Edit. With the photos new versions were made of.
        case versions(of: [Int32])
    }
    private var steps: (undo: [Step], redo: [Step]) = ([], [])
    private var data: URL?
    /// Survey shows no more than this: more would be too small to judge.
    static let mostInSurvey = 24

    // MARK: start and end

    init() {
        engine = Engine()
        editor = Editor(engine: engine)
    }

    func start(_ folders: Engine.Folders) {
        let data = URL(fileURLWithPath: folders.data)
        if let saved = try? Data(contentsOf: data.appendingPathComponent("app.json")),
           let settings = try? JSONDecoder().decode(Settings.self, from: saved) {
            movesOn = settings.movesOn
            recentTags = settings.recentTags
            labelNames = settings.labelNames ?? [:]
            renamesImports = settings.renamesImports ?? false
            copiesTo = settings.copiesTo
            subfolder = settings.subfolder ?? .usualFolder
            renamesCopies = settings.renamesCopies ?? false
            filter = settings.filter
            if let panels = settings.panels {
                editor.openPanels = Set(panels.compactMap(Editor.Panel.init) + (settings.knowsFrame == nil ? [.frame] : []))
            }
            if let scopes = settings.scopes { editor.scopes.restore(scopes.compactMap(Scopes.Kind.init)) }
            editor.scopes.restore(isApart: settings.scopesApart ?? false, frame: settings.scopesFrame)
            editor.showsStrip = settings.showsStrip ?? true
        }
        editor.onSettings = { [weak self] in self?.save() }
        editor.clipping.onChange.append { [weak self] in
            self?.pictures.marks.clipping = $0
            self?.originals.marks.clipping = $0
            self?.refreshPictures()
        }
        editor.scopes.onSettings = { [weak self] in self?.save() }
        editor.onTouched = { [weak self] in self?.takeKeys() }
        editor.onOpened = { [weak self] in self?.goOn() }
        editor.onStep = { [weak self] id, before, after in
            self?.push(.edit(photo: id, before: before, after: after))
        }
        editor.standIn = { [weak self] photo in
            if case .image(let image)? = self?.thumbnails[photo.id] { image } else { nil }
        }
        engine.onAdjusted = { [weak self] in self?.adjusted($0, $1, $2) }
        engine.onPasting = { [weak self] in self?.pasted($0) }
        albums = SmartAlbums(data.appendingPathComponent("smart-albums.json"))
        savedLooks = SavedLooks(data.appendingPathComponent("looks.json"))
        self.data = data
        patterns = NamePatterns(data.appendingPathComponent("name-patterns.json"))
        matches = filter.matcher()
        queue.open(folders)
        shelf.want = { [weak self] in self?.wantThumbnails($0) }
        engine.onStarted = { [weak self] error in
            guard let self else { return }
            if let error { problem = "The photo library can’t be opened: \(error)."; return }
            open(data)
        }
        engine.onImport = { [weak self] in self?.imported($0) }
        engine.onThumbnail = { [weak self] in self?.thumbnails.rendered($0, $1) }
        engine.onFull = { [weak self] in self?.pictures.rendered($0, $1) }
        engine.onUnsaved = { [weak self] id in
            guard let self, let place = places[id] else { return }
            problem = "The marks of \(photos[place].fullName) could not be stored. Is the disk full?"
        }
        zoom.onChange = { [weak self] in self?.pictures.isZoomed = $0; self?.originals.isZoomed = $0 }
        pictures.renderFull = { [weak self] in self?.engine.renderFull($0) }
        for all in [pictures, originals] {
            all.onChange = { [weak self] id in for view in self?.zoom.all ?? [] where view.photo?.id == id { view.refresh() } }
        }
        for path in [\Library.thumbnails.isUpToDate, \Library.pictures.isUpToDate, \Library.originals.isUpToDate] { self[keyPath: path] = { [weak self] in self?.isUpToDate($0) ?? true } }
        thumbnails.onStale = { [weak self] in self?.askForThumbnails() }
        thumbnails.render = { [weak self] in self?.engine.renderThumbnail($0, atLeast: $1) }
        thumbnails.onLoaded = { [weak self] ids in
            guard let self else { return }
            grid?.refresh(ids)
            if isEditing { strip.refresh(ids) } else if tab == .export { shelf.loaded.send(ids) }
            for view in zoom.all where ids.contains(view.photo?.id ?? 0) { view.refresh() }
            // until the large picture is there, or if there is none
            if large == nil || current?.edited ?? false, let current, ids.contains(current.id), case .image(let small)? = thumbnails[current.id] { large = small }
        }
        if !engine.start(folders) { problem = "The photo library can’t be opened: a folder is missing." }
    }

    private func open(_ data: URL) {
        let renamer = Renamer(data.appendingPathComponent("renames"))
        renamer.store = { [engine] in engine.setNames($0) }
        renamer.known = Dictionary(uniqueKeysWithValues: engine.library().map { ($0.id, $0.path) })
        let copier = Copier(data.appendingPathComponent("copies"))
        engine.between { [weak self, engine] in
            let outcomes = renamer.recover(), copies = copier.recover()
            for copy in copies where copy.outcome.waitsFor == nil {
                for file in copy.photos { _ = engine.add(file.to, original: file.original, imported: copy.record.imported) }
                copier.forget(copy.record.id)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.renamer = renamer
                self.copier = copier
                self.findLastRename()
                self.isReady = true
                self.add(self.engine.library())
                self.queue.start()
                if let first = self.shown.first { self.select(self.photos[first].id) }
                if let last = outcomes.last {
                    self.renamed = (outcomes.map(\.words).joined(separator: " "), last.failure == nil && last.waitsFor == nil && last.goal == .new)
                }
                // one that only had to be put in order needs no words
                if let last = copies.last(where: { $0.outcome.end != .done }) {
                    self.copying = CopyNews(card: last.record.card, place: Self.place(of: last.record), total: 0, all: 0, before: 0,
                                            result: last.outcome.words(Self.place(of: last.record)))
                }
            }
        }
    }

    private struct Settings: Codable {
        var movesOn: Bool, recentTags: [String], filter: Filter
        // these came later, so that older files do not have them
        var panels: [String]?, scopes: [String]?, showsStrip: Bool?
        /// Written since there is a Frame. It begins open.
        var knowsFrame: Bool?
        /// The scopes are in a window of their own, and where it was.
        var scopesApart: Bool?, scopesFrame: NSRect?
        var labelNames: [Int: String]?, renamesImports: Bool?
        var copiesTo: String?, subfolder: NamePattern?, renamesCopies: Bool?
    }

    private func save() {
        guard let data else { return }
        try? JSONEncoder().encode(Settings(movesOn: movesOn, recentTags: recentTags, filter: filter,
                                           panels: Editor.Panel.allCases.filter(editor.openPanels.contains).map(\.rawValue),
                                           scopes: editor.scopes.shown.map(\.rawValue), showsStrip: editor.showsStrip, knowsFrame: true,
                                           scopesApart: editor.scopes.isApart, scopesFrame: editor.scopes.frame,
                                           labelNames: labelNames, renamesImports: renamesImports,
                                           copiesTo: copiesTo, subfolder: subfolder, renamesCopies: renamesCopies))
            .write(to: data.appendingPathComponent("app.json"), options: .atomic)
    }

    func find() { openFilter = .text; finding += 1 }
    func typeTag() { if !selection.isEmpty { tagging += 1 } }

    /// Keys go to the photos again, not to a text field.
    func takeKeys() {
        guard let grid, let window = grid.window, window.firstResponder !== grid else { return }
        window.makeFirstResponder(grid)
    }

    // MARK: the list

    /// The versions of a photo are always next to each other.
    private func isBefore(_ a: Photo, _ b: Photo) -> Bool {
        if a.path == b.path { return a.version < b.version }
        let folders = a.folder.localizedStandardCompare(b.folder)
        if folders != .orderedSame { return folders == .orderedAscending }
        let names = a.name.localizedStandardCompare(b.name)
        return names == .orderedSame ? a.path < b.path : names == .orderedAscending
    }

    private func add(_ news: [Photo]) {
        guard !news.isEmpty else { return }
        // one can come twice in one import, first alone and then with its raw file: the last one counts
        var last: [Int32: Int] = [:]
        for (k, photo) in news.enumerated() { last[photo.id] = k }
        let all = last.count == news.count ? news : news.indices.filter { last[news[$0].id] == $0 }.map { news[$0] }
        for photo in all { places[photo.id].map { photos[$0] = photo } } // removed ones that came back
        let new = all.filter { places[$0.id] == nil }
        // an import adds in this order already, so this is mostly a check
        let ordered = zip(new, new.dropFirst()).allSatisfy { !isBefore($1, $0) }
        let sorted = ordered ? new : new.sorted(by: isBefore)
        if let last = photos.last, let first = sorted.first, isBefore(first, last) {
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
        if all.contains(where: { !$0.marks.tags.isEmpty }) { countTags() }
        findVersions()
        findPairs()
        arrange()
    }

    private func filterChanged() {
        matches = filter.matcher()
        save()
        arrange()
        if finder?.isPart == false { startStacking() } // among what is shown now
    }

    /// The photos that arrow keys go through, in order.
    private var lane: [Int32] {
        if let scope, mode != .grid { return scope.filter { shownPlaces[$0] != nil } }
        return shown.map { photos[$0].id }
    }

    /// Apply the filter, put the stacks together, and go on with a neighbor if the current photo is gone.
    private func arrange() {
        let before = lane, stacksBefore = stackPlaces
        let matching = photos.indices.filter { matches(photos[$0]) || staying.contains(photos[$0].id) && !photos[$0].isHidden }
        let arranged = Stacks.arrange(matching, of: photos, open: openStacks)
        (shown, stackPlaces, inside) = (arranged.shown, arranged.places, arranged.inside)
        shownPlaces = Dictionary(uniqueKeysWithValues: shown.indices.map { (photos[shown[$0]].id, $0) })
        func near(_ id: Int32, except other: Int32? = nil) -> Int32? {
            let at = before.firstIndex(of: id) ?? 0
            func isThere(_ id: Int32) -> Bool { shownPlaces[id] != nil && id != other }
            return before[at...].first(where: isThere) ?? before[..<at].last(where: isThere)
        }
        if mode == .compare {
            if let old = favorite, shownPlaces[old.id] == nil {
                let new = challenger.flatMap { shownPlaces[$0.id] == nil ? near($0.id) : $0.id } ?? near(old.id)
                favorite = new.map(photo)
                if challenger?.id == new { challenger = new.flatMap { near($0, except: $0) }.map(photo) }
            }
            if let old = challenger, shownPlaces[old.id] == nil { challenger = near(old.id, except: favorite?.id).map(photo) }
        }
        /// If it was on top of a closed stack: the photo that is there now.
        func successor(_ id: Int32) -> Int32? {
            guard let place = stacksBefore[id], !place.isOpen else { return nil }
            return shown.first { photos[$0].marks.stack == place.stack }.map { photos[$0].id }
        }
        let left = Set(selection.compactMap(standIn))
        if let old = current, shownPlaces[old.id] == nil {
            // its stack was closed; or another version of it, if this one was removed
            let next = mode == .compare ? (challenger ?? favorite)?.id
                : inside[old.id] ?? rawFile(of: old.id) ?? otherVersion(of: old.id) ?? successor(old.id) ?? near(old.id) ?? lane.first
            selection = next.map { inside[old.id] != nil ? left.union([$0]) : [$0] } ?? []
            anchor = next
            setCurrent(next)
            grid?.reload()
            grid?.selectionChanged(reveal: next)
        } else {
            selection = left
            grid?.reload()
            if current == nil, let first = shown.first { select(photos[first].id) }
        }
        count()
        showPictures()
        if isEditing { reloadStrip() } else if tab == .export { shelf.ask() }
    }

    private func count() {
        let there = photos.lazy.filter { !$0.isHidden }
        let new = (all: there.count, shown: shown.count, selected: selection.count, rejected: there.filter(\.marks.rejected).count, inside: inside.count)
        if new != counts { counts = new }
    }

    /// The photo at this place in the grid.
    func photo(at place: Int) -> Photo { photos[shown[place]] }
    func place(of id: Int32) -> Int? { shownPlaces[id] }
    private func photo(_ id: Int32) -> Photo { photos[places[id]!] }
    var selected: [Photo] { selection.compactMap { places[$0] }.sorted().map { photos[$0] } }

    /// Where the current photo is among those the arrow keys go through.
    var position: (place: Int, count: Int)? {
        if scope == nil || mode == .grid { return current.flatMap { shownPlaces[$0.id] }.map { ($0 + 1, shown.count) } }
        let lane = lane
        return current.flatMap { lane.firstIndex(of: $0.id) }.map { ($0 + 1, lane.count) }
    }

    /// The values photos have in this field, counted once for each change.
    func choices(_ field: Filter.Field) -> [(value: String, count: Int)] {
        if choicesFor.filter != filter || choicesFor.revision != revision { choicesFor = (filter, revision, [:]) }
        if let known = choicesFor.values[field] { return known }
        let new = filter.choices(field, photos)
        choicesFor.values[field] = new
        return new
    }
    private var choicesFor: (filter: Filter, revision: Int, values: [Filter.Field: [(value: String, count: Int)]]) = (Filter(), -1, [:])
    private var revision = 0

    // MARK: views

    func show(_ new: Mode) {
        guard new != mode, isReady else { return }
        let old = mode
        if old == .grid {
            if new == .compare || new == .survey, selection.count == 1, let place = selection.first.flatMap({ stackPlaces[$0] }), !place.isOpen {
                // a closed stack: its photos
                openedStack = place.stack
                openStacks.insert(place.stack)
                arrange()
                scope = shown.map { photos[$0].id }.filter { stackPlaces[$0]?.stack == place.stack }
            } else if selection.count > 1 {
                scope = shown.map { photos[$0].id }.filter(selection.contains)
            }
        }
        if new == .grid {
            if let scope { selection = Set(scope.filter { shownPlaces[$0] != nil }) }
            scope = nil
        }
        mode = new
        let active = current?.id
        if new == .survey {
            if scope == nil { scope = old == .compare ? [favorite?.id, challenger?.id].compactMap { $0 } : active.map { [$0] } ?? [] }
        } else if new == .compare {
            if (scope?.count ?? 2) < 2 { scope = nil }
            let lane = lane
            // from the grid: the first one that was selected; else what one was looking at
            favorite = (old == .grid && scope != nil ? lane.first : active ?? lane.first).map(photo)
            let at = favorite.flatMap { lane.firstIndex(of: $0.id) } ?? 0
            challenger = (at + 1 < lane.count ? lane[at + 1] : at > 0 ? lane[at - 1] : nil).map(photo)
        }
        if new != .grid {
            select(new == .compare ? (challenger ?? favorite)?.id : active ?? lane.first)
        } else {
            favorite = nil
            challenger = nil
            if let stack = openedStack {
                openedStack = nil
                openStacks.remove(stack)
                arrange()
            }
            grid?.selectionChanged(reveal: active.flatMap(standIn))
            count()
        }
        if old == .grid { zoom.set(nil) }
        showPictures()
        takeKeys()
    }

    /// Single and Compare go through all photos again, not only the selected ones.
    func leaveScope() {
        scope = nil
        showPictures()
        if isEditing { // out of the selected ones
            selection = current.map { [$0.id] } ?? []
            anchor = current?.id
            grid?.selectionChanged(reveal: nil)
            count()
            reloadStrip()
        }
    }

    func removeFromSurvey(_ id: Int32) {
        let before = lane, at = before.firstIndex(of: id) ?? 0
        scope?.removeAll { $0 == id }
        if selection.contains(id) || current?.id == id {
            let left = lane
            select(left.isEmpty ? nil : left[min(at, left.count - 1)])
        }
        showPictures()
    }

    func makeFavorite() {
        guard mode == .compare, let new = challenger, let old = favorite else { return }
        favorite = new
        // on with the one after it, or back to the old favorite if it was the last
        let lane = lane, at = lane.firstIndex(of: new.id) ?? 0
        let next: Int32 = lane[at...].dropFirst().first(where: { $0 != old.id }) ?? old.id
        challenger = photo(next)
        select(next)
    }

    /// Which large pictures are on screen, and which come next.
    private func showPictures() {
        revision += 1
        if tab != .culling || mode == .grid { // nobody sees them, and Adjust needs the graphics processor
            if showsOriginal { showsOriginal = false }
            originals.forgetAll()
        }
        if tab != .culling { return pictures.forgetAll() }
        switch mode {
        case .grid: pictures.forgetAll()
        case .single:
            pictures.want(current.map { [$0] } ?? [], ahead: neighbors(current?.id, [direction, 2 * direction, -direction, 3 * direction]))
        case .compare:
            pictures.want([favorite, challenger].compactMap { $0 }, ahead: neighbors(challenger?.id, [direction, 2 * direction, -direction]))
        case .survey:
            let new = Array(lane.prefix(Self.mostInSurvey)).map(photo)
            if new.map(\.id) != survey.map(\.id) || new.map(\.marks) != survey.map(\.marks) || new.map(\.hasVersions) != survey.map(\.hasVersions) { survey = new }
            pictures.want(survey, ahead: [])
        }
        if mode != .survey, !survey.isEmpty { survey = [] }
        guard mode != .grid else { return }
        if showsOriginal {
            let now = mode == .survey ? survey : mode == .compare ? [favorite, challenger].compactMap { $0 } : current.map { [$0] } ?? []
            originals.want(now.map { var photo = $0; photo.edited = false; return photo }, ahead: [])
        } else {
            originals.forgetAll()
        }
    }

    private func neighbors(_ id: Int32?, _ steps: [Int]) -> [Photo] {
        let lane = lane
        guard let at = id.flatMap({ lane.firstIndex(of: $0) }) else { return [] }
        return steps.compactMap { lane.indices.contains(at + $0) ? photo(lane[at + $0]) : nil }.filter { $0.id != favorite?.id }
    }

    private func refreshPictures() { zoom.all.forEach { $0.refresh() } }

    // MARK: selection

    func select(_ id: Int32?, reveal: Bool = true) {
        if mode == .compare, let id, id != favorite?.id, id != challenger?.id { challenger = photo(id) }
        selection = id.map { [$0] } ?? []
        anchor = id
        setCurrent(id)
        grid?.selectionChanged(reveal: reveal ? id : nil)
        count()
        if mode != .grid { showPictures() }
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
        if isEditing, current != nil {
            selection = Set(stripPhotos)
            grid?.selectionChanged(reveal: nil)
            strip.selectionChanged()
            return count()
        }
        guard !shown.isEmpty, mode == .grid || mode == .survey else { return }
        selection = Set(lane)
        if current == nil { setCurrent(lane.first) }
        grid?.selectionChanged(reveal: nil)
        count()
    }

    /// Arrow keys. Stays at the first and the last photo.
    func move(by step: Int, extending: Bool = false) {
        guard !shown.isEmpty, step != 0 else { return }
        direction = step > 0 ? 1 : -1
        if mode == .grid {
            guard let id = current?.id, let place = shownPlaces[id] else { return select(photo(at: 0).id) }
            let target = place + step
            // up from the first row and down from the last one do nothing
            if !shown.indices.contains(target), abs(step) > 1 { return }
            let next = photo(at: min(max(target, 0), shown.count - 1)).id
            extending ? extend(to: next) : select(next)
        } else {
            // in Compare this is always about the challenger
            let lane = lane.filter { mode != .compare || $0 != favorite?.id }
            let from = mode == .compare ? challenger?.id : current?.id
            guard let at = from.flatMap({ lane.firstIndex(of: $0) }) else { return select(lane.first) }
            select(lane[min(max(at + direction, 0), lane.count - 1)])
        }
    }

    private func setCurrent(_ id: Int32?) {
        let photo = id.flatMap { places[$0] }.map { photos[$0] }
        let isOther = photo?.id != current?.id
        if isOther {
            if showsOriginal, mode == .single { showsOriginal = false } // as in Adjust
            loadLarge(photo)
            isCutOff = photo.map { $0.isRaw && Engine.isCutOff($0.path) } ?? false
        }
        current = photo
        if isOther { lockEditor() }
        if isOther, isEditing {
            editor.show(photo)
            strip.currentChanged()
        }
    }

    // MARK: Adjust and Edit

    /// One photo is open, for all of it or for parts of it.
    var isEditing: Bool { tab == .adjust || tab == .edit }

    /// Photos that would be filtered out by what happened to them in Adjust stay
    /// until one leaves it, so that nothing jumps.
    private var staying: Set<Int32> = []
    private(set) var stripPhotos: [Int32] = []
    /// If the row has only the photos that were selected.
    @Published private(set) var stripIsPart = false

    private func tabChanged() {
        if isEditing {
            reloadStrip()
        } else if !staying.isEmpty {
            staying = []
            arrange()
        }
        editor.setVisible(isEditing, current, areas: tab == .edit)
        showPictures()
        askForThumbnails()
        takeKeys()
    }

    /// Several selected photos stay together here as they do in Single.
    private func reloadStrip() {
        let part = scope ?? (selection.count > 1 ? shown.map { photos[$0].id }.filter(selection.contains) : nil)
        stripPhotos = part?.filter { shownPlaces[$0] != nil } ?? shown.map { photos[$0].id }
        if stripIsPart != (part != nil) { stripIsPart = part != nil }
        strip.reload(stripPhotos)
    }

    var stripPosition: (place: Int, count: Int)? {
        current.flatMap { stripPhotos.firstIndex(of: $0.id) }.map { ($0 + 1, stripPhotos.count) }
    }

    /// Another photo in Adjust. If several are selected they stay selected.
    func goTo(_ id: Int32) {
        guard id != current?.id else { return }
        if selection.count > 1, selection.contains(id) {
            setCurrent(id)
            grid?.selectionChanged(reveal: id)
            if mode != .grid { showPictures() }
        } else {
            select(id)
        }
    }

    func step(by step: Int) {
        guard let at = stripPosition?.place, stripPhotos.indices.contains(at - 1 + step) else { return }
        goTo(stripPhotos[at - 1 + step])
    }

    /// Width and height as the photo shows. The file knows nothing of a crop.
    func shape(of photo: Photo) -> CGSize {
        if photo.edited, case .image(let image)? = thumbnails[photo.id] { return CGSize(width: image.width, height: image.height) }
        let turned = photo.orientation >= 5
        return CGSize(width: max(turned ? photo.height : photo.width, 1), height: max(turned ? photo.width : photo.height, 1))
    }

    private func askForThumbnails() {
        switch tab {
        case .adjust, .edit: strip.reload(stripPhotos)
        case .export: shelf.ask()
        default: grid?.reload()
        }
    }
    func wantThumbnails(_ ids: [Int32]) { thumbnails.want(ids.compactMap { places[$0] }.map { photos[$0] }) }
    func isRejected(_ id: Int32) -> Bool { places[id].map { photos[$0].marks.rejected } ?? false }
    func name(of id: Int32) -> String { places[id].map { photos[$0].fullName } ?? "" }

    /// The engine has stored a photo's adjustments.
    private func adjusted(_ id: Int32, _ isEdited: Bool, _ error: String?) {
        if isPasting, error == nil { return gather(id, isEdited) }
        guard let place = places[id] else { return }
        if let error { problem = "The changes to \(photos[place].fullName) could not be stored: \(error). Is the disk full?" }
        if photos[place].edited != isEdited {
            photos[place].edited = isEdited
            for path in [\Library.current, \.favorite, \.challenger] where self[keyPath: path]?.id == id { self[keyPath: path] = photos[place] }
            revision += 1
            if isEditing { staying.insert(id) } else if matches(photos[place]) != (standIn(id) != nil) { arrange() }
        }
        thumbnails.renew(photos[place])
        pictures.forget(id)
        showPictures()
        ahead.removeAll { $0.id == id }
        if current?.id == id, !isEdited { loadLarge(photos[place]) }
    }

    // MARK: looks

    struct CopiedLook {
        let name: String, text: String
        /// One bit for each panel: those with changes, and those to paste.
        let changed: UInt32
        var panels: UInt32

        /// Frame is mostly about one photo only.
        init(name: String, text: String) {
            (self.name, self.text) = (name, text)
            changed = Engine.panels(of: text)
            panels = changed & ~Editor.Panel.frame.bit
        }
    }

    struct Applying {
        enum Kind { case paste, reset, undo, redo }
        let kind: Kind, step: Int32
        /// Of a saved look.
        var name: String?
        var done = 0, total: Int, changed = 0
        var problems: [(name: String, reason: String)] = []
        var finished = false
    }

    @Published var look: CopiedLook?
    /// Looks that are on their way to photos, or what became of them.
    @Published private(set) var applying: Applying?
    var isPasting: Bool { applying?.finished == false }
    /// Until these have theirs, nothing else can be changed in them.
    private var waitForLook: Set<Int32> = [] { didSet { lockEditor() } }
    private func lockEditor() {
        let locks = current.map { waitForLook.contains($0.id) } ?? false
        if editor.isLocked != locks { editor.isLocked = locks }
    }

    func copyLook() {
        guard let current else { return }
        editor.end()
        look = CopiedLook(name: current.fullName, text: engine.copyLook(of: current.id))
    }

    var canPaste: Bool { look.map { $0.panels != 0 } ?? false && canApply }
    /// Whether the selected photos can get another look now.
    var canApply: Bool { !selection.isEmpty && !isPasting && !isRenaming && !isMaking }
    var canReset: Bool { canApply && photos(selection).contains(where: \.edited) }
    private func photos(_ ids: Set<Int32>) -> [Photo] { ids.compactMap { places[$0].map { photos[$0] } } }

    /// To all selected photos, as one step.
    func pasteLook() { if canPaste, let look { apply(look.text, look.panels, .paste) } }
    func resetLooks() { if canApply { apply("", Editor.Panel.allCases.reduce(0) { $0 | $1.bit }, .reset) } }

    private func apply(_ text: String, _ panels: UInt32, _ kind: Applying.Kind, name: String? = nil) {
        editor.end()
        // what one sees first
        let ids = selection.sorted { a, b in
            if a == current?.id || b == current?.id { return a == current?.id && b != a }
            return (places[a] ?? 0) < (places[b] ?? 0)
        }
        guard !ids.isEmpty else { return }
        closeNotice()
        let step = engine.pasteLook(text, panels, to: ids)
        push(.looks(step))
        applying = Applying(kind: kind, step: step, name: name, total: ids.count)
        waitForLook = Set(ids)
    }

    private func restoreLooks(_ step: Int32, _ kind: Applying.Kind) {
        closeNotice()
        applying = Applying(kind: kind, step: step, total: 0)
        if let current { waitForLook = [current.id] } // it may be one of them
        engine.restoreLooks(step, after: kind == .redo)
    }

    func stopPasting() { nextLook = nil; engine.stopPasting() }

    // MARK: saved looks

    enum LooksPopover { case save, list }

    @Published private(set) var savedLooks = SavedLooks()
    /// What is open at the buttons for looks.
    @Published var openLooks: LooksPopover? { didSet { if openLooks == nil, oldValue != nil { deletedLook = nil; takeKeys() } } }
    /// The one that gets a name, and the name it begins with.
    @Published var newLook: CopiedLook?
    private(set) var newLookName = ""
    /// Until the list is closed it can come back.
    @Published private(set) var deletedLook: (name: String, look: SavedLooks.Look)?
    /// Somebody chose another one before the last one was applied.
    private var nextLook: String?

    /// Without spaces at the ends, and never two in a row.
    static func cleaned(_ name: String) -> String { name.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    func startSavingLook(_ name: String = "") {
        guard let current else { return }
        editor.end()
        newLook = CopiedLook(name: current.fullName, text: engine.copyLook(of: current.id))
        newLookName = name
        openLooks = .save
    }

    /// Returns whether it is on the disk.
    func saveLook(_ name: String) -> Bool {
        guard let newLook else { return false }
        var all = savedLooks.looks
        all[Self.cleaned(name)] = SavedLooks.Look(newLook)
        guard savedLooks.set(all) else { return false }
        openLooks = nil
        return true
    }

    /// To all selected photos, as one step.
    func applyLook(_ name: String) {
        if isPasting { nextLook = name; return }
        if canApply, let look = savedLooks[name] { apply(look.text, look.bits, .paste, name: name) }
    }

    /// Returns what is wrong with the name, if anything.
    func renameLook(_ old: String, _ new: String) -> String? {
        let new = Self.cleaned(new)
        guard new != old, let look = savedLooks[old] else { return nil }
        if savedLooks[new] != nil { return "There is a look with this name already." }
        var all = savedLooks.looks
        all[old] = nil
        all[new] = look
        return savedLooks.set(all) ? nil : "The name could not be stored. Is the disk full?"
    }

    func deleteLook(_ name: String) {
        var all = savedLooks.looks
        guard let look = all.removeValue(forKey: name), savedLooks.set(all) else { return }
        deletedLook = (name, look)
    }

    func bringLookBack() {
        guard let (name, look) = deletedLook else { return }
        var all = savedLooks.looks
        if all[name] == nil { all[name] = look }
        if savedLooks.set(all) { deletedLook = nil }
    }

    private func pasted(_ news: Pasting) {
        guard var now = applying, now.step == news.step, !now.finished else { return }
        if let open = news.open, news.photo == editor.opened?.id { editor.take(open) }
        if news.photo != 0 { waitForLook.remove(news.photo) }
        (now.done, now.total, now.changed) = (news.done, news.total, news.changed)
        if let problem = news.problem { now.problems.append((name(of: news.photo), problem)) }
        now.finished = news.finished
        guard news.finished else { applying = now; return }
        waitForLook = []
        let isStep = now.kind == .paste || now.kind == .reset
        if isStep, now.changed == 0 { // nothing to undo
            steps.undo.removeAll { if case .looks(now.step) = $0 { true } else { false } }
            engine.forgetLooks(now.step)
        }
        // where one sees the change there is nothing more to say
        applying = now.problems.isEmpty && (!isStep || now.total == 1 && now.changed == 1) ? nil : now
        onPasted(now)
        if let next = nextLook { nextLook = nil; applyLook(next) }
    }
    var onPasted: (Applying) -> Void = { _ in } // for the measurements

    /// Many photos with other adjustments: put them together.
    private var settled: [Int32: Bool] = [:]

    private func gather(_ id: Int32, _ isEdited: Bool) {
        if settled.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.settle() } }
        settled[id] = isEdited
    }

    private func settle() {
        let all = settled.compactMap { id, isEdited in places[id].map { (id, $0, isEdited) } }
        settled = [:]
        var moved = false
        for (id, place, isEdited) in all where photos[place].edited != isEdited {
            photos[place].edited = isEdited
            for path in [\Library.current, \.favorite, \.challenger] where self[keyPath: path]?.id == id { self[keyPath: path] = photos[place] }
            if isEditing { staying.insert(id) } else { moved = moved || matches(photos[place]) != (standIn(id) != nil) }
        }
        revision += 1
        if moved { arrange() }
        let ids = Set(all.map(\.0))
        ids.forEach { pictures.forget($0) }
        ahead.removeAll { ids.contains($0.id) }
        thumbnails.renew(photos(ids))
        showPictures()
        if let current, ids.contains(current.id), !current.edited { loadLarge(current) }
    }

    /// Cmd or Shift and a click in the row of photos: that one gets selected too, while this one stays open.
    func addToOpen(_ id: Int32, upTo: Bool) {
        guard let current, id != current.id else { return }
        if upTo, let from = stripPhotos.firstIndex(of: current.id), let to = stripPhotos.firstIndex(of: id) {
            selection = Set(stripPhotos[min(from, to)...max(from, to)])
        } else if selection.remove(id) == nil {
            selection.formUnion([current.id, id])
        }
        grid?.selectionChanged(reveal: nil)
        strip.selectionChanged()
        count()
    }

    // MARK: Export

    var allShown: [Photo] { shown.map { photos[$0] } }
    func photo(with id: Int32) -> Photo? { places[id].map { photos[$0] } }
    /// Whether this is a photo's file.
    func has(_ path: String) -> Bool {
        let key = RenameSource.key(path)
        return photos.contains { RenameSource.key($0.path) == key }
    }

    /// There is a file of this photo now.
    func exported(_ id: Int32) {
        guard let place = places[id] else { return }
        engine.setExported(id)
        guard !photos[place].exported else { return }
        photos[place].exported = true
        for path in [\Library.current, \.favorite, \.challenger] where self[keyPath: path]?.id == id { self[keyPath: path] = photos[place] }
        revision += 1
        if tab == .culling { if matches(photos[place]) != (standIn(id) != nil) { arrange() } } else { staying.insert(id) }
    }

    /// Undos that were asked for while the last one waited for its photo, or while a new version was made.
    private var waiting: [() -> Void] = []

    private func goOn() {
        while !waiting.isEmpty, !editor.isWaiting, !isMaking { waiting.removeFirst()() }
    }

    /// Back or forward to other adjustments, in the tab where one can see it.
    private func restore(_ edits: Edits, from old: Edits, of id: Int32) {
        guard places[id] != nil else { return }
        let right: Tab = edits.areas != old.areas || edits.retouch != old.retouch ? .edit : .adjust
        if tab != right { tab = right }
        editor.restore(edits, of: id)
        if inside[id] != nil { open([photo(id).marks.stack]) }
        if current?.id != id {
            if stripPhotos.contains(id) { goTo(id) } else { select(id) }
        }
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

    /// A click on a photo's marks: that one, or the selection it belongs to.
    func mark(_ mark: Mark, clicked id: Int32) {
        if !selection.contains(id) { select(id, reveal: false) }
        apply(mark, to: Array(selection), moving: false)
        takeKeys()
    }

    private func apply(_ mark: Mark, to ids: [Int32], moving: Bool) {
        let changes: Engine.Changes
        switch mark {
        case .stars(let stars): changes = engine.setStars(stars, of: ids)
        case .label(let label): changes = engine.setLabel(label, of: ids)
        case .reject:
            let all = ids.allSatisfy { places[$0].map { photos[$0].marks.rejected } ?? true }
            changes = engine.setRejected(!all, of: ids)
        }
        step(changes)
        let before = current?.id
        direction = 1
        take(changes) // goes on by itself if the photo is filtered out now
        if moving, current?.id == before, mode != .compare || before != favorite?.id { move(by: 1) }
    }

    /// One more step to undo.
    private func step(_ changes: Engine.Changes) {
        guard !changes.isEmpty else { return }
        push(.marks)
        closeNotice()
        onMarked()
    }

    /// Give the selected photos a tag, or take it from them.
    func tag(_ name: String, _ on: Bool) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !selection.isEmpty else { return }
        // the same word in other letters is the same tag
        let known = tags.keys.first { Filter.folded($0) == Filter.folded(name) } ?? name
        let changes = engine.setTag(known, on, of: Array(selection))
        step(changes)
        take(changes)
        if on {
            recentTags = Array(([known] + recentTags.filter { $0 != known }).prefix(8))
            save()
        }
    }

    /// How many of the selected photos have each tag.
    var selectedTags: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for photo in selected { for tag in photo.marks.tags { counts[tag, default: 0] += 1 } }
        return counts.map { ($0.key, $0.value) }.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }

    private func countTags() {
        var new: [String: Int] = [:]
        for photo in photos where !photo.isHidden { for tag in photo.marks.tags { new[tag, default: 0] += 1 } }
        if new != tags { tags = new }
    }

    /// Out of the library: only the selected versions, or the whole photos. Nothing happens to the files.
    func removeSelected(allVersions: Bool = false) {
        remove(allVersions ? allVersionsOfSelected : selection)
    }
    private var allVersionsOfSelected: Set<Int32> { Set(selected.flatMap(versions(of:)).map(\.id)) }
    /// Whether some of the selected photos have versions that are not selected.
    var leavesVersions: Bool { !allVersionsOfSelected.isSubset(of: selection) }

    func remove(_ ids: Set<Int32>) {
        guard !ids.isEmpty else { return }
        let changes = engine.remove(Array(ids.union(partners(goingWith: ids))))
        guard !changes.isEmpty else { return }
        push(isEditing ? .versions(of: []) : .marks)
        closeNotice()
        onMarked()
        take(changes)
        let gone = photos(Set(changes.map(\.id))).filter { !$0.isPaired }, whole = gone.filter { versions(of: $0).isEmpty }
        removed = (Set(whole.map(\.path)).count, gone.count - whole.count)
        takeKeys()
    }

    // MARK: raw files with a JPEG or HEIF

    /// The hidden JPEGs and HEIFs, by the path without an ending that they have in common with their raw files.
    private var partners: [String: [Int32]] = [:]

    /// Which raw files have one.
    private func findPairs() {
        partners = Dictionary(grouping: photos.lazy.filter(\.isPaired), by: { RenameSource.stem($0.path) }).mapValues { $0.map(\.id) }
        var changed: Set<Int32> = []
        for place in photos.indices where photos[place].isRaw {
            let ending = partners.isEmpty ? "" : Set((partners[RenameSource.stem(photos[place].path)] ?? []).map { RenameSource.ending(photo($0).name) }).sorted().joined(separator: " + ")
            if photos[place].pairedWith != ending { photos[place].pairedWith = ending; changed.insert(photos[place].id) }
        }
        for path in [\Library.current, \.favorite, \.challenger] { if let id = self[keyPath: path]?.id, changed.contains(id) { self[keyPath: path] = photo(id) } }
    }

    /// Those that leave the library with these photos, because no version of the raw file stays.
    private func partners(goingWith ids: Set<Int32>) -> Set<Int32> {
        Set(photos(ids).filter { $0.isRaw && versions(of: $0).allSatisfy { ids.contains($0.id) } }.flatMap { partners[RenameSource.stem($0.path)] ?? [] })
    }

    /// If this was a photo of its own until its raw file came: that one.
    private func rawFile(of id: Int32) -> Int32? {
        guard let partner = self.photo(with: id), partner.isPaired else { return nil }
        let stem = RenameSource.stem(partner.path)
        return shown.first { photos[$0].isRaw && RenameSource.stem(photos[$0].path) == stem }.map { photos[$0].id }
    }

    // MARK: versions

    /// Which photos have others with the same file. arrange() shows it.
    private func findVersions() {
        let paths = Set(photos.lazy.filter { $0.version > 0 && !$0.marks.removed }.map(\.path))
        var counts: [String: Int] = [:]
        if !paths.isEmpty { for photo in photos where !photo.marks.removed && paths.contains(photo.path) { counts[photo.path, default: 0] += 1 } }
        var changed: [Int32] = []
        for place in photos.indices where photos[place].hasVersions || !counts.isEmpty {
            let has = counts[photos[place].path] ?? 0 > 1
            if photos[place].hasVersions != has { photos[place].hasVersions = has; changed.append(photos[place].id) }
        }
        for path in [\Library.current, \.favorite, \.challenger] { if let id = self[keyPath: path]?.id, changed.contains(id) { self[keyPath: path] = photo(id) } }
    }

    /// All versions that are in the library, the first one first, this one included.
    func versions(of photo: Photo) -> [Photo] {
        guard let place = places[photo.id] else { return [] }
        var first = place, last = place
        while first > 0, photos[first - 1].path == photo.path { first -= 1 }
        while last + 1 < photos.count, photos[last + 1].path == photo.path { last += 1 }
        return photos[first...last].filter { !$0.marks.removed }
    }

    /// If this one was removed: the one before it, or after it if it was the first.
    private func otherVersion(of id: Int32) -> Int32? {
        guard let photo = self.photo(with: id), photo.marks.removed else { return nil }
        let there = versions(of: photo).filter { shownPlaces[$0.id] != nil }
        return (there.last { $0.version < photo.version } ?? there.first)?.id
    }

    var canMakeVersion: Bool { isReady && canApply && renaming == nil && tab != .export }

    /// One more version of every selected photo, which begins as the photo is now, and on with the new ones.
    func newVersion() {
        guard canMakeVersion else { return }
        editor.end()
        closeNotice()
        isMaking = true
        let old = selected.filter { !$0.marks.removed }
        engine.newVersions(of: old.map(\.id)) { [weak self] in self?.made($0, of: old) }
    }

    private func made(_ new: [Photo], of old: [Photo]) {
        isMaking = false
        defer { onMade(new); goOn() }
        if new.count < old.count {
            let left = old.count - new.count
            problem = "\(left == 1 ? "1 new version" : "\(left.formatted()) new versions") could not be stored. Is the disk full?"
        } else {
            for (old, new) in zip(old, new) { thumbnails.copy(old.id, to: new.id) }
        }
        guard !new.isEmpty else { return }
        push(.versions(of: old.map(\.id)))
        // the filters may be about what a new version does not have yet, such as an exported file
        for photo in new where !matches(photo) { staying.insert(photo.id) }
        // and it would not be seen inside the closed stack of its photo
        openStacks.formUnion(new.map(\.marks.stack).filter { $0 != 0 })
        add(new)
        addToScope(new)
        choose(new.map(\.id), first: new.first { $0.path == current?.path }?.id)
    }
    var onMade: ([Photo]) -> Void = { _ in } // for the measurements

    /// The views that show only some photos show these too, next to the other versions.
    private func addToScope(_ new: [Photo]) {
        guard var all = scope else { return }
        for photo in new where !all.contains(photo.id) {
            if let at = all.lastIndex(where: { self.photo(with: $0)?.path == photo.path }) { all.insert(photo.id, at: at + 1) }
        }
        if all != scope { scope = all }
    }

    /// Selects these, in every tab and view.
    private func choose(_ ids: [Int32], first: Int32? = nil) {
        guard let first = first ?? ids.min(by: { places[$0] ?? 0 < places[$1] ?? 0 }) else { return }
        if let scope, mode != .grid, !scope.contains(first), mode != .survey { leaveScope() }
        select(first)
        if ids.count > 1, isEditing || mode == .grid || mode == .survey {
            selection = Set(ids.filter { isEditing || mode == .grid || scope?.contains($0) ?? false }).union([first])
            grid?.selectionChanged(reveal: first)
            count()
        }
        if isEditing { reloadStrip() }
    }

    /// Another version of the photo, also one that the filters hide.
    func showVersion(_ id: Int32) {
        guard let photo = self.photo(with: id), !photo.marks.removed, id != current?.id else { return }
        if shownPlaces[id] == nil {
            staying.insert(id)
            if photo.marks.stack != 0 { openStacks.insert(photo.marks.stack) }
            arrange()
        }
        addToScope([photo])
        if isEditing, stripPhotos.contains(id) { goTo(id) } else { choose([id]) }
        takeKeys()
    }

    /// Returns what is wrong with the name, if anything. Without one it is called by its number again.
    func nameVersion(_ name: String, of id: Int32) -> String? {
        guard let photo = self.photo(with: id) else { return nil }
        let name = Self.cleaned(name)
        if name.utf8.count > 60 { return "This name is too long." }
        // exported files have the names of the versions in theirs
        var new = photo
        new.marks.version = name
        func key(_ photo: Photo) -> String { RenameSource.key(Recipe.ending(for: photo)) }
        if let other = versions(of: photo).first(where: { $0.id != id && (key($0) == key(new) || RenameSource.key($0.versionWords ?? "") == RenameSource.key(new.versionWords ?? "")) }) {
            return "There is already a version called “\(other.versionWords ?? name)”."
        }
        let changes = engine.nameVersion(name, of: id)
        guard !changes.isEmpty else { return nil }
        push(.versions(of: []))
        closeNotice()
        take(changes)
        onMarked()
        return nil
    }

    /// Versions went or came back, or have another name.
    private func returnTo(_ changes: Engine.Changes, orTo others: [Int32]) {
        closeNotice()
        take(changes)
        let there = Array(Set(changes.map(\.id).compactMap(standIn)))
        let ids = there.isEmpty ? Array(Set(others.compactMap(standIn))) : there
        if ids.count != 1 || ids[0] != current?.id { choose(ids) }
    }

    var canUndo: Bool { !steps.undo.isEmpty && !isRenaming && !isPasting }
    var canRedo: Bool { !steps.redo.isEmpty && !isRenaming && !isPasting }

    private func push(_ step: Step) {
        // what can't be done again needs no memory
        for case .looks(let old) in steps.redo { engine.forgetLooks(old) }
        steps = (steps.undo + [step], [])
    }

    func undo() {
        if editor.isWaiting || isMaking { return waiting.append { [weak self] in self?.undo() } }
        editor.end()
        guard canUndo, isFree(for: steps.undo.last), let step = steps.undo.popLast() else { return }
        steps.redo.append(step)
        // where one sees what changes
        if case .edit(let id, let before, let after) = step { return restore(before, from: after, of: id) }
        if case .looks(let number) = step { return restoreLooks(number, .undo) }
        if case .versions(let old) = step { return returnTo(engine.undo(), orTo: old) }
        if tab != .culling { tab = .culling }
        switch step {
        case .edit, .looks, .versions: break
        case .marks: returnTo(engine.undo())
        case .rename(let id): turn(id, to: .old, isStep: true)
        }
    }

    func redo() {
        if editor.isWaiting || isMaking { return waiting.append { [weak self] in self?.redo() } }
        editor.end()
        guard canRedo, isFree(for: steps.redo.last), let step = steps.redo.popLast() else { return }
        steps.undo.append(step)
        if case .edit(let id, let before, let after) = step { return restore(after, from: before, of: id) }
        if case .looks(let number) = step { return restoreLooks(number, .redo) }
        if case .versions = step { return returnTo(engine.redo(), orTo: []) }
        if tab != .culling { tab = .culling }
        switch step {
        case .edit, .looks, .versions: break
        case .marks: returnTo(engine.redo())
        case .rename(let id): turn(id, to: .new, isStep: true)
        }
    }

    /// An import still has the old names on its list.
    private func isFree(for step: Step?) -> Bool {
        guard case .rename = step, importing?.finished == false || isCopying else { return true }
        renamed = ("Names can be changed back when the \(isCopying ? "copy" : "import") is finished.", false)
        return false
    }

    func closeNotice() {
        if removed != (0, 0) { removed = (0, 0) }
        if applying?.finished ?? false { applying = nil }
        if renamed != nil { renamed = nil }
    }

    // MARK: renaming

    /// The box in the window for importing: ask for new names too.
    private(set) var renamesImports = false
    /// Folders that were asked for and are not finished.
    private var importsLeft = 0

    /// The selected photos, or all that are shown if only one is selected. With those inside stacks, in the order of the list.
    var toRename: [Photo] {
        let asked = selection.count > 1 ? selected.filter { !$0.marks.removed } : lane.map(photo)
        return stackPlaces.isEmpty ? asked : whole(asked.map(\.id)).sorted { places[$0]! < places[$1]! }.map(photo)
    }
    var canRename: Bool { isReady && !isRenaming && !isMaking && renaming == nil && counts.shown > 0 && importing?.finished ?? true && !isCopying }
    /// The last rename that is still in effect, also from before a restart.
    @Published private(set) var lastRename: (id: Int, date: Date, photos: Int)?
    private func findLastRename() {
        lastRename = renamer?.last.map { ($0.id, $0.date, $0.files.filter(\.isPhoto).count) }
    }

    func startRenaming() {
        guard canRename else { return }
        closeNotice()
        editor.close() // its file must not be open while it gets another name
        renaming = RenameModel(toRename, known: ids(in: Set(toRename.map(\.folder))), patterns)
    }

    /// The numbers of the photos in these folders, by path. Also of removed ones,
    /// which can still come back.
    private func ids(in folders: Set<String>) -> [String: RenameSource.Known] {
        Dictionary(photos.lazy.filter { folders.contains($0.folder) }.map { ($0.path, .init(id: $0.id, isPaired: $0.isPaired)) }, uniquingKeysWith: { a, _ in a })
    }

    /// Does what the window shows. If the folder has changed meanwhile, the
    /// window shows the new state instead.
    func rename(_ model: RenameModel) {
        guard let renamer, !isRenaming, model.plan.canRename else { return }
        isRenaming = true
        patterns.use(model.pattern, job: model.job)
        renamer.known = Dictionary(uniqueKeysWithValues: self.photos.map { ($0.id, $0.path) })
        let shown = model.plan.rows, photos = model.photos, known = model.known, pattern = model.pattern, job = model.job
        engine.between { [weak self] in
            let source = RenameSource(photos, known: known), plan = RenamePlan(source, pattern, job: job)
            let isSame = plan.rows.map(\.new) == shown.map(\.new) && plan.rows.map(\.file.name) == shown.map(\.file.name) && plan.canRename
            let outcome = isSame ? renamer.rename(plan.rows) : nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRenaming = false
                guard let outcome else { return model.changed(source) }
                if let failure = outcome.failure, !outcome.isStuck { model.failure = failure; return model.look() }
                self.renaming = nil
                if outcome.failure == nil { self.push(.rename(outcome.record)) }
                self.took(outcome)
            }
        }
    }

    func closeRenaming() {
        guard !isRenaming else { return }
        renaming = nil
        takeKeys()
    }

    /// New names for what is being imported. The window is there at once, and fills up.
    func renameImport() {
        guard isReady, !isRenaming, renaming == nil, importsLeft > 0 else { return }
        closeNotice()
        editor.close()
        let model = RenameModel([], known: [:], patterns, isImport: true)
        model.onReady = { [weak self, weak model] in if let self, let model { rename(model) } }
        renaming = model
    }

    /// More photos have arrived, in the order that the list has them.
    private func tellRenaming(_ news: ImportNews) {
        guard let model = renaming, model.isImport else { return }
        if !news.photos.isEmpty {
            let ids = Set(model.photos.map(\.id)).union(news.photos.map(\.id)), all = photos.filter { ids.contains($0.id) && !$0.isPaired }
            model.add(all, known: self.ids(in: Set(all.map(\.folder))))
        }
        if importsLeft > 0 { return model.progress = (news.done, news.total) }
        if model.photos.isEmpty { closeRenaming() } else { model.isComplete = true } // else the notice says that there was nothing new
    }

    func setPattern(_ name: String, _ pattern: NamePattern?) {
        objectWillChange.send()
        if !patterns.set(name, pattern) { renaming?.failure = "The name pattern could not be stored. Is the disk full?" }
    }

    /// The last one, also from before a restart. Marks made since then stay.
    func undoRename() {
        guard !isRenaming, let last = lastRename, isFree(for: .rename(last.id)) else { return }
        func isLast(_ step: Step) -> Bool { if case .rename(last.id) = step { true } else { false } }
        if steps.undo.last.map(isLast) ?? false { return undo() }
        steps.undo.removeAll(where: isLast)
        turn(last.id, to: .old)
    }

    private func turn(_ id: Int, to goal: Renamer.Goal, isStep: Bool = false) {
        guard let renamer else { return }
        isRenaming = true
        closeNotice()
        editor.close()
        renamer.known = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.path) })
        engine.between { [weak self] in
            let outcome = renamer.turn(id, to: goal)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRenaming = false
                if isStep, outcome.failure != nil { // it can be tried again
                    if goal == .old { self.steps.redo.popLast().map { self.steps.undo.append($0) } }
                    else { self.steps.undo.popLast().map { self.steps.redo.append($0) } }
                }
                self.took(outcome)
            }
        }
    }

    /// A picture may still be on its way from the old name.
    private func isUpToDate(_ photo: Photo) -> Bool {
        if isRenaming { return false } // everything is asked for again at the end
        if places[photo.id].map({ photos[$0].path }) == photo.path { return true }
        DispatchQueue.main.async { self.grid?.reload(); self.refreshPictures() }
        return false
    }

    private func took(_ outcome: Renamer.Outcome) {
        findLastRename()
        renamed = (outcome.words, outcome.failure == nil && outcome.goal == .new)
        // one file, but all versions of the photo
        let names = Dictionary(outcome.names.compactMap { id, name in places[id].map { (photos[$0].path, name) } }, uniquingKeysWith: { a, _ in a })
        for place in photos.indices {
            guard let name = names[photos[place].path], photos[place].name != name else { continue }
            if photos[place].original.isEmpty { photos[place].original = photos[place].name }
            photos[place].name = name
            photos[place].path = photos[place].folder + "/" + name
        }
        photos.sort(by: isBefore)
        places = Dictionary(uniqueKeysWithValues: photos.indices.map { (photos[$0].id, $0) })
        findPairs()
        for path in [\Library.current, \.favorite, \.challenger] { if let id = self[keyPath: path]?.id { self[keyPath: path] = photo(id) } }
        survey = survey.map { photo($0.id) }
        // the scope keeps its order, as the arrow keys do
        thumbnails.forgetProblems()
        pictures.forgetProblems()
        originals.forgetProblems()
        if importing?.finished == true, troubles.isEmpty { closeImport() } // one notice is enough
        arrange()
        if mode == .grid { grid?.selectionChanged(reveal: current?.id) }
        takeKeys()
        onRenamed(outcome)
    }

    /// Show the marks that changed, and go to the photos they belong to.
    private func returnTo(_ changes: Engine.Changes) {
        closeNotice()
        take(changes)
        let ids = Set(changes.map(\.id).compactMap(standIn))
        guard let first = ids.min(by: { shownPlaces[$0]! < shownPlaces[$1]! }) else { return }
        if let scope, mode != .grid, !scope.contains(first) {
            if mode == .survey { return } // it is not among these
            leaveScope()
        }
        select(first)
        if ids.count > 1, mode == .grid || mode == .survey {
            selection = Set(ids.filter { mode == .grid || scope?.contains($0) ?? false })
            grid?.selectionChanged(reveal: first)
            count()
        }
    }

    private func take(_ changes: Engine.Changes) {
        guard !changes.isEmpty else { return }
        var moved = false, tagged = false, removed = false
        for (id, marks) in changes {
            guard let place = places[id] else { continue }
            removed = removed || photos[place].marks.removed != marks.removed
            tagged = tagged || removed || photos[place].marks.tags != marks.tags
            let restacked = photos[place].marks.stack != marks.stack
            photos[place].marks = marks
            moved = moved || restacked || matches(photos[place]) != (standIn(id) != nil)
            if current?.id == id { current = photos[place] }
            if favorite?.id == id { favorite = photos[place] }
            if challenger?.id == id { challenger = photos[place] }
        }
        if tagged { countTags() }
        if removed { findVersions() }
        if moved || removed {
            arrange()
        } else {
            grid?.refresh(changes.map(\.id))
            count()
            showPictures()
        }
    }

    // MARK: stacks

    /// The photo itself if it is shown, or the one that is shown for its closed stack.
    private func standIn(_ id: Int32) -> Int32? { shownPlaces[id] != nil ? id : inside[id] }

    /// These, and what is inside if they stand for closed stacks.
    private func whole(_ ids: some Sequence<Int32>) -> Set<Int32> {
        let ids = Set(ids)
        return ids.union(inside.lazy.filter { ids.contains($0.value) }.map(\.key))
    }

    /// Where the current photo is in its stack.
    var stackPlace: Stacks.Place? { current.flatMap { stackPlaces[$0.id] } }
    private var selectedStacks: Set<Int32> { Set(selection.compactMap { stackPlaces[$0]?.stack }) }
    private var canRestack: Bool { isReady && !selection.isEmpty && !isRenaming && !isMaking }

    /// Several photos, and not just all of one stack.
    var canStack: Bool {
        guard canRestack, selection.count > 1 else { return false }
        let some = selection.map { stackPlaces[$0] }
        return !some.allSatisfy { $0 != nil && $0!.stack == some[0]?.stack && $0!.count == some.count }
    }
    var canPutOnTop: Bool { canRestack && selection.count == 1 && stackPlace.map { $0.stack != current?.id } ?? false }
    var canTakeOut: Bool { canRestack && selection.contains { stackPlaces[$0]?.isOpen ?? false } }
    var canUnstack: Bool { canRestack && !selectedStacks.isEmpty }

    /// The selected photos become one stack, which is closed.
    func stackSelected() {
        guard canStack else { return }
        let plan = Stacks.join(whole(selection), in: photos)
        openStacks.subtract(plan.values)
        restack(plan)
    }

    func putOnTop() { if canPutOnTop, let current { restack(Stacks.putOnTop(current.id, in: photos), staysOpen: true) } }
    /// Only from open stacks. Of a closed one nobody sees which photo it would be.
    func takeOut() {
        if canTakeOut { restack(Stacks.takeOut(selection.filter { stackPlaces[$0]?.isOpen ?? false }, in: photos), staysOpen: true) }
    }
    func unstack() { if canUnstack { restack(Stacks.dissolve(selectedStacks, in: photos)) } }

    private func restack(_ plan: Stacks.Plan, staysOpen: Bool = false) {
        if staysOpen {
            for (id, stack) in plan where stack != 0 {
                let old = photo(id).marks.stack
                if openStacks.contains(old) { openStacks.insert(stack) }
                if openedStack == old { openedStack = stack }
            }
        }
        let changes = engine.setStacks(plan)
        step(changes)
        take(changes)
        if mode == .grid { grid?.selectionChanged(reveal: current?.id) }
        takeKeys()
    }

    /// Open the stack of this photo, or close it. Without one it is about the selected photos.
    func toggleStacks(of id: Int32? = nil) {
        let asked = id.map { [$0] } ?? Array(selection), some = asked.compactMap { stackPlaces[$0] }
        guard !some.isEmpty, mode == .grid || mode == .single && scope == nil else { return }
        open(Set(some.map(\.stack)), some.contains { !$0.isOpen })
    }

    var hasClosedStacks: Bool { !inside.isEmpty }
    var hasOpenStacks: Bool { stackPlaces.values.contains(where: \.isOpen) }
    func openAllStacks(_ isOpen: Bool) { open(Set(stackPlaces.values.map(\.stack)), isOpen) }

    private func open(_ stacks: Set<Int32>, _ isOpen: Bool = true) {
        if isOpen { openStacks.formUnion(stacks) } else { openStacks.subtract(stacks) }
        arrange()
        if mode == .grid { grid?.selectionChanged(reveal: current?.id) }
    }

    /// How many photos are inside the closed stacks among the selected photos, or among all that are shown.
    func countInside(selected: Bool) -> Int { selected ? whole(selection).count - selection.count : inside.count }

    /// Open them, so that these photos are shown and selected too.
    func bringOut(selected: Bool) {
        let all = whole(selection)
        open(Set((selected ? Array(selection) : Array(stackPlaces.keys)).compactMap { stackPlaces[$0]?.stack }))
        if selected {
            selection = all
            grid?.selectionChanged(reveal: nil)
            count()
        }
    }

    /// Look for similar shots among the selected photos, or among all that are shown.
    func startStacking() {
        guard isReady, !isRenaming, renaming == nil, counts.shown > 0 else { return }
        closeNotice()
        if importing?.finished == true, troubles.isEmpty { closeImport() } // one notice is enough
        if mode != .grid { show(.grid) }
        finder?.stop()
        finder = StackFinder(selection.count > 1 ? selected : allShown, isPart: selection.count > 1, in: photos)
        finder?.onFound = { [weak self] in self?.showFound() }
        showFound()
    }

    private func showFound() {
        let old = found
        found = [:]
        for group in finder?.found ?? [] {
            let ids = group.flatMap(\.photos).map(\.id).filter { shownPlaces[$0] != nil }.sorted { shownPlaces[$0]! < shownPlaces[$1]! }
            for (k, id) in ids.enumerated() { found[id] = Stacks.Place(stack: 0, number: k + 1, count: ids.count, isTop: false, isOpen: true) }
        }
        if found != old { grid?.refresh(Array(Set(old.keys).union(found.keys))) }
    }

    func closeStacking() {
        finder?.stop()
        finder = nil
        showFound()
        takeKeys()
    }

    func stackFound() {
        guard let finder, !finder.isLooking else { return }
        let groups = finder.found.map { $0.flatMap(\.photos).filter { places[$0.id].map { !photos[$0].marks.removed } ?? false } }
        closeStacking()
        let plan = Stacks.join(groups, in: photos)
        openStacks.subtract(plan.values)
        restack(plan)
        // everybody wants to see them, not only the first one
        if let current { select(current.id) }
    }

    // MARK: color labels

    /// What the user calls it, or its color.
    func name(of label: Photo.Label) -> String { labelNames[label.rawValue] ?? label.name }

    /// For menus and filters: "Red label", or "To the client (red)".
    func words(for label: Photo.Label) -> String {
        if label == .none { return "No color label" }
        return labelNames[label.rawValue].map { "\($0) (\(label.name.lowercased()))" } ?? "\(label.name) label"
    }

    func setLabelNames(_ names: [Int: String]) {
        let new = names.mapValues { String(Self.cleaned($0).prefix(40)) }.filter { $0.key > 0 && !$0.value.isEmpty }
        guard new != labelNames else { return }
        labelNames = new
        save()
        grid?.refresh(shown.map { photos[$0].id })
    }

    // MARK: smart albums

    var album: String? { albums.name(of: filter) }

    func saveAlbum(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if !albums.set(name, filter) { problem = "The smart album could not be stored. Is the disk full?" }
        takeKeys()
    }

    func openAlbum(_ name: String) { albums[name].map { filter = $0 } }
    func deleteAlbum(_ name: String) { _ = albums.set(name, nil) }

    // MARK: import

    func chooseFolder() {
        guard isReady, !isRenaming, renaming == nil, choosing == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Import"
        panel.message = "Choose a folder, and its photos are added where they are. Choose a memory card, and they are copied to your Mac."
        let box = NSButton(checkboxWithTitle: "Give the new photos other names", target: nil, action: nil)
        box.toolTip = "You choose the names while the photos are imported. Without this nothing in the folder changes. A card never changes."
        box.state = renamesImports ? .on : .off
        box.sizeToFit()
        let area = NSView(frame: NSRect(x: 0, y: 0, width: box.frame.width + 40, height: 44))
        box.setFrameOrigin(NSPoint(x: 20, y: 13))
        area.addSubview(box)
        panel.accessoryView = area
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK else { return }
        if renamesImports != (box.state == .on) { renamesImports = box.state == .on; save() }
        let folders = panel.urls.map(\.path)
        if folders.contains(where: Card.isCard) { offerCopy(folders) } else { importFolders(folders) }
    }

    private func importFolders(_ paths: [String]) {
        paths.forEach(importFolder)
        if renamesImports { renameImport() }
    }

    func importFolder(_ path: String) {
        guard isReady, !isRenaming, renaming == nil else { return }
        if importing?.finished ?? true {
            importing = ImportNews(folder: path)
            troubles = []
            importsLeft = 0
        }
        importsLeft += 1
        engine.importFolder(path)
    }

    func stopImport() {
        importsLeft = min(importsLeft, 1) // the other folders are never heard of again
        engine.stopImport()
    }
    func closeImport() { importing = nil; troubles = [] }

    private func imported(_ news: ImportNews) {
        add(news.photos)
        troubles += news.problems
        if news.finished { importsLeft = max(0, importsLeft - 1) }
        tellRenaming(news)
        var news = news
        news.photos = []
        importing = news
    }

    // MARK: copying from a memory card

    /// Where the last card went, and how.
    private var copiesTo: String?, subfolder = NamePattern.usualFolder, renamesCopies = false
    private let copies = DispatchQueue(label: "copies", qos: .userInitiated)
    /// The Mac does not go to sleep while it copies.
    private var activity: NSObjectProtocol?

    /// For photos that should not stay where they are.
    func offerCopy(_ folders: [String]) {
        guard isReady, !isRenaming, renaming == nil, choosing == nil else { return }
        closeNotice()
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory()
        choosing = CopyModel(folders.map(Card.real), photos: photos, base: copiesTo ?? pictures, subfolder: subfolder,
                             names: renamesCopies || renamesImports ? patterns.last : nil, job: patterns.job)
    }

    func closeCopying() {
        choosing?.close()
        choosing = nil
        takeKeys()
    }

    /// Only into the library, as from any other folder.
    func addInPlace(_ model: CopyModel) {
        closeCopying()
        importFolders(model.folders)
    }

    /// Does what the window shows. If a folder has changed meanwhile, the window shows the new state instead.
    func copy(_ model: CopyModel) {
        guard !isCopying, model.canCopy else { return }
        model.check { [weak self] isSame in
            guard let self, isSame, !isCopying, choosing === model else { return }
            (copiesTo, subfolder, renamesCopies) = (model.base, model.subfolder, model.names != nil)
            patterns.use(model.names ?? patterns.last, job: model.job)
            save()
            closeCopying()
            begin(model.plan, from: model.card, to: Card.real(model.base))
        }
    }

    private func begin(_ plan: CopyPlan, from card: String, to base: String) {
        guard let copier else { return }
        closeNotice()
        if importing?.finished == true, troubles.isEmpty { closeImport() } // one notice is enough
        let place = ((plan.folders.count == 1 ? plan.folders[0] : base) as NSString).lastPathComponent
        copying = CopyNews(card: card, place: place, total: plan.photos, all: plan.bytes, before: plan.before)
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Copying photos from a card")
        let imported = Date()
        copier.isStopped = false
        copier.placed = { [weak self, engine] files in Self.take(files, imported, engine, for: self) }
        var last = DispatchTime.now()
        copier.goesOn = { [weak self] done, bytes in
            guard DispatchTime.now() > last + 0.1 else { return }
            last = .now()
            DispatchQueue.main.async {
                self?.copying?.done = done
                self?.copying?.bytes = bytes
            }
        }
        copies.async { [weak self, engine] in
            if !plan.there.isEmpty { Self.take(plan.there, imported, engine, for: self) }
            let outcome = plan.groups.isEmpty ? Copier.Outcome() : copier.copy(plan.groups, card: card, to: base, imported: imported)
            engine.between { // the library has all of them now
                copier.forget(outcome.record)
                DispatchQueue.main.async { self?.ended(outcome, plan) }
            }
        }
    }

    /// Puts photos into the library that have come into their folder. Comes back at once.
    private nonisolated static func take(_ files: [CopyPlan.File], _ imported: Date, _ engine: Engine, for library: Library?) {
        engine.between { [weak library] in
            var photos: [Photo] = [], problems: [(path: String, reason: String)] = []
            for file in files where file.isPhoto {
                let (new, problem) = engine.add(file.to, original: file.original, imported: imported)
                photos += new
                if let problem { problems.append((file.to, problem)) }
                else if new.first?.isRaw ?? false, Engine.isCutOff(file.to) { problems.append((file.to, "the end of the file is missing, so a part of the photo may be too")) }
            }
            DispatchQueue.main.async { [photos, problems] in
                library?.add(photos)
                library?.copying?.problems += problems
            }
        }
    }

    private func ended(_ outcome: Copier.Outcome, _ plan: CopyPlan) {
        guard var news = copying else { return }
        activity.map(ProcessInfo.processInfo.endActivity)
        activity = nil
        var words = outcome.words(news.place, before: plan.before, damaged: news.problems.count)
        let there = CopyPlan.count(plan.there)
        if there > 0 { words = "Added \(there == 1 ? "1 photo that was" : "\(there.formatted()) photos that were") on this Mac already. " + words }
        news.problems = outcome.problems + news.problems
        news.result = words
        copying = news
        choosing?.compare(with: photos)
        onCopied(outcome)
    }
    var onCopied: (Copier.Outcome) -> Void = { _ in } // for the measurements

    /// After the file that is being copied. What is there stays.
    func stopCopying() {
        copying?.isStopping = true
        copier?.isStopped = true
    }

    /// Before the app ends. The library still takes what is complete.
    func endCopying() {
        copier?.isStopped = true
        copies.sync {}
    }

    func closeCopies() { if !isCopying { copying = nil } }

    /// Where the photos went, in one word.
    private static func place(of record: Copier.Record) -> String {
        let folders = Set(record.groups.joined().map { ($0.to as NSString).deletingLastPathComponent })
        return ((folders.count == 1 ? folders.first! : record.base) as NSString).lastPathComponent
    }

    // MARK: the larger picture in the sidebar

    private let decoding = DispatchQueue(label: "large picture", qos: .userInteractive)
    private var ahead: [(id: Int32, image: CGImage)] = [] // the last few, and the next one

    private func loadLarge(_ photo: Photo?) {
        guard let photo else { large = nil; return }
        if photo.edited { // the camera's own picture does not show the changes
            if case .image(let small)? = thumbnails[photo.id] { large = small } else { large = nil }
            return
        }
        if let ready = ahead.first(where: { $0.id == photo.id }) {
            large = ready.image
        } else {
            // the small one until the large one is there
            if case .image(let small)? = thumbnails[photo.id] { large = small } else { large = nil }
            decode(photo)
        }
        if let place = shownPlaces[photo.id], place + 1 < shown.count {
            let next = self.photo(at: place + 1)
            if !next.edited, !ahead.contains(where: { $0.id == next.id }) { decode(next) }
        }
    }

    private func decode(_ photo: Photo) {
        guard mode == .grid else { return } // the others show it large anyway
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
