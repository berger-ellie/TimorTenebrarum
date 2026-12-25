/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Combine
import SwiftUI

/// Which photos, how they are delivered, and what is on its way.
struct ExportView: View {
    @ObservedObject var library: Library
    @ObservedObject var queue: ExportQueue
    /// What the user has chosen here: the selected photos, or all that are shown.
    @State private var isSelection: Bool?

    init(library: Library) {
        self.library = library
        queue = library.queue
    }

    var body: some View {
        GeometryReader { area in
            let part = (area.size.width - 2) / 4.1
            HStack(spacing: 0) {
                ExportPhotos(library: library, photos: photos, isSelection: usesSelection) { isSelection = $0 }
                    .frame(width: part)
                Rectangle().fill(Color.border).frame(width: 1)
                recipes(area.size.height).frame(width: part * 1.5)
                Rectangle().fill(Color.border).frame(width: 1)
                ExportJobs(library: library, queue: queue).frame(maxWidth: .infinity)
            }
        }
        .toggleStyle(.checkbox).tint(.accent)
    }

    /// One selected photo is only where the arrow keys are: then it is about all of them.
    private var usesSelection: Bool { (isSelection ?? (library.counts.selected > 1)) && library.counts.selected > 0 }
    private var photos: [Photo] { usesSelection ? library.selected.filter { !$0.marks.removed } : library.allShown }

    // MARK: recipes

    private func recipes(_ height: Double) -> some View {
        let photos = photos, chosen = queue.recipes.all.filter { $0.isOn && queue.types.contains($0.type) }, files = photos.count * chosen.count
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Recipes").font(.system(size: 17, weight: .semibold))
                    ForEach(queue.recipes.all) { recipe in
                        RecipeCard(library: library, queue: queue, recipe: Binding { queue.recipes[recipe.id] ?? recipe } set: { queue.change($0) },
                                   photo: photos.first, isEdited: Binding { queue.edited.recipe == recipe.id } set: { queue.edited = .init(recipe: $0 ? recipe.id : nil) })
                    }
                    Button("New recipe") {
                        let new = Recipe()
                        queue.setRecipes(queue.recipes.all + [new])
                        queue.edited = .init(recipe: new.id)
                    }
                    .buttonStyle(SmallButton()).focusable(false)
                }
                .padding(16)
            }
            // stays in sight while the settings scroll
            if let id = queue.edited.recipe, let recipe = queue.recipes[id], recipe.border != .none || recipe.watermark != nil {
                Rectangle().fill(Color.border).frame(height: 1)
                PictureOf(library: library, photo: photos.first) {
                    RecipePreview(recipe: recipe, picture: $0, side: min(230, max(120, height * 0.28)), folder: queue.watermarkFolder)
                }
                .padding(12).frame(maxWidth: .infinity).background(Color.window)
            }
            Rectangle().fill(Color.border).frame(height: 1)
            HStack(spacing: 12) {
                Text(files == 0 ? (photos.isEmpty ? "There are no photos to export." : "Tick at least one recipe.") : files == 1 ? "1 file" : "\(files.formatted()) files")
                    .foregroundStyle(files == 0 ? Color.secondaryText : .primaryText).monospacedDigit()
                Spacer()
                Button("Add to queue") {
                    library.takeKeys() // what is typed right now counts
                    queue.add(photos, queue.recipes.all.filter { $0.isOn && queue.types.contains($0.type) })
                }
                .buttonStyle(MainButton()).focusable(false).disabled(files == 0 || !library.isReady || library.isRenaming)
            }
            .padding(.horizontal, 16).frame(height: 54)
        }
        .background(Color.bar)
    }
}

/// Pictures for the photos on screen, which the grid would otherwise ask for.
@MainActor
final class Shelf {
    let loaded = PassthroughSubject<[Int32], Never>()
    var want: ([Int32]) -> Void = { _ in }
    private var onScreen: [Int32: Int] = [:], isAsking = false

    func show(_ id: Int32, at place: Int) { onScreen[id] = place; ask() }
    func hide(_ id: Int32) { onScreen[id] = nil }

    /// For all of them at once: each wish replaces the one before.
    func ask() {
        guard !isAsking else { return }
        isAsking = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isAsking = false
            if !onScreen.isEmpty { want(onScreen.sorted { $0.value < $1.value }.map(\.key)) }
        }
    }
}

private struct ExportPhotos: View {
    @ObservedObject var library: Library
    let photos: [Photo], isSelection: Bool
    let choose: (Bool) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Photos").font(.system(size: 17, weight: .semibold))
                Flow {
                    Button("All shown: \(library.counts.shown.formatted())") { choose(false) }.buttonStyle(SmallButton(isOn: !isSelection))
                    Button("Selected: \(library.counts.selected.formatted())") { choose(true) }.buttonStyle(SmallButton(isOn: isSelection))
                        .disabled(library.counts.selected == 0)
                }
                .focusable(false)
                Text(words).foregroundStyle(Color.secondaryText).fixedSize(horizontal: false, vertical: true)
                let inside = library.countInside(selected: isSelection)
                if inside > 0 {
                    Text(inside == 1 ? "1 photo inside a closed stack is left out." : "\(inside.formatted()) photos inside closed stacks are left out.")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open the stacks and take all") { library.bringOut(selected: isSelection) }.buttonStyle(SmallButton()).focusable(false)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 2), spacing: 9) {
                    ForEach(Array(photos.enumerated()), id: \.element.id) { place, photo in ExportPhoto(library: library, photo: photo, place: place) }
                }
            }
            .padding(16)
        }
        .background(Color.window)
    }

    private var words: String {
        if isSelection { return photos.count == 1 ? "The photo that is selected in Culling." : "The photos that are selected in Culling." }
        let parts = library.filter.parts { library.words(for: Photo.Label(rawValue: $0) ?? .none) }.map(\.words)
        return parts.isEmpty ? "Everything that Culling shows." : "Everything that Culling shows with these filters: \(parts.joined(separator: ", "))."
    }
}

private struct ExportPhoto: View {
    let library: Library, photo: Photo, place: Int
    @State private var picture: CGImage?

    var body: some View {
        Color.raised.aspectRatio(1.5, contentMode: .fit)
            .overlay { if let picture { Image(decorative: picture, scale: 2).resizable().aspectRatio(contentMode: .fit) } }
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .help(photo.fullName).accessibilityLabel(photo.fullName)
            .onAppear { look(); library.shelf.show(photo.id, at: place) }
            .onDisappear { library.shelf.hide(photo.id) }
            .onReceive(library.shelf.loaded) { if $0.contains(photo.id) { look() } }
    }

    private func look() { if case .image(let image)? = library.thumbnails[photo.id] { picture = image } }
}

// MARK: one recipe

/// Something with a photo's small picture, as soon as there is one.
private struct PictureOf<Content: View>: View {
    let library: Library, photo: Photo?
    @ViewBuilder let content: (CGImage?) -> Content
    @State private var picture: CGImage?

    var body: some View {
        content(picture)
            .onAppear { look() }
            .onChange(of: photo?.id) { look() }
            .onReceive(library.shelf.loaded) { if let photo, $0.contains(photo.id) { look() } }
    }

    private func look() {
        if let photo, case .image(let image)? = library.thumbnails[photo.id] { picture = image } else { picture = nil }
    }
}

private struct RecipeCard: View {
    let library: Library
    @ObservedObject var queue: ExportQueue
    @Binding var recipe: Recipe
    /// The first one, for examples.
    let photo: Photo?
    @Binding var isEdited: Bool

    var body: some View {
        let canWrite = queue.types.contains(recipe.type)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Toggle(recipe.name, isOn: $recipe.isOn).labelsHidden().disabled(!canWrite)
                PictureOf(library: library, photo: photo) { RecipePreview(recipe: recipe, picture: $0, side: 52, folder: queue.watermarkFolder) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(recipe.name.isEmpty ? "Recipe without a name" : recipe.name).font(.system(size: 14, weight: .semibold))
                    Text(canWrite ? recipe.summary : "This Mac can’t make \(recipe.type.title) files.").foregroundStyle(Color.secondaryText)
                    Text(folder).foregroundStyle(Color.secondaryText).opacity(0.85).lineLimit(2).truncationMode(.middle)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(isEdited ? "Done" : "Edit") { isEdited.toggle(); if !isEdited { library.takeKeys() } }.buttonStyle(SmallButton()).focusable(false)
                    .accessibilityLabel(isEdited ? "Done" : "Edit \(recipe.name)")
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .contentShape(Rectangle())
            .onTapGesture { if canWrite { recipe.isOn.toggle() } }
            if isEdited {
                Rectangle().fill(Color.border).frame(height: 1)
                RecipeEditor(library: library, queue: queue, recipe: $recipe, photo: photo).padding(12)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: Look.color(0x303030))))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(recipe.isOn && canWrite ? Color.accent : .clear, lineWidth: 2))
    }

    private var folder: String {
        guard recipe.hasShootFolder, photo == nil else { return Recipe.shown(recipe.place(for: photo?.folder ?? "")) }
        return Recipe.shown(recipe.folder ?? Recipe.usualFolder)
    }
}

private struct RecipeEditor: EditorRows {
    let library: Library
    let queue: ExportQueue
    @Binding var recipe: Recipe
    let photo: Photo?
    @State private var isDeleting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("Name") { Entry(words: "Name of the recipe", text: $recipe.name) { library.takeKeys() } }
            row("Purpose") {
                choices(Recipe.Purpose.allCases, recipe.purpose, \.title) { recipe.fill(for: $0) }
                if recipe.purpose != .own { note("It has filled in the settings below. You can still change them.") }
            }
            row("File type") {
                choices(Recipe.FileType.allCases, recipe.type, \.title, isOff: { !queue.types.contains($0) }) { recipe.use($0) }
                note(recipe.type.words)
            }
            if recipe.type.depths.count > 1, recipe.realSpace != .hdr {
                row("Shades") {
                    choices(recipe.type.depths, recipe.bits) { "\($0) bits" } choose: { recipe.bits = $0 }
                    note(recipe.bits > 8 ? "Fine shades, for smooth skies and for more editing." : "Smaller files. Fine if nobody edits them any more.")
                }
            }
            if recipe.type.hasQuality {
                row("Quality") {
                    slider("Quality", $recipe.quality, 1...100)
                    if recipe.quality == 100, recipe.type != .jpeg { note("At 100 the file loses nothing.") }
                }
            }
            row("Size") { size }
            row("Color") {
                choices(Recipe.Space.allCases.filter { $0 != .hdr || recipe.type.holdsHDR }, recipe.space, \.title) { recipe.use($0) }
                note(recipe.realSpace == .hdr ? "Highlights shine brighter than white on screens that can do it, as with HDR turned on in Adjust."
                     : recipe.space == .automatic ? "\(recipe.realSpace.title), which fits the purpose." : recipe.space == .srgb ? "Looks right everywhere."
                     : recipe.space == .displayP3 ? "Richer colors, for newer screens." : recipe.space == .adobeRGB ? "Richer greens and blues, for prints." : "All colors there are, for more editing. Best with 16 bits.")
            }
            line
            BorderRows(library: library, recipe: $recipe)
            WatermarkRows(library: library, queue: queue, recipe: $recipe)
            line
            row("File name") { name }
            row("Folder") { folder }
            row("If it’s taken") {
                choices(Recipe.Existing.allCases, recipe.existing, \.title) { recipe.existing = $0 }
                note(recipe.existing == .keepBoth ? "The new file gets a number after its name." : recipe.existing == .replace ? "A photo from your library is never replaced."
                     : "Photos whose file is there already are left out.")
            }
            line
            row("Metadata") {
                choices(Recipe.Metadata.allCases, recipe.metadata, \.title) { recipe.metadata = $0 }
                if recipe.metadata == .all { Toggle("Say where the photos were taken", isOn: $recipe.hasLocation) }
                if recipe.metadata != .none {
                    Entry(words: "Copyright, if not as in the photos", text: $recipe.copyright) { library.takeKeys() }
                }
            }
            line
            HStack(spacing: 8) {
                if isDeleting {
                    Text("Delete “\(recipe.name)”?").lineLimit(1)
                    Button("Delete") { queue.setRecipes(queue.recipes.all.filter { $0.id != recipe.id }); library.takeKeys() }.buttonStyle(SmallButton())
                    Button("Keep") { isDeleting = false }.buttonStyle(SmallButton())
                } else {
                    Button("Duplicate recipe") {
                        var copy = recipe
                        copy.id = UUID()
                        copy.name += " copy"
                        copy.isOn = false
                        var all = queue.recipes.all
                        all.insert(copy, at: (all.firstIndex { $0.id == recipe.id } ?? all.count - 1) + 1)
                        queue.setRecipes(all)
                    }
                    .buttonStyle(SmallButton())
                    Button("Delete recipe…") { isDeleting = true }.buttonStyle(SmallButton())
                }
            }
            .focusable(false)
        }
    }

    private var line: some View { Rectangle().fill(Color.border).frame(height: 1) }

    @ViewBuilder private var size: some View {
        choices(Recipe.Size.allCases, recipe.size, \.title) { recipe.size = $0 }
        if recipe.size != .full {
            HStack(spacing: 7) {
                switch recipe.size {
                case .within:
                    number($recipe.width, "Width")
                    Text("×")
                    number($recipe.height, "Height")
                    Text("pixels").foregroundStyle(Color.secondaryText)
                case .percent:
                    NumberEntry(value: $recipe.percent, range: 1...400, name: "Percent", width: 56, end: library.takeKeys)
                    Text("%").foregroundStyle(Color.secondaryText)
                default:
                    number($recipe.edge, recipe.size.title)
                    Text("pixels").foregroundStyle(Color.secondaryText)
                }
            }
            if recipe.size == .within, recipe.border != .shape { note("The photo keeps its shape and becomes as large as fits.") }
            Toggle("Enlarge photos that are smaller", isOn: $recipe.enlarges)
        }
    }

    private func number(_ value: Binding<Int>, _ name: String) -> some View {
        NumberEntry(value: value, range: 16...30_000, name: name, width: 68, end: library.takeKeys)
    }

    @ViewBuilder private var name: some View {
        let patterns = library.patterns
        Menu(recipe.pattern.map { patterns.name(of: $0).map { "Name pattern: \($0)" } ?? "Name pattern" } ?? "Same name as the photo") {
            Button("Same name as the photo") { recipe.pattern = nil }
            Button("Date, job name and number") { recipe.pattern = .usual }
            if !patterns.names.isEmpty {
                Divider()
                ForEach(patterns.names, id: \.self) { name in Button(name) { recipe.pattern = patterns[name] } }
            }
        }
        .menuStyle(.button).buttonStyle(SmallButton()).fixedSize().focusable(false)
        if recipe.pattern != nil {
            PatternEditor(pattern: Binding { recipe.pattern ?? .usual } set: { recipe.pattern = $0 }, job: $recipe.job, example: example, title: "File name") {
                library.takeKeys()
            }
        }
        note("For example \(exampleName)")
    }

    private var example: NameFacts {
        photo.map { NameFacts($0) } ?? NameFacts(taken: Date(timeIntervalSince1970: 1_798_034_709), maker: "Nikon", camera: "Nikon Z 7II",
                                                 lens: "Z 50mm f/1.8 S", original: "IMG_0042.NEF", stars: 4)
    }
    private var exampleName: String {
        var stem = photo.map { RenameSource.stem($0.name) } ?? "IMG_0042"
        if let made = recipe.pattern?.name(example, job: recipe.job, index: 0, count: 1).stem, !made.isEmpty { stem = made }
        if let photo { stem += Recipe.ending(for: photo) }
        return stem + "." + recipe.type.ending
    }

    @ViewBuilder private var folder: some View {
        HStack(spacing: 8) {
            Text(Recipe.shown(recipe.folder ?? Recipe.usualFolder)).lineLimit(1).truncationMode(.middle).help(recipe.folder ?? Recipe.usualFolder)
            Button("Choose…") { chooseFolder() }.buttonStyle(SmallButton()).focusable(false)
        }
        Toggle("A folder in it for each shoot", isOn: $recipe.hasShootFolder).help("With the name of the folder that the photos are in")
        HStack(spacing: 8) {
            Text("and in that").foregroundStyle(Color.secondaryText)
            Entry(words: "Nothing more, or a folder’s name", text: $recipe.subfolder) { library.takeKeys() }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Where should the files go?"
        if let folder = recipe.folder { panel.directoryURL = URL(fileURLWithPath: folder) }
        if panel.runModal() == .OK, let url = panel.url { recipe.folder = url.path }
    }
}

/// A whole number to type.
struct NumberEntry: View {
    @Binding var value: Int
    let range: ClosedRange<Int>, name: String, width: Double
    let end: () -> Void
    @State private var text = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        Entry(words: "", text: $text, width: width, commit: end)
            .focused($isTyping).multilineTextAlignment(.trailing).monospacedDigit().accessibilityLabel(name)
            .onAppear { text = "\(value)" }
            .onChange(of: value) { if Int(text) != value { text = "\(value)" } }
            .onChange(of: text) {
                let digits = String(text.filter { $0.isASCII && $0.isNumber }.prefix(5))
                if digits != text { text = digits }
                if let new = Int(digits), range.contains(new), new != value { value = new }
            }
            .onChange(of: isTyping) { if !isTyping { text = "\(value)" } } // what it could not be
    }
}

// MARK: the queue

private struct ExportJobs: View {
    let library: Library
    @ObservedObject var queue: ExportQueue

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // the buttons lie on the heading's line, so that it stays level with the other two
                Text("Queue").font(.system(size: 17, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .trailing) {
                        HStack(spacing: 8) {
                            if queue.jobs.contains(where: { $0.isFinished && $0.count(.failed) == 0 }) {
                                Button("Remove finished") { queue.removeFinished() }.buttonStyle(SmallButton())
                            }
                            if queue.isPaused || queue.jobs.contains(where: { !$0.isFinished }) {
                                Button(queue.isPaused ? "Resume" : "Pause") { queue.setPaused(!queue.isPaused) }.buttonStyle(SmallButton())
                            }
                        }
                        .fixedSize()
                    }
                .focusable(false)
                if let notice = queue.notice {
                    Text(notice).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10).background(RoundedRectangle(cornerRadius: 6).fill(Color.raised))
                }
                if queue.jobs.isEmpty {
                    Text("Nothing waiting. Tick one or more recipes and add them to the queue.").foregroundStyle(Color.secondaryText)
                }
                ForEach(queue.jobs) { job in JobCard(queue: queue, job: job, isFirst: job.id == queue.jobs.first?.id) }
            }
            .padding(16)
        }
        .background(Color.window)
    }
}

private struct JobCard: View {
    let queue: ExportQueue
    let job: ExportJob, isFirst: Bool
    @State private var showsAll = false

    var body: some View {
        let failed = job.files.filter { $0.state == .failed }, isFinished = job.isFinished
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(job.name).font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading)
                Text(status)
            }
            GeometryReader { area in
                ZStack(alignment: .leading) {
                    Color(nsColor: Look.color(0x444444))
                    (!isFinished ? Color.accent : failed.isEmpty ? Color(nsColor: Look.color(0x5cae62)) : Color(nsColor: Look.star))
                        .frame(width: area.size.width * Double(job.files.count - job.count(.waiting) - failed.count) / Double(max(job.files.count, 1)))
                }
            }
            .frame(height: 5).clipShape(RoundedRectangle(cornerRadius: 3))
            .accessibilityElement().accessibilityLabel(job.name).accessibilityValue(progress)
            Text(progress).foregroundStyle(Color.secondaryText).monospacedDigit()
            Text(folders).foregroundStyle(Color.secondaryText).lineLimit(2).truncationMode(.middle).help(job.folders.map(Recipe.shown).joined(separator: "\n"))
            if !failed.isEmpty { troubles(failed) }
            Flow {
                if !failed.isEmpty { Button("Try again") { queue.retry(job.id) } }
                if !isFinished {
                    if !isFirst { Button("Move up") { queue.move(job.id, by: -1) } }
                    if !queue.isPaused { Button(job.isPaused ? "Resume this job" : "Pause this job") { queue.setPaused(job.id, !job.isPaused) } }
                }
                if job.count(.done) > 0 { Button("Show in Finder") { show() } }
                if isFinished, failed.isEmpty { Button("Export again") { queue.again(job.id) }.help("The same photos with this recipe, as they are edited now") }
                Button("Remove") { queue.remove(job.id) }.help("Files that are finished stay where they are")
            }
            .buttonStyle(SmallButton()).focusable(false)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.sidebar))
    }

    private var status: String {
        let isRunning = queue.current == job.id
        if job.isFinished { return job.count(.failed) == 0 ? "Done" : "Not complete" }
        if queue.isPaused || job.isPaused { return isRunning ? "Paused after this photo" : "Paused" }
        return isRunning ? "Exporting" : job.isFrozen ? "Waiting" : "Preparing"
    }

    private var progress: String {
        let done = job.count(.done), skipped = job.count(.skipped)
        var text = "\(done.formatted()) of \(job.files.count == 1 ? "1 photo" : "\(job.files.count.formatted()) photos")"
        if skipped > 0 { text += ", \(skipped.formatted()) left out because \(skipped == 1 ? "its file is" : "their files are") there" }
        if let left = queue.timeLeft(job) {
            let minutes = Int((left / 60).rounded())
            text += minutes < 1 ? ", less than a minute left" : minutes == 1 ? ", about 1 minute left" : minutes < 90 ? ", about \(minutes) minutes left"
                : ", about \(Int((left / 3600).rounded())) hours left"
        }
        return text
    }

    private var folders: String {
        let all = job.folders
        return Recipe.shown(all[0]) + (all.count > 1 ? " and \((all.count - 1).formatted()) more" : "")
    }

    private func troubles(_ files: [ExportJob.File]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(files.count == 1 ? "1 photo could not be exported:" : "\(files.count.formatted()) photos could not be exported:")
            ForEach(Array(files.prefix(showsAll ? files.count : 4).enumerated()), id: \.offset) { _, file in
                Text("\((file.path as NSString).lastPathComponent): \(file.problem ?? "nobody knows why").").foregroundStyle(Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if files.count > 4 {
                Button(showsAll ? "Show fewer" : "Show all \(files.count.formatted())") { showsAll.toggle() }.buttonStyle(.plain).underline().focusable(false)
            }
        }
    }

    private func show() {
        let files = job.files.compactMap(\.output).filter { access($0, F_OK) == 0 }
        if files.isEmpty { NSWorkspace.shared.open(URL(fileURLWithPath: job.folders[0])) }
        else { NSWorkspace.shared.activateFileViewerSelecting(files.prefix(200).map { URL(fileURLWithPath: $0) }) }
    }
}

/// The tab's name, and how much is on its way while one works somewhere else.
struct ExportTitle: View {
    @ObservedObject var queue: ExportQueue

    var body: some View {
        Text("Export" + (queue.waiting > 0 ? " (\(queue.waiting.formatted()) left)" : "")).monospacedDigit()
    }
}
