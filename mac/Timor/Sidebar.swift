/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import SwiftUI

struct Sidebar: View {
    @ObservedObject var library: Library

    var body: some View {
        ScrollView {
            if let photo = library.current {
                VStack(alignment: .leading, spacing: 16) {
                    if library.mode == .grid { // the other views show it large
                        ZStack {
                            Color.window
                            if let large = library.large {
                                Image(decorative: large, scale: 2).resizable().aspectRatio(contentMode: .fit)
                                    .opacity(photo.marks.rejected ? 0.35 : 1)
                            }
                        }
                        .frame(height: 240).clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(photo.pairedWith.isEmpty ? photo.name : "\(photo.name) + \(photo.pairedWith)").font(.system(size: 14, weight: .semibold))
                            .help(photo.pairedWith.isEmpty ? "" : "The camera has written more than one file of this photo. Metus Obscura shows and edits the \(RenameSource.ending(photo.name)), and \(photo.pairedWith) goes along when you rename or remove it.")
                        VersionPick(library: library, photo: photo, isActive: library.tab == .culling).frame(width: photo.versionWords == nil ? 100 : 200).padding(.vertical, 4)
                        if library.counts.selected > 1 {
                            Text("Marks and tags go to all \(library.counts.selected.formatted()) selected photos.")
                                .foregroundStyle(Color.secondaryText)
                        }
                        if library.isCutOff {
                            Text("This file is cut off: its end is missing, so a part of the photo may be too. Copy it from the card again if you can.")
                                .fixedSize(horizontal: false, vertical: true).padding(8)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color.raised)).padding(.top, 5)
                        }
                    }
                    marks(photo)
                    Rectangle().fill(Color.border).frame(height: 1)
                    StackButtons(library: library)
                    Tags(library: library)
                    Rectangle().fill(Color.border).frame(height: 1)
                    LookButtons(library: library, isActive: library.tab == .culling)
                    Rectangle().fill(Color.border).frame(height: 1)
                    details(photo)
                    Rectangle().fill(Color.border).frame(height: 1)
                    VStack(alignment: .leading, spacing: 7) {
                        let isOne = library.counts.selected < 2
                        HStack(spacing: 8) {
                            Button(isOne && photo.hasVersions ? "Remove this version" : "Remove from library") { library.removeSelected() }
                            if library.leavesVersions {
                                let count = library.versions(of: photo).count
                                Button(!isOne ? "With all versions" : count == 2 ? "Remove both versions" : "Remove all \(count) versions") { library.removeSelected(allVersions: true) }
                                    .help("Also the versions that are not selected")
                            }
                        }
                        .buttonStyle(SmallButton()).focusable(false)
                        Text(library.counts.selected > 1 ? "The files of all \(library.counts.selected.formatted()) photos stay in their folders."
                             : "The file stays in its folder.").foregroundStyle(Color.secondaryText)
                    }
                }
                .padding(14)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            title("Color label", library.name(of: photo.marks.label))
            if library.isNamingLabels {
                LabelNames(library: library)
            } else {
                // words of one's own need more room than "Yellow"
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: library.labelNames.isEmpty ? 3 : 2), spacing: 6) {
                    ForEach([.red, .yellow, .green, .blue, .purple, .none] as [Photo.Label], id: \.self) { label in
                        Button { library.mark(.label(label), clicked: photo.id) } label: {
                            HStack(spacing: 6) {
                                Image(nsImage: label.picture)
                                Text(library.name(of: label))
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(SmallButton()).focusable(false)
                        .overlay {
                            if photo.marks.label == label { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primaryText, lineWidth: 1.5) }
                        }
                        .help(library.words(for: label)).accessibilityLabel(library.words(for: label))
                        .accessibilityAddTraits(photo.marks.label == label ? .isSelected : [])
                    }
                }
                Button("Name the colors…") { library.isNamingLabels = true }.buttonStyle(.plain).focusable(false)
                    .foregroundStyle(Color.secondaryText).underline()
                    .help("Say what each color means to you, such as To the client")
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
        let turned = p.orientation >= 5
        return [("Title", p.title), ("Description", p.text),
                ("Taken", p.taken.map(Self.date.string) ?? ""),
                ("Place", p.place.isEmpty ? "" : Filter.Field.town.shown(p.place)),
                ("Camera", p.camera),
                ("Lens", p.lens),
                ("Shutter", p.exposure > 0 ? Filter.Field.time(p.exposure) : ""),
                ("Aperture", p.aperture > 0 ? "f/\(Filter.Field.short(p.aperture))" : ""),
                ("ISO", p.iso > 0 ? "\(Int(p.iso))" : ""),
                ("Focal length", p.focalLength > 0 ? "\(Filter.Field.short(p.focalLength)) mm" : ""),
                ("Size", p.width > 0 ? "\(turned ? p.height : p.width) × \(turned ? p.width : p.height) pixels" : ""),
                ("Original name", p.original == p.name ? "" : p.original),
                ("Folder", p.folder),
                ("Edited", p.edited ? "Yes" : ""), ("Exported", p.exported ? "Yes" : "")].filter { !$0.1.isEmpty }
    }
}

struct StarShape: Shape {
    func path(in rect: CGRect) -> Path { Path(Star.path(in: rect).cgPath) }
}

/// The tags of the selected photos, a line to add more, and the last ones used.
private struct Tags: View {
    @ObservedObject var library: Library
    @State private var typed = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        let selected = library.selectedTags, all = library.selection.count
        VStack(alignment: .leading, spacing: 8) {
            Text("Tags")
            if !selected.isEmpty {
                Flow {
                    ForEach(selected, id: \.name) { tag in
                        Button { library.tag(tag.name, false) } label: {
                            HStack(spacing: 7) {
                                Text(tag.name).lineLimit(1).truncationMode(.middle)
                                if tag.count < all { Text("\(tag.count) of \(all)").monospacedDigit().foregroundStyle(Color.secondaryText) }
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.secondaryText)
                            }
                        }
                        .buttonStyle(SmallButton())
                        .help(all > 1 ? "Take this tag from the selected photos" : "Take this tag from the photo")
                        .accessibilityLabel("Remove the tag \(tag.name)")
                    }
                }
            }
            HStack(spacing: 6) {
                Entry(words: "Add a tag", text: $typed, commit: add, cancel: { typed = ""; library.takeKeys() }).focused($isTyping)
                Button("Add", action: add).buttonStyle(SmallButton()).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            let suggestions = suggestions
            if !suggestions.isEmpty {
                offer("Tags you have already", suggestions) { typed = "" }
            } else if typed.isEmpty {
                let recent = library.recentTags.filter { name in !selected.contains { $0.name == name && $0.count == all } }
                if !recent.isEmpty { offer("Used last", recent) {} }
            }
        }
        .focusable(false)
        .onChange(of: library.tagging) { isTyping = true }
    }

    private func offer(_ title: String, _ names: [String], then: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).foregroundStyle(Color.secondaryText)
            Flow {
                ForEach(names, id: \.self) { name in
                    Button { library.tag(name, true); then() } label: { Text(name).truncationMode(.middle) }.buttonStyle(SmallButton())
                        .accessibilityLabel("Add the tag \(name)")
                }
            }
        }
    }

    /// Existing tags with these letters: first those that begin with them.
    private var suggestions: [String] {
        let part = Filter.folded(typed.split(separator: ",").last.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)
        guard !part.isEmpty else { return [] }
        let found = library.tags.compactMap { name, count -> (name: String, begins: Bool, count: Int)? in
            let folded = Filter.folded(name)
            return folded.contains(part) ? (name, folded.hasPrefix(part), count) : nil
        }
        return found.sorted { $0.begins != $1.begins ? $0.begins : $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
            .prefix(8).map(\.name)
    }

    /// Several can be typed at once, with commas between them.
    private func add() {
        for name in typed.split(separator: ",") { library.tag(String(name), true) }
        typed = ""
        library.takeKeys()
    }
}
