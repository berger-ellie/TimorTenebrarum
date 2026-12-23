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

/// The window for new names while it is open: the pattern, and what comes out.
@MainActor
final class RenameModel: ObservableObject, Identifiable {
    let photos: [Photo], known: [String: Int32]
    @Published var pattern: NamePattern { didSet { if pattern != oldValue { update() } } }
    @Published var job: String { didSet { if job != oldValue { update() } } }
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

    private let queue = DispatchQueue(label: "new names", qos: .userInteractive)
    private var turn = 0

    init(_ photos: [Photo], known: [String: Int32], _ patterns: NamePatterns) {
        self.photos = photos
        self.known = known
        var last = patterns.last
        last[.sequence]?.start = 1 // a new series
        pattern = last
        job = patterns.job
        look()
    }

    var canRename: Bool { isCurrent && plan.canRename }

    /// Look at the files again.
    func look() {
        let photos = photos, known = known
        queue.async { [weak self] in
            let source = RenameSource(photos, known: known)
            DispatchQueue.main.async { self?.source = source; self?.update() }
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
    @State private var dragged: (kind: NamePattern.Kind, by: CGSize, target: NamePattern.Kind?)?
    @State private var showsLeftOut = false
    @State private var start = ""
    @FocusState private var focus: Focus?
    private enum Focus { case job, name }

    private func photos(_ n: Int) -> String { n == 1 ? "1 photo" : "\(n.formatted()) photos" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Rename \(photos(model.photos.count))").font(.system(size: 20, weight: .semibold))
                Spacer()
                patterns
            }
            if model.isNaming { naming }
            VStack(alignment: .leading, spacing: 8) {
                Text("New name. Click a block to take it out.").foregroundStyle(Color.secondaryText)
                row
            }
            unused
            settings
            preview
            messages
            HStack(spacing: 10) {
                Text("Only the names change. The photos themselves, their dates and their marks stay as they are.").foregroundStyle(Color.secondaryText)
                Spacer()
                Button("Cancel") { library.closeRenaming() }.buttonStyle(SmallButton()).keyboardShortcut(.cancelAction)
                Button(library.isRenaming ? "Renaming…" : "Rename \(photos(model.plan.photos))") { library.rename(model) }
                    .buttonStyle(MainButton()).disabled(!model.canRename || library.isRenaming)
                    .keyboardShortcut(.return, modifiers: .command) // not only Return, which ends typing
            }
        }
        .padding(20)
        .frame(width: 900, height: 660)
        .background(Color.sidebar)
        .foregroundStyle(Color.primaryText)
        .font(.system(size: 13))
        .onAppear { start = "\(model.pattern[.sequence]?.start ?? 1)"; if model.pattern.has(.job) { focus = .job } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.look() }
    }

    // MARK: the pattern

    /// The blocks, with fields for text around and between them.
    private var row: some View {
        Flow(spacing: 5) {
            ForEach(0..<(model.pattern.blocks.count + 1), id: \.self) { k in
                text(k)
                if k < model.pattern.blocks.count {
                    let kind = model.pattern.blocks[k].kind
                    block(kind)
                }
            }
        }
        .coordinateSpace(.named("row"))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.window))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.border))
    }

    /// Not a button, because a button cannot be dragged.
    private func block(_ kind: NamePattern.Kind) -> some View {
        let isDragged = dragged?.kind == kind, isTarget = !isDragged && dragged?.target == kind
        return HStack(spacing: 7) {
            Text(kind.title).fontWeight(.medium)
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.secondaryText)
        }
        .padding(.horizontal, 10).frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.raised))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(isTarget ? Color.primaryText : Color(nsColor: Look.color(0x4c4c4c)), lineWidth: isTarget ? 2 : 1))
        .contentShape(Rectangle())
        .offset(isDragged ? dragged!.by : .zero)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("row")) } action: { model.frames[kind] = $0 }
        .zIndex(isDragged ? 1 : 0)
        .onTapGesture { model.pattern.remove(kind) }
        .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named("row"))
            .onChanged { drag in
                let others = model.pattern.blocks.map(\.kind).filter { model.frames[$0]?.insetBy(dx: -8, dy: -4).contains(drag.location) ?? false }
                dragged = (kind, drag.translation, others.first)
            }
            .onEnded { _ in
                if let target = dragged?.target, let at = model.pattern.blocks.firstIndex(where: { $0.kind == target }) { model.pattern.move(kind, to: at) }
                dragged = nil
            })
        .help("Click to take it out. Drag it to another block to change the order.")
        .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton).accessibilityLabel("Take out \(kind.title)")
        .accessibilityAction { model.pattern.remove(kind) }
    }

    private func text(_ k: Int) -> some View {
        let blocks = model.pattern.blocks, text = model.pattern.texts[k]
        let place = blocks.isEmpty ? "Text" : k == 0 ? "Text before \(blocks[0].kind.title)" : k == blocks.count ? "Text after \(blocks[k - 1].kind.title)"
            : "Text between \(blocks[k - 1].kind.title) and \(blocks[k].kind.title)"
        let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
        return TextField("", text: Binding { text } set: { model.pattern.setText($0, at: k) })
            .textFieldStyle(.plain).multilineTextAlignment(.center).onExitCommand(perform: library.closeRenaming)
            .frame(width: min(300, max(16, width + 12)), height: 26)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.bar))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.border))
            .help(place + ". Click to type.").accessibilityLabel(place)
    }

    private var unused: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Add a block").foregroundStyle(Color.secondaryText).frame(width: 84, alignment: .leading)
            Flow {
                ForEach(NamePattern.Kind.allCases.filter { !model.pattern.has($0) }, id: \.self) { kind in
                    Button(kind.title) { model.pattern.add(kind); if kind == .job { focus = .job } }.buttonStyle(SmallButton())
                }
            }
            if model.pattern.blocks.count == NamePattern.Kind.allCases.count { Text("All blocks are in the name.").foregroundStyle(Color.secondaryText) }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !model.pattern.blocks.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Formats").foregroundStyle(Color.secondaryText).frame(width: 84, alignment: .leading)
                    Flow { ForEach(model.pattern.blocks, id: \.kind) { block in formats(block) } }
                }
            }
            HStack(spacing: 8) {
                if model.pattern.has(.job) {
                    Text("Job name").foregroundStyle(Color.secondaryText).frame(width: 84, alignment: .leading)
                    Entry(words: "Such as Harbor", text: $model.job, width: 260, commit: { focus = nil }, cancel: library.closeRenaming).focused($focus, equals: .job)
                }
                if model.pattern.has(.sequence) {
                    Text("Numbers start at").foregroundStyle(Color.secondaryText).padding(.leading, model.pattern.has(.job) ? 14 : 0)
                    Entry(words: "1", text: $start, width: 70, commit: { focus = nil }, cancel: library.closeRenaming)
                        .onChange(of: start) {
                            let digits = String(start.filter { $0.isASCII && $0.isNumber }.prefix(6))
                            if digits != start { start = digits }
                            model.pattern[.sequence]?.start = Int(digits) ?? 1
                        }
                }
            }
        }
    }

    private func formats(_ block: NamePattern.Block) -> some View {
        let kind = block.kind, place = model.pattern.blocks.firstIndex { $0.kind == kind } ?? 0
        func example(_ format: NamePattern.Format) -> String {
            kind == .sequence ? NamePattern.number(block.start, digits: format.digits)
                : kind.value(model.example, job: model.job.isEmpty ? "Old Harbor" : model.job, format) ?? kind.substitute
        }
        return Menu("\(kind.title): \(kind.words(block.format))") {
            ForEach(kind.formats, id: \.self) { format in
                Button { model.pattern[kind]?.format = format } label: {
                    let words = "\(kind.words(format)): \(NamePattern.allowed(example(format)).0)"
                    if format == block.format { Label(words, systemImage: "checkmark") } else { Text(words) }
                }
            }
            Divider()
            Button("Move to the left") { model.pattern.move(kind, to: place - 1) }.disabled(place == 0)
            Button("Move to the right") { model.pattern.move(kind, to: place + 1) }.disabled(place == model.pattern.blocks.count - 1)
        }
        .menuStyle(.button).buttonStyle(SmallButton()).fixedSize()
    }

    // MARK: saved patterns

    private var patterns: some View {
        let known = library.patterns.names, current = library.patterns.name(of: model.pattern)
        return Menu(current.map { "Name pattern: \($0)" } ?? "Name patterns") {
            ForEach(known, id: \.self) { name in
                Button { library.patterns[name].map { model.pattern = $0; start = "\($0[.sequence]?.start ?? 1)" } } label: {
                    if current == name { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
            Button("Date, job name and number") { model.pattern = .usual; start = "1" }
            Divider()
            Button("Save this name pattern…") { model.isNaming = true; name = current ?? ""; focus = .name }.disabled(model.pattern.blocks.isEmpty)
            if !known.isEmpty {
                Menu("Delete a name pattern") { ForEach(known, id: \.self) { name in Button(name) { library.setPattern(name, nil) } } }
            }
        }
        .menuStyle(.button).buttonStyle(SmallButton()).fixedSize()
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
            Entry(words: "Name", text: $name, width: 240, commit: save, cancel: { model.isNaming = false }).focused($focus, equals: .name)
                .onAppear { focus = .name }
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
                if model.source == nil { Text("Looking at the files…").foregroundStyle(Color.secondaryText) }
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
