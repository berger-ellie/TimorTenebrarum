/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import SwiftUI

/// Which version of the photo one sees, and what to do with versions.
struct VersionPick: View {
    @ObservedObject var library: Library
    let photo: Photo
    /// The culling view is still there behind the other tabs.
    let isActive: Bool

    var body: some View {
        Pick(title: photo.versionWords ?? "Versions", items: items)
            .help("One photo can have several versions, each with its own adjustments, areas and marks. The file is there only once.")
            .popover(isPresented: Binding { isActive && library.isNamingVersion } set: { if !$0 { library.isNamingVersion = false } }, arrowEdge: .bottom) {
                VersionName(library: library, photo: photo)
            }
    }

    private var items: [(name: String, action: () -> Void)?] {
        let versions = library.versions(of: photo), selected = library.counts.selected
        var items: [(name: String, action: () -> Void)?] = []
        if versions.count > 1 {
            for version in versions { items.append((version.versionWords ?? version.name, { library.showVersion(version.id) })) }
            items.append(nil)
        }
        items.append((selected > 1 ? "New version of all \(selected.formatted()) selected photos" : "New version", { library.newVersion() }))
        items.append(("Name this version…", { library.isNamingVersion = true }))
        if versions.count > 1 { items.append(("Remove this version", { library.remove([photo.id]) })) }
        return items
    }
}

private struct VersionName: View {
    @ObservedObject var library: Library
    let photo: Photo
    @State private var name = ""
    @State private var problem: String?
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Name of this version").font(.system(size: 14, weight: .semibold))
            HStack(spacing: 6) {
                Entry(words: "Such as Black and white", text: $name, commit: save, cancel: close).focused($isTyping)
                Button("Save", action: save).buttonStyle(SmallButton())
            }
            if let problem { Text(problem) }
            note("Exported files have it in their names too. Leave it empty for no name.")
        }
        .padding(16).frame(width: 320)
        .foregroundStyle(Color.primaryText).font(.system(size: 13))
        .onAppear { name = photo.marks.version; isTyping = true }
    }

    private func save() {
        problem = library.nameVersion(name, of: photo.id)
        if problem == nil { close() }
    }

    private func close() {
        library.isNamingVersion = false
        library.takeKeys()
    }
}
