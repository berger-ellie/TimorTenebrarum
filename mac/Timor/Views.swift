/*
    Timor: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import SwiftUI

struct AppView: View {
    enum Tab: String, CaseIterable {
        case culling = "Culling", adjust = "Adjust", edit = "Edit", export = "Export"
    }

    @ObservedObject var library: Library
    let grid: GridView
    private var tab: Tab { library.tab }

    var body: some View {
        VStack(spacing: 0) {
            ZStack { // the grid stays where it was while another tab is open
                CullingView(library: library, grid: grid).opacity(tab == .culling ? 1 : 0)
                    .allowsHitTesting(tab == .culling).accessibilityHidden(tab != .culling)
                if tab != .culling { Later(tab: tab) }
            }
            Rectangle().fill(Color.border).frame(height: 1)
            tabs
        }
        .background(Color.window)
        .foregroundStyle(Color.primaryText)
        .font(.system(size: 13))
        .frame(minWidth: 900, minHeight: 560)
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(Tab.allCases, id: \.self) { item in
                Button { library.tab = item } label: {
                    Text(item.rawValue)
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

private struct Later: View {
    let tab: AppView.Tab

    var body: some View {
        VStack(spacing: 8) {
            Text("\(tab.rawValue) comes later").font(.system(size: 20, weight: .semibold))
            Text("For now, Culling is the part you can use.").foregroundStyle(Color.secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct CullingView: View {
    @ObservedObject var library: Library
    let grid: GridView

    var body: some View {
        VStack(spacing: 0) {
            TopBar(library: library)
            Rectangle().fill(Color.border).frame(height: 1)
            if let problem = library.problem {
                Text(problem).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 8).background(Color.raised)
            }
            if let news = library.importing { ImportStrip(library: library, news: news) }
            HStack(spacing: 0) {
                GridHolder(grid: grid).overlay { empty }
                Rectangle().fill(Color.border).frame(width: 1)
                Sidebar(library: library).frame(width: 330)
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if library.counts.shown == 0, library.importing?.finished ?? true, library.problem == nil {
            VStack(spacing: 8) {
                if !library.isReady {
                    Text("Opening your photos…").foregroundStyle(Color.secondaryText)
                } else if library.counts.all == 0 {
                    Text("No photos yet").font(.system(size: 20, weight: .semibold))
                    Text("Import a folder to begin. The photos stay where they are.").foregroundStyle(Color.secondaryText)
                } else {
                    Text("All photos are rejected").font(.system(size: 20, weight: .semibold))
                    Text("Turn on Show rejected to see them.").foregroundStyle(Color.secondaryText)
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
            Button("Import folder…") { library.chooseFolder() }
                .buttonStyle(MainButton()).disabled(!library.isReady)
            Text(summary).foregroundStyle(Color.secondaryText).monospacedDigit()
            Spacer()
            Toggle("Move on after marking", isOn: $library.movesOn)
            Toggle("Show rejected", isOn: $library.showsRejected)
        }
        .toggleStyle(.checkbox).tint(.accent).focusable(false)
        .padding(.horizontal, 14).frame(height: 50)
    }

    private var summary: String {
        let c = library.counts, hidden = c.all - c.shown
        guard c.all > 0 else { return "" }
        return [c.all == 1 ? "1 photo" : "\(c.all.formatted()) photos",
                hidden > 0 ? "\(hidden.formatted()) rejected and hidden" : nil,
                c.selected > 1 ? "\(c.selected.formatted()) selected" : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

private struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.fontWeight(.semibold).foregroundStyle(Color.window)
            .padding(.horizontal, 14).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.accent))
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.8 : 1)
    }
}

private struct SmallButton: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(isOn ? Color.window : .primaryText)
            .padding(.horizontal, 10).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 5).fill(isOn ? Color.secondaryText : .raised))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: Look.color(0x4c4c4c))))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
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
                         : "Importing “\(folder)”: \(news.done.formatted()) of \(news.total.formatted())").monospacedDigit()
                    ProgressView(value: Double(news.done), total: Double(max(news.total, 1)))
                        .progressViewStyle(.linear).tint(.accent)
                    Button("Stop") { library.stopImport() }.buttonStyle(SmallButton())
                }
            }
            if !library.unreadable.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(library.unreadable.indices, id: \.self) { k in
                            let file = library.unreadable[k]
                            Text("\((file.path as NSString).lastPathComponent): \(file.reason)")
                                .foregroundStyle(Color.secondaryText).help(file.path)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(100, Double(library.unreadable.count) * 19))
            }
        }
        .focusable(false)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.raised)
    }

    private var folder: String { (news.folder as NSString).lastPathComponent }

    private var result: String {
        func photos(_ n: Int) -> String { n == 1 ? "1 photo" : "\(n.formatted()) photos" }
        let failed = library.unreadable.count
        var parts = [news.done < news.total ? "Stopped after adding \(photos(news.added))."
                     : news.total == 0 ? "No photos found in “\(folder)”." : news.added == 0 ? "No new photos in “\(folder)”." : "Added \(photos(news.added))."]
        if news.skipped > 0 { parts.append("\(news.skipped.formatted()) \(news.skipped == 1 ? "was" : "were") in the library already.") }
        if failed > 0 { parts.append("\(failed == 1 ? "1 file" : "\(failed.formatted()) files") can’t be read:") }
        return parts.joined(separator: " ")
    }
}

// MARK: the sidebar

private struct Sidebar: View {
    @ObservedObject var library: Library

    var body: some View {
        ScrollView {
            if let photo = library.current {
                VStack(alignment: .leading, spacing: 16) {
                    ZStack {
                        Color.window
                        if let large = library.large {
                            Image(decorative: large, scale: 2).resizable().aspectRatio(contentMode: .fit)
                                .opacity(photo.marks.rejected ? 0.35 : 1)
                        }
                    }
                    .frame(height: 240).clipShape(RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(photo.name).font(.system(size: 14, weight: .semibold))
                        if library.counts.selected > 1 {
                            Text("Marks go to all \(library.counts.selected.formatted()) selected photos.")
                                .foregroundStyle(Color.secondaryText)
                        }
                    }
                    marks(photo)
                    Rectangle().fill(Color.border).frame(height: 1)
                    details(photo)
                }
                .padding(14)
            }
        }
        .frame(maxHeight: .infinity)
        .background(Color.sidebar)
    }

    @ViewBuilder private func marks(_ photo: Photo) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            title("Rating", photo.marks.stars == 0 ? "No stars" : photo.marks.stars == 1 ? "1 star" : "\(photo.marks.stars) stars")
            HStack(spacing: 4) {
                ForEach(1...5, id: \.self) { stars in
                    Button { library.mark(.stars(photo.marks.stars == stars ? 0 : stars), clicked: photo.id) } label: {
                        StarShape().fill(stars <= photo.marks.stars ? Color(nsColor: Look.star) : .clear)
                            .overlay(StarShape().stroke(Color(nsColor: stars <= photo.marks.stars ? Look.star : Look.color(0x7a7a7a))))
                            .frame(width: 20, height: 20).padding(2).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).focusable(false)
                    .help(stars == 1 ? "1 star" : "\(stars) stars")
                    .accessibilityLabel(stars == 1 ? "1 star" : "\(stars) stars")
                }
                Spacer()
                Button(photo.marks.rejected ? "Rejected" : "Reject") { library.mark(.reject, clicked: photo.id) }
                    .buttonStyle(SmallButton(isOn: photo.marks.rejected)).focusable(false)
            }
        }
        VStack(alignment: .leading, spacing: 7) {
            title("Color label", photo.marks.label.name)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach([.red, .yellow, .green, .blue, .purple, .none] as [Photo.Label], id: \.self) { label in
                    Button { library.mark(.label(label), clicked: photo.id) } label: {
                        HStack(spacing: 6) {
                            Image(nsImage: label.picture)
                            Text(label.name)
                            Spacer(minLength: 0)
                        }
                    }
                    .buttonStyle(SmallButton()).focusable(false)
                    .overlay {
                        if photo.marks.label == label { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primaryText, lineWidth: 1.5) }
                    }
                    .accessibilityAddTraits(photo.marks.label == label ? .isSelected : [])
                }
            }
        }
    }

    private func title(_ name: String, _ value: String) -> some View {
        HStack { Text(name); Spacer(); Text(value).foregroundStyle(Color.secondaryText) }
    }

    /// What the camera wrote; what it did not write is left out.
    private func details(_ photo: Photo) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(facts(photo), id: \.0) { name, value in
                GridRow {
                    Text(name).foregroundStyle(Color.secondaryText)
                    Text(value).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private static let date: DateFormatter = {
        let format = DateFormatter()
        format.dateStyle = .medium
        format.timeStyle = .medium
        format.timeZone = TimeZone(identifier: "UTC") // the camera's own clock, as it was
        return format
    }()

    private func facts(_ p: Photo) -> [(String, String)] {
        func number(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...1))) }
        let turned = p.orientation >= 5
        return [("Taken", p.taken.map(Self.date.string) ?? ""),
                ("Camera", p.camera),
                ("Lens", p.lens),
                ("Shutter", p.exposure <= 0 ? "" : p.exposure < 0.3 ? "1/\(Int((1 / p.exposure).rounded())) s" : "\(number(p.exposure)) s"),
                ("Aperture", p.aperture > 0 ? "f/\(number(p.aperture))" : ""),
                ("ISO", p.iso > 0 ? "\(Int(p.iso))" : ""),
                ("Focal length", p.focalLength > 0 ? "\(number(p.focalLength)) mm" : ""),
                ("Size", p.width > 0 ? "\(turned ? p.height : p.width) × \(turned ? p.width : p.height) pixels" : ""),
                ("Folder", p.folder)].filter { !$0.1.isEmpty }
    }
}

private struct StarShape: Shape {
    func path(in rect: CGRect) -> Path { Path(Star.path(in: rect).cgPath) }
}
