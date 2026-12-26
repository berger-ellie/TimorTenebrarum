/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import SwiftUI

struct AppView: View {
    @ObservedObject var library: Library
    let grid: GridView
    private var tab: Library.Tab { library.tab }

    var body: some View {
        VStack(spacing: 0) {
            ZStack { // the grid stays where it was while another tab is open
                CullingView(library: library, grid: grid).opacity(tab == .culling ? 1 : 0)
                    .allowsHitTesting(tab == .culling).accessibilityHidden(tab != .culling)
                switch tab {
                case .culling: EmptyView()
                case .adjust, .edit: AdjustView(library: library)
                case .export: ExportView(library: library)
                }
            }
            Rectangle().fill(Color.border).frame(height: 1)
            tabs
        }
        .background(Color.window)
        .foregroundStyle(Color.primaryText)
        .font(.system(size: 13))
        .frame(minWidth: 1100, minHeight: 560)
        .sheet(item: $library.renaming) { RenameView(library: library, model: $0).interactiveDismissDisabled() }
        .sheet(item: $library.choosing) { CopyView(library: library, model: $0).interactiveDismissDisabled() }
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(Library.Tab.allCases, id: \.self) { item in
                Button { library.tab = item } label: {
                    Group { if item == .export { ExportTitle(queue: library.queue) } else { Text(item.rawValue) } }
                        .fontWeight(tab == item ? .semibold : .regular)
                        .foregroundStyle(tab == item ? Color.primaryText : .secondaryText)
                        .frame(width: 130, height: 42)
                        .contentShape(Rectangle())
                        .overlay(alignment: .top) {
                            if tab == item { Rectangle().fill(Color.accent).frame(height: 2) }
                        }
                }
                .buttonStyle(.plain).focusable(false)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
        .background(Color.bar)
    }
}

private struct CullingView: View {
    @ObservedObject var library: Library
    let grid: GridView

    var body: some View {
        VStack(spacing: 0) {
            TopBar(library: library)
            Rectangle().fill(Color.border).frame(height: 1)
            if library.counts.all > 0 { FilterBar(library: library) }
            if let problem = library.problem {
                Text(problem).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 8).background(Color.raised)
            }
            if let news = library.importing { ImportStrip(library: library, news: news) }
            if let news = library.copying { CopyStrip(library: library, news: news) }
            if library.removed != (0, 0) { RemovedStrip(library: library) }
            if let news = library.applying { LookStrip(library: library, news: news) }
            if let finder = library.finder {
                Rectangle().fill(Color.border).frame(height: 1)
                StackStrip(library: library, finder: finder)
            }
            if let renamed = library.renamed { RenamedStrip(library: library, words: renamed.words, canUndo: renamed.canUndo) }
            HStack(spacing: 0) {
                ZStack { // the grid stays where it was, and gets the keys
                    let isGrid = library.mode == .grid
                    GridHolder(grid: grid).opacity(isGrid ? 1 : 0).allowsHitTesting(isGrid).accessibilityHidden(!isGrid)
                    if library.counts.shown > 0 {
                        switch library.mode {
                        case .grid: EmptyView()
                        case .single: SingleView(library: library)
                        case .compare: CompareView(library: library)
                        case .survey: SurveyView(library: library)
                        }
                    }
                }
                .overlay { empty }
                Rectangle().fill(Color.border).frame(width: 1)
                Sidebar(library: library).frame(width: 330)
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if library.counts.shown == 0, library.importing?.finished ?? true, !library.isCopying, library.problem == nil {
            VStack(spacing: 8) {
                if !library.isReady {
                    Text("Opening your photos…").foregroundStyle(Color.secondaryText)
                } else if library.counts.all == 0 {
                    Text("No photos yet").font(.system(size: 20, weight: .semibold))
                    Text("Import a folder, and its photos stay where they are. Import a memory card, and they are copied to your Mac.").foregroundStyle(Color.secondaryText)
                } else {
                    let areRejected = library.filter.isEmpty
                    Text(areRejected ? "All photos are rejected" : "No photo matches the filters")
                        .font(.system(size: 20, weight: .semibold))
                    Button(areRejected ? "Show rejected" : "Clear filters") {
                        if areRejected { library.filter.showsRejected = true } else { library.filter = Filter() }
                    }
                    .buttonStyle(MainButton()).focusable(false).padding(.top, 6)
                }
            }
        }
    }
}

private struct GridHolder: NSViewRepresentable {
    let grid: GridView

    func makeNSView(context: Context) -> NSScrollView { grid.scrollView() }
    func updateNSView(_ view: NSScrollView, context: Context) {}
}

private struct TopBar: View {
    @ObservedObject var library: Library

    var body: some View {
        HStack(spacing: 16) {
            Button("Import…") { library.chooseFolder() }
                .buttonStyle(MainButton()).disabled(!library.isReady)
            Text(summary).foregroundStyle(Color.secondaryText).monospacedDigit().lineLimit(1)
            Spacer()
            Toggle("Move on after marking", isOn: $library.movesOn)
            HStack(spacing: 0) {
                ForEach(Library.Mode.allCases, id: \.self) { mode in
                    let isOn = library.mode == mode
                    Button { library.show(mode) } label: {
                        Text(mode.rawValue).fontWeight(isOn ? .semibold : .regular)
                            .foregroundStyle(isOn ? Color.window : .primaryText)
                            .frame(width: 72, height: 28)
                            .background(isOn ? Color.secondaryText : .raised)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: Look.color(0x4c4c4c))))
            .disabled(library.counts.shown == 0)
            Button("Stack similar…") { library.startStacking() }.buttonStyle(SmallButton(isOn: library.finder != nil)).disabled(library.counts.shown == 0)
                .help("Find shots that were taken one after the other and look alike, so that they can take one place in the grid")
            Button("Rename…") { library.startRenaming() }.buttonStyle(SmallButton()).disabled(!library.canRename)
                .help("Give the selected photos new names, or all that are shown if only one is selected")
        }
        .toggleStyle(.checkbox).tint(.accent).focusable(false)
        .padding(.horizontal, 14).frame(height: 50)
    }

    private var summary: String {
        let c = library.counts
        guard c.all > 0 else { return "" }
        let hidden = library.filter.showsRejected ? 0 : c.rejected, matching = c.shown + c.inside
        return [(matching < c.all ? "\(matching.formatted()) of " : "") + (c.all == 1 ? "1 photo" : "\(c.all.formatted()) photos"),
                c.inside > 0 ? "\(c.inside.formatted()) inside closed stacks" : nil,
                hidden > 0 ? "\(hidden.formatted()) rejected and hidden" : nil,
                c.selected > 1 ? "\(c.selected.formatted()) selected" : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.fontWeight(.semibold).foregroundStyle(isEnabled ? Color.window : .secondaryText)
            .padding(.horizontal, 14).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 6).fill(isEnabled ? Color.accent : .raised))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isEnabled ? Color.clear : .border))
            .opacity(isEnabled && configuration.isPressed ? 0.8 : 1)
    }
}

struct SmallButton: ButtonStyle {
    var isOn = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.lineLimit(1).foregroundStyle(isOn ? Color.window : .primaryText)
            .padding(.horizontal, 10).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 5).fill(isOn ? Color.secondaryText : .raised))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: Look.color(0x4c4c4c))))
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}

/// For a menu that looks like a SmallButton: the arrows say that there is more to choose from.
struct MenuLabel: View {
    let title: String

    var body: some View {
        // the arrows on top, so that they don't move the line that other texts next to it stand on
        Text(title).padding(.trailing, 15).overlay(alignment: .trailing) {
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.secondaryText)
        }
    }
}

/// Progress, and afterwards what was added and what could not be read.
private struct ImportStrip: View {
    @ObservedObject var library: Library
    let news: ImportNews

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if news.finished {
                    Text(result)
                    Spacer()
                    Button("Close") { library.closeImport() }.buttonStyle(SmallButton())
                } else {
                    Text(news.total == 0 ? "Looking for photos in “\(folder)”…"
                         : "Importing “\(folder)”: \(news.done.formatted()) of \(news.total.formatted()) files").monospacedDigit()
                    ProgressView(value: Double(news.done), total: Double(max(news.total, 1)))
                        .progressViewStyle(.linear).tint(.accent)
                    Button("Stop") { library.stopImport() }.buttonStyle(SmallButton())
                }
            }
            if !library.troubles.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(library.troubles.indices, id: \.self) { k in
                            let file = library.troubles[k]
                            Text("\((file.path as NSString).lastPathComponent): \(file.reason)")
                                .foregroundStyle(Color.secondaryText).help(file.path)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(100, Double(library.troubles.count) * 19))
            }
        }
        .focusable(false)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.raised)
    }

    private var folder: String { (news.folder as NSString).lastPathComponent }

    private var result: String {
        func photos(_ n: Int) -> String { n == 1 ? "1 photo" : "\(n.formatted()) photos" }
        let cut = library.troubles.filter(\.isAdded).count, failed = library.troubles.count - cut
        var parts = [news.done < news.total ? "Stopped after adding \(photos(news.added))."
                     : news.total == 0 ? "No photos found in “\(folder)”." : news.added == 0 ? "No new photos in “\(folder)”." : "Added \(photos(news.added))."]
        if news.skipped > 0 { parts.append("\(news.skipped.formatted()) \(news.skipped == 1 ? "was" : "were") in the library already.") }
        if failed > 0 { parts.append("\(failed == 1 ? "1 file" : "\(failed.formatted()) files") can’t be read.") }
        if cut > 0 {
            parts.append(cut == 1 ? "1 photo is cut off: a part of the file is missing. Copy it from the card again if you can."
                         : "\(cut.formatted()) photos are cut off: a part of each file is missing. Copy them from the card again if you can.")
        }
        return parts.joined(separator: " ")
    }
}

/// After photos were removed from the library.
struct RemovedStrip: View {
    @ObservedObject var library: Library

    private var words: String {
        let photos = library.removed.photos, versions = library.removed.versions
        let version = versions == 1 ? "1 version" : "\(versions.formatted()) versions"
        if photos == 0 { return versions == 1 ? "Removed 1 version. The photo is still in the library." : "Removed \(version). The photos are still in the library." }
        let photo = photos == 1 ? "1 photo" : "\(photos.formatted()) photos"
        return "Removed \(photo)\(versions > 0 ? " and \(version) of others" : "") from the library. "
            + (photos == 1 ? "The file is still in its folder." : "The files are still in their folders.")
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(words)
            Spacer()
            Button("Undo") { library.undo() }.buttonStyle(SmallButton())
            Button("Close") { library.closeNotice() }.buttonStyle(SmallButton())
        }
        .focusable(false)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.raised)
    }
}

/// What a rename did, also one that was interrupted before this start.
private struct RenamedStrip: View {
    @ObservedObject var library: Library
    let words: String, canUndo: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(words).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            if canUndo { Button("Undo") { library.undoRename() }.buttonStyle(SmallButton()).disabled(library.isRenaming) }
            Button("Close") { library.closeNotice() }.buttonStyle(SmallButton())
        }
        .focusable(false)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.raised)
    }
}

/// Lets its parts wrap like words.
struct Flow: Layout {
    var spacing = 6.0

    private func lines(_ width: Double, _ parts: Subviews) -> (places: [CGPoint], size: CGSize) {
        var places: [CGPoint] = [], x = 0.0, y = 0.0, height = 0.0, widest = 0.0
        for part in parts {
            let size = part.sizeThatFits(.init(width: width, height: nil))
            if x > 0, x + size.width > width { x = 0; y += height + spacing; height = 0 }
            places.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            height = max(height, size.height)
            widest = max(widest, x - spacing)
        }
        return (places, CGSize(width: widest, height: y + height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        lines(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (part, place) in zip(subviews, lines(bounds.width, subviews).places) {
            part.place(at: CGPoint(x: bounds.minX + place.x, y: bounds.minY + place.y), proposal: .init(width: bounds.width, height: nil))
        }
    }
}
