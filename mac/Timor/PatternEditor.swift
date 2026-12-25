/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import SwiftUI

/// A name made of blocks: which ones, in what order, what is between them, and how each
/// one is written.
struct PatternEditor: View {
    @Binding var pattern: NamePattern
    @Binding var job: String
    /// For the menus with formats.
    let example: NameFacts
    let title: String
    /// The blocks to choose from.
    var kinds = NamePattern.Kind.allCases
    /// There is a field for the job name. Typing can go into it at first.
    var asksJob = true, beginsWithJob = false
    /// For Esc in one of the fields.
    let close: () -> Void
    /// Hears where the blocks are on screen; the test of renaming drags them.
    var framed: (NamePattern.Kind, CGRect) -> Void = { _, _ in }

    /// Where the blocks are on screen. Nothing has to be drawn again when they move.
    private final class Places { var frames: [NamePattern.Kind: CGRect] = [:] }
    @State private var places = Places()
    @State private var dragged: (kind: NamePattern.Kind, by: CGSize, target: NamePattern.Kind?)?
    @State private var start = ""
    @FocusState private var isTypingJob: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(title). Click a block to take it out.").foregroundStyle(Color.secondaryText)
                row
            }
            unused
            if !pattern.blocks.isEmpty { settings }
        }
        .onAppear { start = "\(first)"; if beginsWithJob, pattern.has(.job) { isTypingJob = true } }
        .onChange(of: first) { if Int(start) ?? 1 != first { start = "\(first)" } } // another pattern
    }

    private var first: Int { pattern[.sequence]?.start ?? 1 }

    /// The blocks, with fields for text around and between them.
    private var row: some View {
        Flow(spacing: 5) {
            ForEach(0..<(pattern.blocks.count + 1), id: \.self) { k in
                text(k)
                if k < pattern.blocks.count {
                    let kind = pattern.blocks[k].kind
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
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("row")) } action: { places.frames[kind] = $0; framed(kind, $0) }
        .zIndex(isDragged ? 1 : 0)
        .onTapGesture { pattern.remove(kind) }
        .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named("row"))
            .onChanged { drag in
                let others = pattern.blocks.map(\.kind).filter { places.frames[$0]?.insetBy(dx: -8, dy: -4).contains(drag.location) ?? false }
                dragged = (kind, drag.translation, others.first)
            }
            .onEnded { _ in
                if let target = dragged?.target, let at = pattern.blocks.firstIndex(where: { $0.kind == target }) { pattern.move(kind, to: at) }
                dragged = nil
            })
        .help("Click to take it out. Drag it to another block to change the order.")
        .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton).accessibilityLabel("Take out \(kind.title)")
        .accessibilityAction { pattern.remove(kind) }
    }

    private func text(_ k: Int) -> some View {
        let blocks = pattern.blocks, text = pattern.texts[k]
        let place = blocks.isEmpty ? "Text" : k == 0 ? "Text before \(blocks[0].kind.title)" : k == blocks.count ? "Text after \(blocks[k - 1].kind.title)"
            : "Text between \(blocks[k - 1].kind.title) and \(blocks[k].kind.title)"
        let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
        return TextField("", text: Binding { text } set: { pattern.setText($0, at: k) })
            .textFieldStyle(.plain).multilineTextAlignment(.center).onExitCommand(perform: close)
            .frame(width: min(300, max(16, width + 12)), height: 26)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.bar))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.border))
            .help(place + ". Click to type.").accessibilityLabel(place)
    }

    private var unused: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Add a block").foregroundStyle(Color.secondaryText).frame(width: 84, alignment: .leading)
            if kinds.allSatisfy(pattern.has) {
                Text("All blocks are in the name.").foregroundStyle(Color.secondaryText)
            } else {
                Flow {
                    ForEach(kinds.filter { !pattern.has($0) }, id: \.self) { kind in
                        Button(kind.title) { pattern.add(kind); if kind == .job { isTypingJob = true } }.buttonStyle(SmallButton())
                    }
                }
            }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Formats").foregroundStyle(Color.secondaryText).frame(width: 84, alignment: .leading)
                Flow { ForEach(pattern.blocks, id: \.kind) { block in formats(block) } }
            }
            let hasJob = pattern.has(.job) && asksJob
            if hasJob || pattern.has(.sequence) {
                HStack(spacing: 8) {
                    if hasJob {
                        Text("Job name").foregroundStyle(Color.secondaryText).frame(width: 84, alignment: .leading)
                        Entry(words: "Such as Harbor", text: $job, width: 260, commit: { isTypingJob = false }, cancel: close).focused($isTypingJob)
                    }
                    if pattern.has(.sequence) {
                        Text("First number").foregroundStyle(Color.secondaryText).frame(width: 84, alignment: .leading).padding(.leading, hasJob ? 14 : 0)
                        Entry(words: "1", text: $start, width: 70, commit: { isTypingJob = false }, cancel: close)
                            .onChange(of: start) {
                                let digits = String(start.filter { $0.isASCII && $0.isNumber }.prefix(6))
                                if digits != start { start = digits }
                                pattern[.sequence]?.start = Int(digits) ?? 1
                            }
                    }
                }
            }
        }
    }

    private func formats(_ block: NamePattern.Block) -> some View {
        let kind = block.kind, place = pattern.blocks.firstIndex { $0.kind == kind } ?? 0
        func example(_ format: NamePattern.Format) -> String {
            kind == .sequence ? NamePattern.number(block.start, digits: format.digits)
                : kind.value(self.example, job: job.isEmpty ? "Old Harbor" : job, format) ?? kind.substitute
        }
        return Menu {
            ForEach(kind.formats, id: \.self) { format in
                Button { pattern[kind]?.format = format } label: {
                    let words = "\(kind.words(format)): \(NamePattern.allowed(example(format)).0)"
                    if format == block.format { Label(words, systemImage: "checkmark") } else { Text(words) }
                }
            }
            Divider()
            Button("Move to the left") { pattern.move(kind, to: place - 1) }.disabled(place == 0)
            Button("Move to the right") { pattern.move(kind, to: place + 1) }.disabled(place == pattern.blocks.count - 1)
        } label: {
            MenuLabel(title: "\(kind.title): \(kind.words(block.format))")
        }
        .menuStyle(.button).buttonStyle(SmallButton()).menuIndicator(.hidden).fixedSize()
    }
}
