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

/// The window for new names while it is open: the pattern, and what comes out.
@MainActor
final class RenameModel: ObservableObject, Identifiable {
    private(set) var photos: [Photo], known: [String: RenameSource.Known]
    /// Without counting several versions of one photo.
    @Published private(set) var asked: Int
    @Published var pattern: NamePattern { didSet { if pattern != oldValue { isAgreed = false; update() } } }
    @Published var job: String { didSet { if job != oldValue { isAgreed = false; update() } } }
    @Published private(set) var source: RenameSource?
    @Published private(set) var plan = RenamePlan()
    /// Why the last try did nothing.
    @Published var failure: String?
    /// The saved pattern is getting its name.
    @Published var isNaming = false
    /// Where the blocks are on screen.
    var frames: [NamePattern.Kind: CGRect] = [:]
    /// The names on screen are those of the pattern on screen.
    @Published private(set) var isCurrent = false

    /// The photos are still being imported, and more of them come. Nothing gets a new name before all are there.
    let isImport: Bool
    @Published var progress = (done: 0, total: 0)
    @Published var isComplete: Bool { didSet { if isComplete != oldValue { look() } } }
    /// These names are right, as soon as everything is there.
    @Published var isAgreed = false
    var onReady: () -> Void = {}

    private let queue = DispatchQueue(label: "new names", qos: .userInteractive)
    private var turn = 0
    /// While it looks at the files, and whether there are more by now.
    private var isLooking = false, hasMore = false

    init(_ photos: [Photo], known: [String: RenameSource.Known], _ patterns: NamePatterns, isImport: Bool = false) {
        self.photos = photos
        self.isImport = isImport
        isComplete = !isImport
        asked = Set(photos.map(\.path)).count
        self.known = known
        var last = patterns.last
        last[.sequence]?.start = 1 // a new series
        pattern = last
        job = patterns.job
        look()
    }

    var canRename: Bool { isComplete && isCurrent && plan.canRename }

    func add(_ photos: [Photo], known: [String: RenameSource.Known]) {
        self.photos = photos
        self.known = known
        asked = Set(photos.map(\.path)).count
        look()
    }

    /// Look at the files again. While photos arrive this is not done for each of them.
    func look() {
        if isLooking { hasMore = true; return }
        isLooking = true
        let photos = photos, known = known
        queue.async { [weak self] in
            let source = RenameSource(photos, known: known)
            DispatchQueue.main.async {
                guard let self else { return }
                self.source = source
                self.isLooking = false
                self.update()
                if self.hasMore { self.hasMore = false; self.look() }
            }
        }
    }

    func changed(_ source: RenameSource) {
        self.source = source
        failure = "The files in the folder have changed. Please look at the names again."
        update()
    }

    private func update() {
        guard let source else { return }
        turn += 1
        isCurrent = false
        let turn = turn, pattern = pattern, job = job
        queue.async { [weak self] in
            let isLast = DispatchQueue.main.sync { self?.turn == turn }
            guard isLast else { return } // there is a newer one
            let plan = RenamePlan(source, pattern, job: job)
            DispatchQueue.main.async {
                guard let self, self.turn == turn else { return }
                self.plan = plan
                self.isCurrent = true
                // all photos are there, and somebody has said that these are the names
                guard self.isAgreed, self.isComplete, !self.isLooking else { return }
                self.isAgreed = false
                if plan.canRename { self.onReady() }
            }
        }
    }

    /// For the menus with formats: the first photo, or something like it.
    var example: NameFacts {
        source?.groups.first?.facts ?? NameFacts(taken: Date(timeIntervalSince1970: 1_798_034_709), maker: "Nikon", camera: "Nikon Z 7II",
                                                 lens: "Z 50mm f/1.8 S", original: "IMG_0042.NEF", stars: 4)
    }
}

struct RenameView: View {
    @ObservedObject var library: Library
    @ObservedObject var model: RenameModel
    @State private var name = ""
    @State private var showsLeftOut = false
    @FocusState private var isTypingName: Bool

    private func photos(_ n: Int) -> String { n == 1 ? "1 photo" : "\(n.formatted()) photos" }

    private var title: String {
        if !model.isImport { return "Rename \(photos(model.asked))" }
        switch model.asked {
        case 0: return "Rename the imported photos"
        case 1: return "Rename 1 imported photo"
        default: return "Rename \(model.asked.formatted()) imported photos"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title)
                    .font(.system(size: 20, weight: .semibold)).monospacedDigit()
                Spacer()
                patterns
            }
            if model.isNaming { naming }
            PatternEditor(pattern: $model.pattern, job: $model.job, example: model.example, title: "New name", beginsWithJob: true, close: library.closeRenaming,
                          framed: { model.frames[$0] = $1 })
            preview
            messages
            HStack(spacing: 10) {
                if model.isComplete {
                    Text("Only the names change. The photos themselves, their dates and their marks stay as they are.").foregroundStyle(Color.secondaryText)
                } else {
                    Text(model.progress.total == 0 ? "Looking for photos…" : "Importing: \(model.progress.done.formatted()) of \(model.progress.total.formatted()) files")
                        .foregroundStyle(Color.secondaryText).monospacedDigit()
                    ProgressView(value: Double(model.progress.done), total: Double(max(model.progress.total, 1))).progressViewStyle(.linear).tint(.accent).frame(width: 160)
                }
                Spacer()
                Button(model.isImport ? "Keep the names" : "Cancel") { library.closeRenaming() }.buttonStyle(SmallButton()).keyboardShortcut(.cancelAction)
                Group {
                    if model.isComplete {
                        Button(library.isRenaming ? "Renaming…" : "Rename \(photos(model.plan.photos))") { library.rename(model) }
                            .disabled(!model.canRename || library.isRenaming)
                    } else { // with these names, once everything is there
                        Button(model.isAgreed ? "Waiting for the import…" : "Rename when the import is done") { model.isAgreed = true }
                            .disabled(model.isAgreed || model.pattern.blocks.isEmpty)
                    }
                }
                .buttonStyle(MainButton())
                .keyboardShortcut(.return, modifiers: .command) // not only Return, which ends typing
            }
        }
        .padding(20)
        .frame(width: 900, height: 660)
        .background(Color.sidebar)
        .foregroundStyle(Color.primaryText)
        .font(.system(size: 13))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.look() }
    }

    // MARK: saved patterns

    private var patterns: some View {
        let known = library.patterns.names, current = library.patterns.name(of: model.pattern)
        return Menu {
            ForEach(known, id: \.self) { name in
                Button { library.patterns[name].map { model.pattern = $0 } } label: {
                    if current == name { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
            Button("Date, job name and number") { model.pattern = .usual }
            Divider()
            Button("Save this name pattern…") { model.isNaming = true; name = current ?? ""; isTypingName = true }.disabled(model.pattern.blocks.isEmpty)
            if !known.isEmpty {
                Menu("Delete a name pattern") { ForEach(known, id: \.self) { name in Button(name) { library.setPattern(name, nil) } } }
            }
        } label: {
            MenuLabel(title: current.map { "Name pattern: \($0)" } ?? "Name patterns")
        }
        .menuStyle(.button).buttonStyle(SmallButton()).menuIndicator(.hidden).fixedSize()
    }

    private var naming: some View {
        let isKnown = library.patterns[name.trimmingCharacters(in: .whitespaces)] != nil
        func save() {
            let name = name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            library.setPattern(name, model.pattern)
            model.isNaming = false
        }
        return HStack(spacing: 6) {
            Text("Name for this pattern").foregroundStyle(Color.secondaryText).padding(.trailing, 4)
            Entry(words: "Name", text: $name, width: 240, commit: save, cancel: { model.isNaming = false }).focused($isTypingName)
                .onAppear { isTypingName = true }
            Button(isKnown ? "Replace" : "Save", action: save).buttonStyle(SmallButton()).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Not now") { model.isNaming = false }.buttonStyle(SmallButton())
            if isKnown { Text("There is one with this name already.").foregroundStyle(Color.secondaryText) }
        }
    }

    // MARK: what comes out

    private var preview: some View {
        // files with edits only show up if something is wrong with them
        let rows = model.plan.rows.filter { $0.file.kind != .sidecar || $0.problem != nil }
        let sorted = model.plan.problems == 0 ? rows : rows.filter { $0.problem != nil } + rows.filter { $0.problem == nil }
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Old name").frame(width: 300, alignment: .leading)
                Text("New name").frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(Color.secondaryText).padding(.horizontal, 10).frame(height: 28)
            Rectangle().fill(Color.border).frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(sorted) { row in
                        HStack(spacing: 12) {
                            Text(row.file.name).foregroundStyle(Color.secondaryText).frame(width: 300, alignment: .leading).help(row.file.folder)
                            Text(row.new.isEmpty ? " " : row.new)
                            if let problem = row.problem {
                                Label(problem.words, systemImage: "exclamationmark.triangle.fill").fontWeight(.semibold)
                            } else if !row.changes {
                                Text("stays as it is").foregroundStyle(Color.secondaryText)
                            }
                            Spacer(minLength: 0)
                        }
                        .lineLimit(1).truncationMode(.middle).padding(.horizontal, 10).frame(height: 23)
                    }
                }
                .padding(.vertical, 4)
            }
            .overlay {
                if model.source == nil || !model.isComplete && rows.isEmpty { Text("Looking at the files…").foregroundStyle(Color.secondaryText) }
                else if rows.isEmpty { Text("No photo can be renamed.").foregroundStyle(Color.secondaryText) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.window))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.border))
        .frame(minHeight: 120, maxHeight: .infinity)
    }

    private var messages: some View {
        let plan = model.plan, left = model.source?.leftOut ?? []
        return VStack(alignment: .leading, spacing: 5) {
            if let failure = model.failure { Text(failure).fontWeight(.semibold) }
            if plan.problems > 0 {
                Text("\(plan.problems == 1 ? "1 name has" : "\(plan.problems.formatted()) names have") a problem. "
                     + (model.pattern.has(.sequence) ? "Change the text or the job name." : "Add a sequence number to make every name different.")).fontWeight(.semibold)
            } else if plan.changes == 0, !plan.rows.isEmpty { Text("All names are like this already.") }
            ForEach(RenameSource.Reason.allCases, id: \.self) { reason in
                let some = left.filter { $0.reason == reason }
                if !some.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(reason.words(some.count))
                        Button(showsLeftOut ? "Hide them" : "Show them") { showsLeftOut.toggle() }.buttonStyle(.plain).underline()
                    }
                    if showsLeftOut {
                        ScrollView { Text(some.map(\.name).joined(separator: ", ")).foregroundStyle(Color.secondaryText).frame(maxWidth: .infinity, alignment: .leading) }
                            .frame(maxHeight: 54).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            ForEach(plan.notes, id: \.self) { Text($0).foregroundStyle(Color.secondaryText) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
