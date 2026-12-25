/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import SwiftUI
import TimorBridge

/// What to do in the photo, while the mouse makes a mask.
struct ToolNotice: View {
    @ObservedObject var areas: Areas

    var body: some View {
        if let hint = areas.hint { Notice(text: hint.words, button: hint.button) { areas.hintButton() } }
    }
}

/// The Edit tab's panels: the areas, and what is adjusted in the chosen one.
struct EditSidebar: View {
    @ObservedObject var editor: Editor
    @ObservedObject var areas: Areas
    @ObservedObject var retouching: Retouching

    var body: some View {
        GeometryReader { space in
            VStack(spacing: 0) {
                ScopesView(scopes: editor.scopes, clipping: editor.clipping, height: min(max(space.size.height * 0.16, 80), 140))
                line
                ScrollView {
                    VStack(spacing: 0) {
                        // then the room is for the settings
                        AreaList(editor: editor, areas: areas, isShort: areas.selected != nil || retouching.isOpen)
                        line
                        if retouching.isOpen {
                            RetouchSettings(editor: editor, retouching: retouching)
                            line
                        } else if let area = areas.area {
                            AreaSettings(editor: editor, areas: areas, area: area).id(area.id)
                            line
                            ForEach(Editor.Panel.ofAreas, id: \.self) { panel in
                                PanelView(editor: editor, panel: panel)
                                line
                            }
                        }
                    }
                    .disabled(editor.isLocked).opacity(editor.isLocked ? 0.45 : 1)
                }
            }
        }
        .background(Color.sidebar)
    }

    private var line: some View { Rectangle().fill(Color.border).frame(height: 1) }
}

// MARK: the list

private struct AreaList: View {
    @ObservedObject var editor: Editor
    @ObservedObject var areas: Areas
    /// The ways to make an area are in a menu, and not all there to see.
    let isShort: Bool

    var body: some View {
        let list = areas.list, isReady = editor.opened != nil
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Areas").font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 0)
                if isShort {
                    Pick(title: "New area", items: areas.kinds.map { kind in (kind.name, { areas.make(kind) }) })
                        .frame(width: 106).disabled(!areas.hasRoom).help("Choose how to select it")
                }
            }
            .frame(height: 26)
            if list.isEmpty {
                note("An area is a part of the photo with adjustments of its own, like a sky or a face. Start with how to select it.")
            }
            VStack(spacing: 3) { // the last one works on what the others have made: like a stack
                ForEach(list.reversed()) { AreaRow(areas: areas, area: $0, isSelected: $0.id == areas.selected) }
                RetouchRow(editor: editor, retouching: editor.retouching) // it is done before all of them
            }
            if !isShort {
                Text("New area from").foregroundStyle(Color.secondaryText)
                Flow(spacing: 6) {
                    ForEach(areas.kinds, id: \.self) { kind in
                        Button(kind.name) { areas.make(kind) }.buttonStyle(SmallButton(isOn: areas.task == .make(kind, .add, nil)))
                            .help(kind.help)
                    }
                }
                .disabled(!areas.hasRoom)
            }
            if !areas.hasRoom { note("\(Area.most) areas are as many as a photo can have.") }
        }
        .disabled(!isReady).opacity(isReady ? 1 : 0.45)
        .focusable(false)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
    }
}

private struct AreaRow: View {
    @ObservedObject var areas: Areas
    let area: Area, isSelected: Bool

    var body: some View {
        let changes = areas.changes(of: area)
        HStack(spacing: 10) {
            Button { areas.select(isSelected ? nil : area.id) } label: {
                HStack(spacing: 10) {
                    Group {
                        if let picture = areas.previews[area.id] { // nothing next to a tall one, as black means not selected
                            Image(decorative: picture, scale: 1).resizable().aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 3))
                        } else {
                            RoundedRectangle(cornerRadius: 3).fill(Color(nsColor: Look.color(0x0c0c0c)))
                        }
                    }
                    .frame(width: 54, height: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(area.name).fontWeight(.semibold)
                        ViewThatFits(in: .horizontal) {
                            Text(changes.isEmpty ? "No changes yet" : changes.joined(separator: ", "))
                            Text(short(changes, 3))
                            Text(short(changes, 2))
                            Text(short(changes, 1))
                        }
                        .foregroundStyle(Color.secondaryText)
                    }
                    .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .opacity(area.isOn ? 1 : 0.5).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(area.name), \(changes.isEmpty ? "no changes yet" : changes.joined(separator: ", "))")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            Choice(values: [(true, "On"), (false, "Off")], selected: area.isOn, width: 34) { isOn in areas.change(area.id) { $0.isOn = isOn } }
                .help("Off shows the photo without this area’s changes. They are kept.")
        }
        .padding(.leading, 5).padding(.trailing, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(isSelected ? Color(nsColor: Look.color(0x444444)) : .clear))
    }

    /// "Exposure -1, 2 more"
    private func short(_ changes: [String], _ count: Int) -> String {
        let rest = changes.count - count
        return changes.prefix(count).joined(separator: ", ") + (rest > 0 ? ", \(rest) more" : "")
    }
}

// MARK: one area

private struct AreaSettings: View {
    @ObservedObject var editor: Editor
    @ObservedObject var areas: Areas
    let area: Area
    @State private var name = ""
    @FocusState private var isNaming: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("Name", text: $name).textFieldStyle(.plain).font(.system(size: 15, weight: .semibold))
                    .focused($isNaming)
                    .padding(.horizontal, 6).frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 5).fill(isNaming ? Color.window : .clear))
                    .padding(.leading, -6)
                    .onSubmit { editor.onTouched() }
                    .onExitCommand { name = area.name; editor.onTouched() }
                    .help("Click to give the area another name")
                Button("Show mask") { areas.toggleMask() }.buttonStyle(SmallButton(isOn: areas.showsMask))
                    .help("Red shows where the area is (M)")
            }
            if area.masks.count == 1, let mask = area.masks.first { MaskSettings(editor: editor, areas: areas, mask: mask) }
            // painted areas have the softness of the brush, and so the adjustments are in sight there
            let isPainted = area.masks.allSatisfy { $0.kind == .brush }
            if !isPainted, area.masks.contains(where: { $0.kind != .linear }) { feather }
            slider("Opacity", area.opacity, "How strong everything is that you adjust here.", standard: 100) { $0.opacity = $1 }
            Deeper(editor: editor, detail: .mask, title: "Combine, invert, duplicate") {
                if areas.task == .paint {
                    BrushSlider(editor: editor, areas: areas, title: "Strength", value: \.strength, standard: 100,
                                help: "Less than 100 selects only a part. Paint again for more.")
                }
                if isPainted { feather }
                if area.masks.count > 1 {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(area.masks.indices, id: \.self) { MaskRow(editor: editor, areas: areas, area: area, number: $0) }
                    }
                }
                combine
                HStack {
                    Text("Invert").help("Everything but this area")
                    Spacer()
                    Choice(values: [(true, "On"), (false, "Off")], selected: area.isInverted, width: 44) { isOn in areas.change(area.id) { $0.isInverted = isOn } }
                        .help("Selects everything outside of the area instead")
                }
                HStack(spacing: 6) {
                    Button("Duplicate") { areas.duplicate(area.id) }.buttonStyle(SmallButton()).disabled(!areas.hasRoom)
                        .help("A second area with the same mask and the same adjustments")
                    Button("Remove area") { areas.remove(area.id) }.buttonStyle(SmallButton()).help("Remove this area and what is adjusted in it (Delete)")
                }
            }
        }
        .focusable(false)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .onAppear { name = area.name }
        .onChange(of: area.name) { _, new in name = new }
        .onChange(of: isNaming) { _, isOn in
            guard !isOn else { return }
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { name = area.name } else if name != area.name { areas.rename(area.id, to: name) }
        }
    }

    private var feather: some View {
        slider("Feather", area.feather, "How soft the edge is.", standard: area.masks.first?.kind.feather ?? 0, shaping: true) { $0.feather = $1 }
    }

    /// More masks for the same area.
    private var combine: some View {
        let isFull = area.masks.count >= Area.mostMasks
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(Mask.Use.allCases, id: \.self) { use in
                    Pick(title: use.name, items: areas.kinds.map { kind in (kind.name, { areas.make(kind, use, in: area.id) }) })
                        .help(use.help)
                }
            }
            .disabled(isFull)
            if isFull { note("\(Area.mostMasks) masks are as many as an area can have.") }
        }
    }

    private func slider(_ title: String, _ value: Float, _ help: String, standard: Float, shaping: Bool = false,
                        _ put: @escaping (inout Area, Float) -> Void) -> some View {
        AreaSlider(editor: editor, areas: areas, title: title, value: value, range: 0...100, help: help, standard: standard) { new in
            areas.drag(shaping: shaping) { put(&$0, new) }
        }
    }
}

/// A slider for something of the chosen area that is not an adjustment.
private struct AreaSlider: View {
    @ObservedObject var editor: Editor
    let areas: Areas
    let title: String, value: Float, range: ClosedRange<Float>, help: String, standard: Float
    let drag: (Float) -> Void

    var body: some View {
        func change(_ new: Float) { drag(min(max(new, range.lowerBound), range.upperBound)) }
        func once(_ new: Float) { editor.end(); editor.begin(); change(new); editor.end() }
        return ValueSlider(editor: editor, name: title, value: value, range: range, format: .plain, help: help, spoken: "Area: \(title.lowercased())",
                           drag: change, type: once, reset: { once(standard) }, hover: { areas.focusMask() })
    }
}

/// One of several masks, and its settings if it is the chosen one.
private struct MaskRow: View {
    @ObservedObject var editor: Editor
    @ObservedObject var areas: Areas
    let area: Area, number: Int

    var body: some View {
        if area.masks.indices.contains(number) {
            let mask = area.masks[number], isSelected = number == areas.mask
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if number > 0 {
                        Pick(title: mask.use.name, items: Mask.Use.allCases.map { use in (use.name, { areas.change(area.id) { $0.masks[number].use = use } }) })
                            .frame(width: 96).help(mask.use.help)
                    }
                    Button { areas.select(mask: number) } label: {
                        Text(mask.kind.name).fontWeight(isSelected ? .semibold : .regular).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    Button("Invert") { areas.change(area.id) { $0.masks[number].isInverted.toggle() } }.buttonStyle(SmallButton(isOn: mask.isInverted))
                        .help("Only this part: everything outside of it instead")
                    Button("Remove") { areas.removeMask(number) }.buttonStyle(SmallButton())
                }
                if isSelected { MaskSettings(editor: editor, areas: areas, mask: mask) }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? Color(nsColor: Look.color(0x333333)) : .clear))
        }
    }
}

/// Of the brush. It changes nothing in the photo.
private struct BrushSlider: View {
    @ObservedObject var editor: Editor
    @ObservedObject var areas: Areas
    let title: String, value: WritableKeyPath<Areas.Brush, Float>, standard: Float, help: String

    var body: some View {
        func change(_ new: Float) { areas.brush[keyPath: value] = min(max(new, 0), 100) }
        return ValueSlider(editor: editor, name: title, value: areas.brush[keyPath: value], range: 0...100, format: .plain, help: help,
                           spoken: "Brush: \(title.lowercased())", drag: change, type: change, reset: { change(standard) }, hover: {})
    }
}

private struct MaskSettings: View {
    @ObservedObject var editor: Editor
    @ObservedObject var areas: Areas
    let mask: Mask

    var body: some View {
        switch mask.kind {
        case .brush:
            let isPainting = areas.task == .paint
            HStack(spacing: 6) {
                Button(isPainting ? "Stop painting" : "Paint") { areas.paint() }.buttonStyle(SmallButton(isOn: isPainting))
                Spacer(minLength: 0)
                Choice(values: [(false, "Add"), (true, "Erase")], selected: areas.brush.erases, width: 56) { areas.brush.erases = $0 }
                    .disabled(!isPainting).help("Hold Option while you paint for the other one")
            }
            if isPainting {
                BrushSlider(editor: editor, areas: areas, title: "Size", value: \.size, standard: 45, help: "Keys: [ and ]")
                BrushSlider(editor: editor, areas: areas, title: "Softness", value: \.softness, standard: 60, help: "How soft the brush’s edge is.")
            }
        case .linear: note("Drag the points on the photo. The space between the two lines is how softly it goes over.")
        case .radial: note("Drag the points on the photo. The open one turns it, and Shift keeps its proportions.")
        case .shape: note("Drag the corners on the photo, or the point in the middle to move all of it.")
        case .object:
            let isClicking = areas.task == .click
            Button(isClicking ? "Done" : "Add or take away parts") { areas.refine() }.buttonStyle(SmallButton(isOn: isClicking))
                .disabled(!areas.canFindObjects).help("Click on what else belongs to it, and with Option on what does not")
        case .color:
            HStack(spacing: 8) {
                let color = tt_point(state: 1, hue: mask.values[0], chroma: mask.values[1], lightness: mask.values[2], turn: 0, saturation: 0, light: 0, range: 50)
                RoundedRectangle(cornerRadius: 4).fill(Color(.sRGB, red: Double(color.rgb[0]), green: Double(color.rgb[1]), blue: Double(color.rgb[2])))
                    .frame(width: 40, height: 24).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.border))
                Text(color.name)
                Spacer(minLength: 0)
                Button("Pick another") { editor.pick(.areaColor) }.buttonStyle(SmallButton(isOn: editor.picking == .areaColor))
                    .help("Then click the color in the photo that the area should have")
            }
            range("Range", 3, 0...100, 1, 50, "How much a color may differ from the picked one and still belong to the area.")
        case .brightness:
            range("Darkest", 0, 0...100, 100, 0, "Everything darker than this is left out. 0 is black.")
            range("Brightest", 1, 0...100, 100, 100, "Everything brighter than this is left out. 100 is white, and everything that is brighter still.")
        }
    }

    /// One of the mask's numbers, which is shown this many times as large.
    private func range(_ title: String, _ k: Int, _ range: ClosedRange<Float>, _ scale: Float, _ standard: Float, _ help: String) -> some View {
        AreaSlider(editor: editor, areas: areas, title: title, value: mask.values[k] * scale, range: range, help: help, standard: standard) { new in
            areas.dragMask { mask in
                mask.values[k] = new / scale
                // the two ends of the brightness range can't change places
                if mask.kind == .brightness, mask.values[0] > mask.values[1] { mask.values[1 - k] = mask.values[k] }
            }
        }
    }
}

extension Mask.Kind {
    var help: String {
        switch self {
        case .object: "Click something in the photo to select it"
        case .brush: "Paint over it"
        case .linear: "Goes over evenly from one side to the other, as for a sky"
        case .radial: "A soft circle or oval, as for a face"
        case .shape: "Draw around it, or click its corners"
        case .color: "Everything with a color that you click"
        case .brightness: "Everything that is as bright or as dark as you say"
        }
    }
}

extension Mask.Use {
    var help: String {
        switch self {
        case .add: "Selects this, too"
        case .subtract: "Takes this away from what is selected"
        case .intersect: "Keeps only what is also in this"
        }
    }
}
