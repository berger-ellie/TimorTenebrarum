/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import SwiftUI

/// Looks with a name, for any photo. They are kept in a file, which is replaced as a
/// whole, so that it is never half written.
struct SavedLooks {
    struct Look: Codable, Equatable {
        /// What was changed, see Engine.copyLook().
        var text: String
        /// The names of the panels that it sets.
        var panels: [String]

        init(_ look: Library.CopiedLook) {
            text = look.text
            panels = Editor.Panel.allCases.filter { look.panels & $0.bit != 0 }.map(\.rawValue)
        }

        var bits: UInt32 { panels.compactMap(Editor.Panel.init).reduce(0) { $0 | $1.bit } }
    }

    private(set) var looks: [String: Look] = [:]
    var names: [String] { looks.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    private var file: URL?

    init() {}

    init(_ file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([String: Look].self, from: data) { looks = saved }
    }

    subscript(name: String) -> Look? { looks[name] }

    /// Returns whether it is on the disk; if not, nothing has changed.
    mutating func set(_ new: [String: Look]) -> Bool {
        guard let file, let data = try? JSONEncoder().encode(new), (try? data.write(to: file, options: .atomic)) != nil else { return false }
        looks = new
        return true
    }
}

/// The changes of this photo get a name.
struct SaveLook: View {
    @ObservedObject var library: Library
    @State private var name = ""
    @State private var problem: String?
    @FocusState private var isTyping: Bool

    var body: some View {
        if let look = library.newLook {
            let isKnown = library.savedLooks[Library.cleaned(name)] != nil
            VStack(alignment: .leading, spacing: 9) {
                if look.changed == 0 {
                    Text("\(look.name) has no changes to save.")
                    note("Change something in Adjust first.")
                } else {
                    Text("Save this look").font(.system(size: 14, weight: .semibold))
                    HStack(spacing: 6) {
                        Entry(words: "Name", text: $name, commit: save, cancel: { library.openLooks = nil }).focused($isTyping)
                        Button(isKnown ? "Replace" : "Save", action: save).buttonStyle(SmallButton()).disabled(Library.cleaned(name).isEmpty || look.panels == 0)
                    }
                    if let problem { Text(problem) } else if isKnown { note("There is a look with this name already.") }
                    PanelList(look: Binding { library.newLook ?? look } set: { library.newLook = $0 }).padding(.top, 4)
                }
            }
            .padding(16).frame(width: 300, alignment: .leading)
            .foregroundStyle(Color.primaryText).font(.system(size: 13))
            .onAppear { name = library.newLookName; isTyping = true }
        }
    }

    private func save() {
        guard !Library.cleaned(name).isEmpty, library.newLook?.panels != 0 else { return }
        problem = library.saveLook(name) ? nil : "The look could not be stored. Is the disk full?"
    }
}

/// All saved looks. It stays open, so that one can try one after the other.
struct SavedLookList: View {
    @ObservedObject var library: Library
    /// The one that gets another name.
    @State private var renaming: String?
    @State private var name = ""
    @State private var problem: String?
    @FocusState private var isTyping: Bool

    var body: some View {
        let names = library.savedLooks.names, count = library.counts.selected
        VStack(alignment: .leading, spacing: 10) {
            Text(count > 1 ? "Apply a look to \(count.formatted()) photos" : "Apply a look to this photo").font(.system(size: 14, weight: .semibold))
            if names.isEmpty { note("There are no saved looks yet. “Save look…” keeps the changes of a photo under a name, for any other photo.") }
            else {
                ScrollView {
                    VStack(spacing: 4) { ForEach(names, id: \.self) { row($0) } }
                }
                .frame(height: min(Double(names.count) * 50 - 4, 396))
            }
            if let problem { Text(problem) }
            if let gone = library.deletedLook {
                HStack {
                    Text("Deleted “\(gone.name)”.").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Undo") { library.bringLookBack() }.buttonStyle(SmallButton())
                }
            }
        }
        .focusable(false)
        .padding(16).frame(width: 340, alignment: .leading)
        .foregroundStyle(Color.primaryText).font(.system(size: 13))
    }

    @ViewBuilder private func row(_ look: String) -> some View {
        HStack(spacing: 6) {
            if renaming == look {
                Entry(words: "Name", text: $name, commit: rename, cancel: { renaming = nil; problem = nil }).focused($isTyping).onAppear { isTyping = true }
                Button("Rename", action: rename).buttonStyle(SmallButton()).disabled(Library.cleaned(name).isEmpty)
            } else {
                Button { library.applyLook(look) } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(look).lineLimit(1).truncationMode(.middle)
                            Text(library.savedLooks[look]?.panels.joined(separator: ", ") ?? "").font(.system(size: 11)).foregroundStyle(Color.secondaryText).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Text("Apply").foregroundStyle(Color.secondaryText)
                    }
                    .padding(.horizontal, 10).frame(height: 42)
                }
                .buttonStyle(RowButton()).help(library.savedLooks[look]?.panels.joined(separator: ", ") ?? "")
                Pick(title: "More", items: [
                    ("Rename…", { (renaming, name, problem) = (look, look, nil) }),
                    ("Replace with this photo’s look…", { library.startSavingLook(look) }),
                    ("Delete", { library.deleteLook(look) })])
                    .frame(width: 76)
            }
        }
        .frame(height: 46)
    }

    private func rename() {
        guard let old = renaming, !Library.cleaned(name).isEmpty else { return }
        problem = library.renameLook(old, name)
        if problem == nil { renaming = nil }
    }
}

/// A line in a list that does something.
private struct RowButton: ButtonStyle {
    @State private var isOver = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 5).fill(isOver && !configuration.isPressed ? Color.border : .raised))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: Look.color(0x4c4c4c))))
            .contentShape(Rectangle())
            .onHover { isOver = $0 }
    }
}
