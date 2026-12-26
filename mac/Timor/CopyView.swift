/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import os
import SwiftUI

/// The window for photos on a card while it is open: where they go, and under which names.
@MainActor
final class CopyModel: ObservableObject, Identifiable {
    enum Part { case subfolder, names }

    /// What was chosen on the card.
    let folders: [String], card: String
    @Published var base: String { didSet { if base != oldValue { update() } } }
    @Published var subfolder: NamePattern { didSet { if subfolder != oldValue { update() } } }
    /// nil keeps the names of the camera.
    @Published var names: NamePattern? { didSet { if names != oldValue { update() } } }
    @Published var job: String { didSet { if job != oldValue { update() } } }
    /// The blocks that are being changed.
    @Published var editing: Part?

    /// While it looks at the photos on the card.
    @Published private(set) var progress = (done: 0, total: 0)
    @Published private(set) var source: CardSource?
    @Published private(set) var plan = CopyPlan()
    /// Why the photos can't go there, and how much room there is.
    @Published private(set) var problem: String?
    @Published private(set) var disk: Card.Volume?
    /// What is on screen is up to date.
    @Published private(set) var isCurrent = false
    /// The folders have changed since the last look.
    @Published private(set) var hasChanged = false

    private let queue = DispatchQueue(label: "card", qos: .userInitiated)
    private let twins = Twins()
    private let isClosed = OSAllocatedUnfairLock(initialState: false)
    private var turn = 0

    init(_ folders: [String], photos: [Photo], base: String, subfolder: NamePattern, names: NamePattern?, job: String) {
        self.folders = folders
        card = Set(folders.map(Card.name)).sorted().joined(separator: "”, “")
        self.base = base
        self.subfolder = subfolder
        var names = names
        names?[.sequence]?.start = 1
        self.names = names
        self.job = job
        let twins = twins, isClosed = isClosed
        queue.async { [weak self] in
            var source = CardSource(folders), last = DispatchTime.now()
            let total = source.groups.count
            source.look(Engine.look) { done in
                if done == 0 || DispatchTime.now() > last + 0.1 {
                    last = .now()
                    DispatchQueue.main.async { self?.progress = (done, total) }
                }
                return !isClosed.withLock { $0 }
            }
            if isClosed.withLock({ $0 }) { return }
            source.compare(with: photos, twins)
            DispatchQueue.main.async { [source] in
                self?.source = source
                self?.update()
            }
        }
    }

    func close() { isClosed.withLock { $0 = true } }

    var canCopy: Bool { source != nil && isCurrent && problem == nil && plan.problem == nil && !plan.isEmpty }

    /// The library has other photos now.
    func compare(with photos: [Photo]) {
        guard var source else { return }
        isCurrent = false
        queue.async { [twins, weak self] in
            source.compare(with: photos, twins)
            DispatchQueue.main.async { [source] in
                self?.source = source
                self?.update()
            }
        }
    }

    /// Look at the folder where the photos go, and make the names.
    func update() {
        hasChanged = false
        make { [weak self] _ in self?.isCurrent = true }
    }

    /// Whether everything is still as it is on screen. If not, the window shows how it is now.
    func check(_ done: @escaping (Bool) -> Void) {
        let old = plan
        make { [weak self] plan in
            guard let self else { return }
            isCurrent = true
            let isSame = plan.groups == old.groups && plan.there == old.there && canCopy
            hasChanged = !isSame
            done(isSame)
        }
    }

    private func make(_ done: @escaping (CopyPlan) -> Void) {
        guard let source else { return }
        turn += 1
        isCurrent = false
        let turn = turn, base = Card.real(base), subfolder = subfolder, names = names, job = job
        queue.async { [twins, folders, weak self] in
            let isLast = DispatchQueue.main.sync { self?.turn == turn }
            guard isLast else { return } // there is a newer one
            let plan = CopyPlan(source, to: base, subfolder: subfolder, names: names, job: job, twins)
            let problem = Card.problem(base, from: folders, bytes: plan.bytes), disk = Card.volume(base)
            DispatchQueue.main.async {
                guard let self, self.turn == turn else { return }
                self.plan = plan
                self.problem = problem
                self.disk = disk
                done(plan)
            }
        }
    }

    /// For the menus with formats: the first photo, or something like it.
    var example: NameFacts {
        source?.groups.first?.facts ?? NameFacts(taken: Date(timeIntervalSince1970: 1_798_034_709), maker: "Fujifilm", camera: "Fujifilm X-Pro3",
                                                 lens: "XF35mmF1.4 R", original: "DSCF0042.RAF")
    }
}

struct CopyView: View {
    @ObservedObject var library: Library
    @ObservedObject var model: CopyModel
    @FocusState private var isTypingJob: Bool

    private func photos(_ n: Int) -> String { n == 1 ? "1 photo" : "\(n.formatted()) photos" }
    /// All photos on the card are on this Mac already, or there are none.
    private var hasNothing: Bool { model.source != nil && model.isCurrent && model.plan.isEmpty && model.plan.problem == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Copy photos from “\(model.card)”").font(.system(size: 20, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            VStack(alignment: .leading, spacing: 10) {
                line("Copy to") {
                    Button("Choose…", action: chooseBase).buttonStyle(SmallButton())
                    Text((model.base as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.head).help(model.base)
                }
                line("Subfolder") {
                    subfolders
                    let name = model.subfolder.name(model.example, job: model.job, index: 0, count: 1).stem
                    Text(name.isEmpty ? "None" : name).foregroundStyle(Color.secondaryText).lineLimit(1)
                }
                line("Names") {
                    names
                    let first = model.plan.rows.first.map { ($0.new as NSString).lastPathComponent }
                    Text(first ?? "").foregroundStyle(Color.secondaryText).lineLimit(1).truncationMode(.middle)
                }
                if model.subfolder.has(.job) || model.names?.has(.job) ?? false {
                    line("Job name") {
                        Entry(words: "Such as Harbor", text: $model.job, width: 260, commit: { isTypingJob = false }, cancel: library.closeCopying).focused($isTypingJob)
                            .onAppear { isTypingJob = true }
                    }
                }
            }
            switch model.editing {
            case .subfolder:
                PatternEditor(pattern: $model.subfolder, job: $model.job, example: model.example, title: "Subfolder", kinds: [.date, .camera, .lens, .job],
                              asksJob: false, close: library.closeCopying)
            case .names:
                PatternEditor(pattern: Binding { model.names ?? .usual } set: { model.names = $0 }, job: $model.job, example: model.example, title: "New name",
                              kinds: NamePattern.Kind.allCases.filter { $0 != .stars }, asksJob: false, close: library.closeCopying)
            case nil: EmptyView()
            }
            preview
            messages
            HStack(spacing: 10) {
                if model.source != nil {
                    Text(room).foregroundStyle(Color.secondaryText).monospacedDigit()
                } else {
                    Text(model.progress.total == 0 ? "Looking for photos…" : "Looking at the photos: \(model.progress.done.formatted()) of \(model.progress.total.formatted())")
                        .foregroundStyle(Color.secondaryText).monospacedDigit()
                    ProgressView(value: Double(model.progress.done), total: Double(max(model.progress.total, 1))).progressViewStyle(.linear).tint(.accent).frame(width: 160)
                }
                Spacer()
                if hasNothing {
                    Button("Close") { library.closeCopying() }.buttonStyle(MainButton()).keyboardShortcut(.cancelAction)
                } else {
                    Button("Add them where they are") { library.addInPlace(model) }.buttonStyle(SmallButton())
                        .help("Nothing is copied. Metus Obscura can only show and export these photos while this disk is connected.")
                    Button("Cancel") { library.closeCopying() }.buttonStyle(SmallButton()).keyboardShortcut(.cancelAction)
                    Button(action) { library.copy(model) }
                        .disabled(!model.canCopy || library.isCopying)
                        .buttonStyle(MainButton())
                        .keyboardShortcut(.return, modifiers: .command) // not only Return, which ends typing
                }
            }
        }
        .padding(20)
        .frame(width: 900, height: 660)
        .background(Color.sidebar)
        .foregroundStyle(Color.primaryText)
        .font(.system(size: 13))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.update() }
    }

    private func line(_ name: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8) { // as in the PatternEditor
            Text(name).foregroundStyle(Color.secondaryText).frame(width: 84, alignment: .leading)
            content()
        }
        .frame(height: 26)
    }

    private var action: String {
        let plan = model.plan
        if plan.photos == 0 { return plan.there.isEmpty ? "Copy" : "Add \(photos(CopyPlan.count(plan.there)))" }
        return "Copy \(photos(plan.photos))"
    }

    private var room: String {
        let plan = model.plan
        var parts = [plan.photos == 0 ? "There is nothing to copy." : "\(photos(plan.photos)), \(Card.size(plan.bytes))."]
        if let disk = model.disk { parts.append("\(Card.size(disk.free)) are free on “\(disk.name)”.") }
        return parts.joined(separator: " ")
    }

    // MARK: choices

    private func chooseBase() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Where should the photos go?"
        panel.directoryURL = URL(fileURLWithPath: model.base)
        if panel.runModal() == .OK, let url = panel.url { model.base = url.path }
    }

    private static let date = NamePattern([.init(.date)], []), job = NamePattern([.init(.job)], [])
    private static let folders: [(name: String, pattern: NamePattern)] = [("Date and job name", .usualFolder), ("Date", date), ("Job name", job), ("No subfolder", NamePattern([], []))]

    private var subfolders: some View {
        let current = Self.folders.first { $0.pattern == model.subfolder }?.name
        return choice(current ?? "Own blocks", isEditing: model.editing == .subfolder) {
            ForEach(Self.folders, id: \.name) { folder in item(folder.name, current == folder.name) { model.subfolder = folder.pattern; model.editing = nil } }
            Divider()
            Button("Choose the blocks…") { model.editing = .subfolder }
        }
    }

    private var names: some View {
        let patterns = library.patterns, kept = "As the camera named them", usual = "Date, job name and number"
        let current = model.names.map { patterns.name(of: $0) ?? ($0 == .usual ? usual : "Own blocks") } ?? kept
        return choice(current, isEditing: model.editing == .names) {
            item(kept, current == kept) { model.names = nil; model.editing = nil }
            item(usual, current == usual) { model.names = .usual; model.editing = nil }
            ForEach(patterns.names, id: \.self) { name in item(name, current == name) { model.names = patterns[name]; model.editing = nil } }
            Divider()
            Button("Choose the blocks…") {
                if model.names == nil { model.names = patterns.last }
                model.editing = .names
            }
        }
    }

    private func choice(_ title: String, isEditing: Bool, @ViewBuilder _ items: () -> some View) -> some View {
        Menu(content: items) { MenuLabel(title: title) }.menuStyle(.button).buttonStyle(SmallButton()).menuIndicator(.hidden).fixedSize()
    }

    private func item(_ title: String, _ isOn: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { if isOn { Label(title, systemImage: "checkmark") } else { Text(title) } }
    }

    // MARK: what comes out

    private var preview: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("On the card").frame(width: 300, alignment: .leading)
                Text("In “\((model.base as NSString).lastPathComponent)”").frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(Color.secondaryText).padding(.horizontal, 10).frame(height: 28)
            Rectangle().fill(Color.border).frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.plan.rows) { row in
                        HStack(spacing: 12) {
                            Text(row.old).foregroundStyle(Color.secondaryText).frame(width: 300, alignment: .leading)
                            Text(row.new)
                            Spacer(minLength: 0)
                        }
                        .lineLimit(1).truncationMode(.middle).padding(.horizontal, 10).frame(height: 23)
                    }
                }
                .padding(.vertical, 4)
            }
            .overlay {
                if model.source == nil { Text("Looking at the photos…").foregroundStyle(Color.secondaryText) }
                else if model.source!.groups.isEmpty { Text("There are no photos here.").foregroundStyle(Color.secondaryText) }
                else if model.plan.rows.isEmpty, model.isCurrent, model.plan.problem == nil { Text("All photos are on this Mac already.").foregroundStyle(Color.secondaryText) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.window))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.border))
        .frame(minHeight: 120, maxHeight: .infinity)
    }

    private var messages: some View {
        VStack(alignment: .leading, spacing: 5) {
            if model.hasChanged { Text("The folders have changed. Please look at the names again.").fontWeight(.semibold) }
            if model.source != nil {
                if let problem = model.plan.problem ?? model.problem { Label(problem, systemImage: "exclamationmark.triangle.fill").fontWeight(.semibold) }
                if library.isCopying { Text("Another card is being copied. This one can follow when it is done.").fontWeight(.semibold) }
                ForEach(model.plan.notes, id: \.self) { Text($0).foregroundStyle(Color.secondaryText) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Progress, and afterwards what was copied and what is only on the card.
struct CopyStrip: View {
    @ObservedObject var library: Library
    let news: CopyNews

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if let result = news.result {
                    Text(result).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Close") { library.closeCopies() }.buttonStyle(SmallButton())
                } else {
                    Text("Copying from “\(news.card)” to “\(news.place)”: \(news.done.formatted()) of \(news.total.formatted())").monospacedDigit().lineLimit(1)
                    ProgressView(value: Double(news.bytes), total: Double(max(news.all, 1))).progressViewStyle(.linear).tint(.accent)
                    Text("\(Card.size(news.bytes)) of \(Card.size(news.all))").foregroundStyle(Color.secondaryText).monospacedDigit().fixedSize()
                    Button(news.isStopping ? "Stopping…" : "Stop") { library.stopCopying() }.buttonStyle(SmallButton()).disabled(news.isStopping)
                }
            }
            if !news.problems.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(news.problems.indices, id: \.self) { k in
                            let file = news.problems[k]
                            Text("\((file.path as NSString).lastPathComponent): \(file.reason)").foregroundStyle(Color.secondaryText).help(file.path)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(100, Double(news.problems.count) * 19))
            }
        }
        .focusable(false)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.raised)
    }
}

/// How far a copy from a card is.
struct CopyNews {
    var card: String, place: String
    /// Photos, and bytes of all files.
    var done = 0, total: Int, bytes: Int64 = 0, all: Int64
    var before: Int
    var problems: [(path: String, reason: String)] = []
    var isStopping = false
    /// In words, when it has ended.
    var result: String?
}
