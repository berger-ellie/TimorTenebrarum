/*
    Timor: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import SwiftUI

/// Four headings, of which one is open at a time; under them what is set, each
/// with its own way to take it back.
struct FilterBar: View {
    enum Heading: String, CaseIterable {
        case text = "Text", attribute = "Attribute", metadata = "Metadata", location = "Location"
    }

    @ObservedObject var library: Library
    @State private var field = Filter.Field.date
    @State private var place = Filter.Field.folder
    @State private var valuesHeight = 26.0
    @State private var name = ""
    @FocusState private var focus: Focus?
    private enum Focus { case text, name }

    private var filter: Filter { library.filter }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("Filter by").foregroundStyle(Color.secondaryText).padding(.trailing, 4)
                ForEach(Heading.allCases, id: \.self) { heading in
                    let set = count(heading), isOpen = library.openFilter == heading
                    Button(heading.rawValue + (set > 0 ? " (\(set))" : "")) { library.openFilter = isOpen ? nil : heading }
                        .buttonStyle(SmallButton(isOn: isOpen))
                        .accessibilityAddTraits(isOpen ? .isSelected : [])
                }
                Spacer()
                albums
            }
            .focusable(false)
            if library.isNaming { naming }
            switch library.openFilter {
            case nil: EmptyView()
            case .text: text
            case .attribute: attribute
            case .metadata: values(Filter.Field.metadata, $field)
            case .location: values(Filter.Field.location, $place)
            }
            let parts = filter.parts { library.words(for: Photo.Label(rawValue: $0) ?? .none) }
            if !parts.isEmpty {
                Flow {
                    ForEach(parts) { part in
                        Button { library.filter = part.without } label: {
                            HStack(spacing: 7) {
                                Text(part.words).lineLimit(1).truncationMode(.middle).frame(maxWidth: 320)
                                    .fixedSize(horizontal: true, vertical: false)
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.secondaryText)
                            }
                        }
                        .buttonStyle(SmallButton()).help("Remove this filter")
                        .accessibilityLabel("Remove the filter \(part.words)")
                    }
                    Button("Clear all") { library.filter = Filter() }.buttonStyle(.plain)
                        .foregroundStyle(Color.primaryText).underline().padding(.horizontal, 6).frame(height: 26)
                }
                .focusable(false)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.border).frame(height: 1) }
        .onChange(of: library.finding) { library.openFilter = .text; focus = .text }
    }

    private func count(_ heading: Heading) -> Int {
        func chosen(_ fields: [Filter.Field]) -> Int { fields.reduce(0) { $0 + (filter.values[$1]?.count ?? 0) } }
        return switch heading {
        case .text: filter.text.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : 1
        case .attribute: (filter.stars > 0 ? 1 : 0) + filter.labels.count + (filter.showsRejected ? 1 : 0)
            + (filter.edited == nil ? 0 : 1) + (filter.exported == nil ? 0 : 1)
        case .metadata: chosen(Filter.Field.metadata)
        case .location: chosen(Filter.Field.location)
        }
    }

    // MARK: the headings

    private var text: some View {
        HStack(spacing: 6) {
            Entry(words: "Search for…", text: $library.filter.text, width: 280) { library.takeKeys() }
                .focused($focus, equals: .text)
                .onAppear { focus = .text }
            Text("in").foregroundStyle(Color.secondaryText).padding(.horizontal, 4)
            ForEach(Filter.Place.allCases, id: \.self) { place in
                Button(place.rawValue) { library.filter.place = place }.buttonStyle(SmallButton(isOn: filter.place == place))
            }
        }
        .focusable(false)
    }

    private var attribute: some View {
        VStack(alignment: .leading, spacing: 7) {
            row("At least") {
                ForEach(1...5, id: \.self) { stars in
                    Button(stars == 1 ? "1 star" : "\(stars) stars") { library.filter.stars = filter.stars == stars ? 0 : stars }
                        .buttonStyle(SmallButton(isOn: filter.stars == stars))
                }
            }
            row("Color label") {
                ForEach([.red, .yellow, .green, .blue, .purple, .none] as [Photo.Label], id: \.self) { label in
                    let isOn = filter.labels.contains(label.rawValue)
                    Button {
                        if isOn { library.filter.labels.remove(label.rawValue) } else { library.filter.labels.insert(label.rawValue) }
                    } label: {
                        HStack(spacing: 6) {
                            if label == .none { Circle().strokeBorder(isOn ? Color.window : .secondaryText, lineWidth: 1.5).frame(width: 12, height: 12) }
                            else { Image(nsImage: label.picture) }
                            Text(library.name(of: label))
                        }
                    }
                        .buttonStyle(SmallButton(isOn: isOn)).help(library.words(for: label))
                }
            }
            row("State") {
                either("Edited", "Not edited", $library.filter.edited)
                either("Exported", "Not exported", $library.filter.exported)
                Button("Show rejected") { library.filter.showsRejected.toggle() }
                    .buttonStyle(SmallButton(isOn: filter.showsRejected)).padding(.leading, 10)
            }
        }
        .focusable(false)
    }

    private func row(_ name: String, @ViewBuilder _ buttons: () -> some View) -> some View {
        HStack(spacing: 6) {
            Text(name).foregroundStyle(Color.secondaryText).frame(width: 78, alignment: .leading)
            buttons()
        }
    }

    @ViewBuilder private func either(_ yes: String, _ no: String, _ value: Binding<Bool?>) -> some View {
        ForEach([true, false], id: \.self) { side in
            Button(side ? yes : no) { value.wrappedValue = value.wrappedValue == side ? nil : side }
                .buttonStyle(SmallButton(isOn: value.wrappedValue == side))
        }
    }

    /// The values that the photos have, with how many photos each would show.
    private func values(_ fields: [Filter.Field], _ open: Binding<Filter.Field>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                ForEach(fields, id: \.self) { item in
                    let isOpen = open.wrappedValue == item, set = filter.values[item]?.count ?? 0
                    Button { open.wrappedValue = item } label: {
                        Text(item.rawValue + (set > 0 ? " (\(set))" : ""))
                            .foregroundStyle(isOpen ? Color.primaryText : .secondaryText)
                            .fontWeight(isOpen ? .semibold : .regular)
                            .padding(.vertical, 4)
                            .overlay(alignment: .bottom) { if isOpen { Rectangle().fill(Color.accent).frame(height: 2) } }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOpen ? .isSelected : [])
                }
            }
            let choices = library.choices(open.wrappedValue)
            ScrollView {
                Flow {
                    ForEach(choices, id: \.value) { choice in
                        let isOn = filter.values[open.wrappedValue]?.contains(choice.value) ?? false
                        Button { library.filter.toggle(choice.value, open.wrappedValue) } label: {
                            HStack(spacing: 7) {
                                Text(open.wrappedValue.shown(choice.value))
                                Text(choice.count.formatted()).monospacedDigit().opacity(0.65)
                            }
                        }
                        .buttonStyle(SmallButton(isOn: isOn))
                        .help(open.wrappedValue == .folder ? choice.value : "")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: Double.self) { $0.size.height } action: { valuesHeight = $0 }
            }
            .frame(height: min(max(valuesHeight, 26), 122))
            .overlay(alignment: .leading) {
                if choices.isEmpty { Text("No photos are shown, so there is nothing to choose.").foregroundStyle(Color.secondaryText) }
            }
            if open.wrappedValue == .town, choices.map(\.value) == [Filter.unknown] {
                Text("None of these photos says where it was taken. Phones write that into a photo, and so do cameras with GPS or an app that tells them.")
                    .foregroundStyle(Color.secondaryText)
            }
        }
        .focusable(false)
    }

    // MARK: smart albums

    private var albums: some View {
        Menu(library.album.map { "Smart album: \($0)" } ?? "Smart albums") {
            ForEach(library.albums.names, id: \.self) { name in
                Button { library.openAlbum(name) } label: {
                    if library.album == name { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
            if !library.albums.names.isEmpty { Divider() }
            Button("Save these filters as a smart album…") { library.isNaming = true; name = library.album ?? ""; focus = .name }
                .disabled(filter.isEmpty)
            if !library.albums.names.isEmpty {
                Menu("Delete a smart album") {
                    ForEach(library.albums.names, id: \.self) { name in Button(name) { library.deleteAlbum(name) } }
                }
            }
        }
        .menuStyle(.button).buttonStyle(SmallButton()).fixedSize()
    }

    private var naming: some View {
        let isKnown = library.albums[name.trimmingCharacters(in: .whitespaces)] != nil
        return HStack(spacing: 6) {
            Text("Name of the smart album").foregroundStyle(Color.secondaryText).padding(.trailing, 4)
            Entry(words: "Name", text: $name, width: 240, commit: save, cancel: { library.isNaming = false; library.takeKeys() })
                .focused($focus, equals: .name)
                .onAppear { focus = .name }
            Button(isKnown ? "Replace" : "Save", action: save).buttonStyle(SmallButton())
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel") { library.isNaming = false; library.takeKeys() }.buttonStyle(SmallButton())
            if isKnown { Text("There is one with this name already.").foregroundStyle(Color.secondaryText) }
        }
        .focusable(false)
    }

    private func save() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        library.saveAlbum(name)
        library.isNaming = false
    }
}

/// A line to type into, in the app's colors.
struct Entry: View {
    let words: String
    @Binding var text: String
    var width: Double?
    var commit: () -> Void
    var cancel: (() -> Void)?

    init(words: String, text: Binding<String>, width: Double? = nil, commit: @escaping () -> Void, cancel: (() -> Void)? = nil) {
        self.words = words
        _text = text
        self.width = width
        self.commit = commit
        self.cancel = cancel
    }

    var body: some View {
        TextField(words, text: $text, prompt: Text(words).foregroundStyle(Color(nsColor: Look.color(0x8f8f8f))))
            .textFieldStyle(.plain)
            .onSubmit(commit)
            .onExitCommand { (cancel ?? commit)() }
            .padding(.horizontal, 8).frame(height: 26).frame(maxWidth: width ?? .infinity)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.window))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: Look.color(0x4c4c4c))))
    }
}
