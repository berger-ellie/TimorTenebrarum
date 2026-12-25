/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import SwiftUI
import TimorBridge
import UniformTypeIdentifiers

/// What the parts of a recipe's settings are made of.
protocol EditorRows: View {
    var library: Library { get }
}

extension EditorRows {
    func row(_ name: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(name).foregroundStyle(Color.secondaryText).frame(width: 76, alignment: .leading)
            VStack(alignment: .leading, spacing: 7) { content() }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func note(_ text: String) -> some View {
        Text(text).foregroundStyle(Color.secondaryText).fixedSize(horizontal: false, vertical: true)
    }

    func choices<T: Hashable>(_ all: [T], _ value: T, _ title: @escaping (T) -> String, isOff: @escaping (T) -> Bool = { _ in false },
                              choose: @escaping (T) -> Void) -> some View {
        Flow {
            ForEach(all, id: \.self) { one in
                Button(title(one)) { choose(one) }.buttonStyle(SmallButton(isOn: one == value)).disabled(isOff(one))
                    .accessibilityAddTraits(one == value ? .isSelected : [])
            }
        }
        .focusable(false)
    }

    @MainActor func slider(_ name: String, _ value: Binding<Int>, _ range: ClosedRange<Int>, unit: String = "") -> some View {
        HStack(spacing: 10) {
            TrackHolder(value: Float(value.wrappedValue), range: Float(range.lowerBound)...Float(range.upperBound), look: .plain, name: name,
                        words: "\(value.wrappedValue)\(unit)", begin: {}, change: { value.wrappedValue = Int($0.rounded()) }, end: {}, hover: {}).frame(height: 18)
            NumberEntry(value: value, range: range, name: name, width: 48, end: library.takeKeys)
            if !unit.isEmpty { Text(unit).foregroundStyle(Color.secondaryText) }
        }
    }

    /// The usual ones, and any other.
    func colors(_ value: Binding<Int>, _ usual: [(name: String, color: Int)]) -> some View {
        Flow {
            ForEach(usual, id: \.color) { one in
                Button { value.wrappedValue = one.color } label: {
                    HStack(spacing: 6) {
                        Circle().fill(Color(cgColor: Watermark.color(one.color))).overlay(Circle().strokeBorder(Color.secondaryText.opacity(0.6))).frame(width: 12, height: 12)
                        Text(one.name)
                    }
                }
                .buttonStyle(SmallButton(isOn: value.wrappedValue == one.color))
                .accessibilityAddTraits(value.wrappedValue == one.color ? .isSelected : [])
            }
            ColorPicker("Other", selection: Binding { Watermark.color(value.wrappedValue) } set: { if let new = Watermark.number($0) { value.wrappedValue = new } },
                        supportsOpacity: false)
        }
        .focusable(false)
    }
}

/// The photo as a recipe delivers it, small.
struct RecipePreview: View {
    let recipe: Recipe, picture: CGImage?, side: Double, folder: String

    var body: some View {
        // as large as a real photo, or the border would have only a few whole pixels to choose from
        let shape = (w: picture?.width ?? 3, h: picture?.height ?? 2), long = max(shape.w, shape.h, 1)
        let width = shape.w * 6000 / long, height = shape.h * 6000 / long
        let layout = measure(width, height), scale = side / Double(max(layout.width, layout.height, 1))
        let photo = CGSize(width: Double(width) * scale, height: Double(height) * scale)
        ZStack {
            if recipe.border != .none { Color(cgColor: Watermark.color(recipe.borderColor)) }
            ZStack(alignment: .topLeading) {
                if let picture { Image(decorative: picture, scale: 2).resizable().interpolation(.high) } else { Color(nsColor: Look.color(0x6a6a6a)) }
                if side > 100, let mark = recipe.watermark?.stamp(width: Int(photo.width * 2), height: Int(photo.height * 2), folder: folder) {
                    let (x, y, w, h) = (Double(mark.x) / 2, Double(mark.y) / 2, Double(mark.width) / 2, Double(mark.height) / 2)
                    if let image = mark.image() { Image(decorative: image, scale: 2).resizable().frame(width: w, height: h).offset(x: x, y: y) }
                }
            }
            .frame(width: photo.width, height: photo.height).clipped()
        }
        .frame(width: Double(layout.width) * scale, height: Double(layout.height) * scale)
        .overlay(Rectangle().strokeBorder(Color.border, lineWidth: 1))
        .frame(width: side, height: side > 100 ? nil : side)
        .accessibilityHidden(true)
    }

    private func measure(_ width: Int, _ height: Int) -> tt_layout {
        var recipe = tt_recipe(recipe)
        recipe.size = TT_FULL_SIZE
        return tt_lay_out(&recipe, Int32(width), Int32(height))
    }
}

struct BorderRows: EditorRows {
    let library: Library
    @Binding var recipe: Recipe

    var body: some View {
        row("Border") {
            choices(Recipe.Border.allCases, recipe.border, \.title) {
                recipe.border = $0
                if $0 == .even, recipe.borderWidth == 0 { recipe.borderWidth = 3 }
            }
            if recipe.border == .shape {
                Flow {
                    ForEach(Recipe.shapes, id: \.0) { shape in
                        let (w, h) = shape
                        let isOn = recipe.shapeWidth == w && recipe.shapeHeight == h
                        Button("\(w):\(h)") { (recipe.shapeWidth, recipe.shapeHeight) = (w, h) }.buttonStyle(SmallButton(isOn: isOn))
                            .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
                .focusable(false)
                HStack(spacing: 7) {
                    Text("Other").foregroundStyle(Color.secondaryText)
                    NumberEntry(value: $recipe.shapeWidth, range: 1...999, name: "Shape, width", width: 48, end: library.takeKeys)
                    Text(":")
                    NumberEntry(value: $recipe.shapeHeight, range: 1...999, name: "Shape, height", width: 48, end: library.takeKeys)
                }
                Toggle("Turn the shape for photos that lie the other way", isOn: $recipe.turnsShape)
            }
            if recipe.border != .none {
                slider("Border width", $recipe.borderWidth, 0...30, unit: "%")
                note(recipe.border == .even ? "Of the photo’s short edge, the same on all sides." : "Of the photo’s short edge, at least this much on all sides.")
                colors($recipe.borderColor, Recipe.borderColors)
                if recipe.size != .full, recipe.size != .percent { note("The size above is that of the whole picture, with its border.") }
            }
        }
    }
}

struct WatermarkRows: EditorRows {
    let library: Library
    @ObservedObject var queue: ExportQueue
    @Binding var recipe: Recipe
    @State private var isDeleting = false
    @State private var problem: String?

    var body: some View {
        row("Watermark") {
            Flow {
                Button("None") { recipe.watermark = nil; queue.edited.isMark = false }.buttonStyle(SmallButton(isOn: recipe.watermark == nil))
                ForEach(queue.recipes.watermarks) { mark in
                    Button(mark.name.isEmpty ? "Without a name" : mark.name) { recipe.watermark = mark }.buttonStyle(SmallButton(isOn: recipe.watermark?.id == mark.id))
                        .accessibilityAddTraits(recipe.watermark?.id == mark.id ? .isSelected : [])
                }
                Button("New…") {
                    let new = Watermark(name: queue.recipes.watermarks.isEmpty ? "My watermark" : "Watermark \(queue.recipes.watermarks.count + 1)", text: "© \(NSFullUserName())")
                    queue.set(new)
                    recipe.watermark = new
                    queue.edited.isMark = true
                }
                .buttonStyle(SmallButton())
            }
            .focusable(false)
            if let mark = recipe.watermark {
                let isEditing = queue.edited.isMark
                HStack(spacing: 8) {
                    Button(isEditing ? "Done with the watermark" : "Change the watermark") { queue.edited.isMark.toggle(); isDeleting = false; library.takeKeys() }.buttonStyle(SmallButton())
                    if isEditing, !isDeleting { Button("Delete watermark…") { isDeleting = true }.buttonStyle(SmallButton()) }
                    if isDeleting {
                        Button("Delete “\(mark.name)”") { queue.remove(mark); (queue.edited.isMark, isDeleting) = (false, false); library.takeKeys() }.buttonStyle(SmallButton())
                        Button("Keep") { isDeleting = false }.buttonStyle(SmallButton())
                    }
                }
                .focusable(false)
                if isEditing { editor(mark) }
            }
        }
    }

    /// Changes go to all recipes with this watermark.
    private func part<T>(_ mark: Watermark, _ path: WritableKeyPath<Watermark, T>) -> Binding<T> {
        Binding { (recipe.watermark ?? mark)[keyPath: path] } set: { var new = recipe.watermark ?? mark; new[keyPath: path] = $0; queue.set(new) }
    }

    @ViewBuilder private func editor(_ mark: Watermark) -> some View {
        Text("Its name").foregroundStyle(Color.secondaryText)
        Entry(words: "Name of the watermark", text: part(mark, \.name)) { library.takeKeys() }
        choices(Watermark.Kind.allCases, mark.kind, { $0 == .text ? "Text" : "Picture" }) { part(mark, \.kind).wrappedValue = $0 }
        if mark.kind == .text {
            Text("Text on the photos").foregroundStyle(Color.secondaryText)
            Entry(words: "What it says", text: part(mark, \.text)) { library.takeKeys() }
            HStack(spacing: 8) {
                Menu(mark.font.isEmpty ? "System font" : mark.font) {
                    Button("System font") { part(mark, \.font).wrappedValue = "" }
                    Divider()
                    ForEach(NSFontManager.shared.availableFontFamilies, id: \.self) { name in Button(name) { part(mark, \.font).wrappedValue = name } }
                }
                .menuStyle(.button).buttonStyle(SmallButton()).fixedSize().focusable(false)
                Toggle("Bold", isOn: part(mark, \.isBold))
            }
            colors(part(mark, \.color), Recipe.borderColors)
        } else {
            HStack(spacing: 8) {
                Button(mark.file == nil ? "Choose a picture…" : "Choose another picture…") { choosePicture(mark) }.buttonStyle(SmallButton()).focusable(false)
                if let problem { note(problem) }
            }
            note("Best is a logo without a background, as PNG, SVG or PDF.")
        }
        Text("Place").foregroundStyle(Color.secondaryText)
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { column in
                        let place = 3 * row + column
                        Button { part(mark, \.place).wrappedValue = place } label: {
                            // darker than the editor, with an edge, so that the eight free places are seen
                            RoundedRectangle(cornerRadius: 2).fill(mark.place == place ? Color.accent : Color.window)
                                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color(nsColor: Look.color(0x5c5c5c))))
                                .frame(width: 30, height: 20)
                        }
                        .buttonStyle(.plain).help(Watermark.places[place]).accessibilityLabel(Watermark.places[place])
                        .accessibilityAddTraits(mark.place == place ? .isSelected : [])
                    }
                }
            }
        }
        .focusable(false)
        Text("Height, as part of the photo’s short edge").foregroundStyle(Color.secondaryText)
        slider("Height", part(mark, \.size), 1...100, unit: "%")
        Text("Distance from the photo’s edges").foregroundStyle(Color.secondaryText)
        slider("Distance", part(mark, \.margin), 0...30, unit: "%")
        Text("Strength").foregroundStyle(Color.secondaryText)
        slider("Strength", part(mark, \.opacity), 1...100, unit: "%")
    }

    private func choosePicture(_ mark: Watermark) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .svg, .pdf, .tiff, .jpeg]
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let name = queue.keep(url) {
            problem = nil
            part(mark, \.file).wrappedValue = name
        } else { problem = "This picture can’t be read." }
    }
}
