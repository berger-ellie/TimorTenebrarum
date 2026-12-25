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

/// The Adjust and Edit tabs: the photo, the row of photos under it, and the panels for the
/// photo or for its areas.
struct AdjustView: View {
    @ObservedObject var library: Library
    @ObservedObject var editor: Editor

    init(library: Library) {
        self.library = library
        editor = library.editor
    }

    var body: some View {
        VStack(spacing: 0) {
            AdjustBar(library: library, editor: editor)
            Rectangle().fill(Color.border).frame(height: 1)
            GeometryReader { area in HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ZStack {
                        Color.window
                        if let view = editor.view, let crop = editor.crop {
                            PhotoHolder(view: view)
                            CropHolder(view: crop)
                        } else { words("This Mac’s graphics can’t show photos here") }
                        if library.current == nil { words("No photo is selected", "Choose one in Culling.") }
                        else if let problem = editor.problem { words(problem) }
                    }
                    .overlay(alignment: .bottom) { notice }
                    .overlay(alignment: .top) {
                        if let news = library.applying { LookStrip(library: library, news: news) }
                        else if library.removed != (0, 0) { RemovedStrip(library: library) }
                    }
                    .clipped()
                    if editor.showsStrip {
                        Rectangle().fill(Color.border).frame(height: 1)
                        FilmstripHolder(strip: library.strip).frame(height: Filmstrip.height)
                    }
                }
                Rectangle().fill(Color.border).frame(width: 1)
                Group { if editor.isLocal { EditSidebar(editor: editor, areas: editor.areas, retouching: editor.retouching) } else { AdjustSidebar(library: library, editor: editor) } }
                    .frame(width: isWide ? min(600, max(330, area.size.width * 0.5)) : 330)
            } }
        }
    }

    /// For a larger curve.
    private var isWide: Bool { editor.largePanel.map(editor.openPanels.contains) ?? false }

    @ViewBuilder private var notice: some View {
        if let text = editor.notice {
            Notice(text: text, button: editor.picking == nil ? nil : editor.picking == .level ? "Stop drawing" : "Stop picking") { editor.stopPicking() }
        } else if editor.isLocal {
            ToolNotice(areas: editor.areas)
        }
    }

    private func words(_ title: String, _ text: String? = nil) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.system(size: 20, weight: .semibold))
            if let text { Text(text).foregroundStyle(Color.secondaryText) }
        }
        .multilineTextAlignment(.center).padding(.horizontal, 20).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.window.opacity(0.9))) // there may be a small picture behind
        .padding(30)
    }
}

/// A line of text on the photo, with what one can do about it.
struct Notice: View {
    let text: String, button: String?
    let act: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(text)
            if let button { Button(button, action: act).buttonStyle(SmallButton()).focusable(false) }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.window.opacity(0.9)))
        .padding(.bottom, 14)
    }
}

private struct PhotoHolder: NSViewRepresentable {
    let view: PhotoView

    func makeNSView(context: Context) -> PhotoView { view }
    func updateNSView(_ view: PhotoView, context: Context) {}
}

/// Two or more words of which one is on.
struct Choice<Value: Hashable>: View {
    let values: [(Value, String)], selected: Value
    var width: CGFloat?, height = 26.0
    /// For many words in a row.
    var isTight = false
    /// Those with something in them get a dot, so that a change behind another word is not forgotten.
    var changed: Set<Value> = []
    let choose: (Value) -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 0) {
            ForEach(values, id: \.0) { value, name in
                let isOn = value == selected, isChanged = changed.contains(value)
                Button { if !isOn { choose(value) } } label: {
                    HStack(spacing: 4) {
                        Text(name).fontWeight(isOn ? .semibold : .regular).lineLimit(1)
                        if isChanged { Circle().fill(isOn ? Color.window : .accent).frame(width: 5, height: 5) }
                    }
                        .foregroundStyle(isOn ? Color.window : .primaryText)
                        .font(.system(size: isTight ? 12 : 13))
                        .padding(.horizontal, width != nil ? 0 : isTight ? 4 : 10)
                        .frame(width: width).frame(maxWidth: width == nil ? .infinity : nil).frame(height: height)
                        .background(isOn ? Color.secondaryText : .raised)
                        .contentShape(Rectangle())
                }
                .buttonStyle(Plain()).focusable(false)
                .accessibilityLabel(isChanged ? "\(name), changed" : name)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: Look.color(0x4c4c4c))))
        .opacity(isEnabled ? 1 : 0.45)
    }
}

/// Buttons without the system's own way to look switched off: they do that themselves.
private struct Plain: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(configuration.isPressed ? 0.7 : 1) }
}

private struct AdjustBar: View {
    @ObservedObject var library: Library
    @ObservedObject var editor: Editor

    var body: some View {
        HStack(spacing: 12) {
            if let photo = library.current {
                Text(photo.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                VersionPick(library: library, photo: photo, isActive: true).frame(width: photo.versionWords == nil ? 96 : 130)
                Text(position).foregroundStyle(Color.secondaryText).monospacedDigit().lineLimit(1).fixedSize()
                if library.stripIsPart { Button("Go through all photos") { library.leaveScope() }.buttonStyle(SmallButton()) }
            }
            Spacer(minLength: 4)
            Button("Undo") { library.undo() }.buttonStyle(SmallButton()).disabled(!library.canUndo)
            Button("Redo") { library.redo() }.buttonStyle(SmallButton()).disabled(!library.canRedo)
            Button("Show original") { editor.setOriginal(!editor.showsOriginal) }.buttonStyle(SmallButton(isOn: editor.showsOriginal))
                .disabled(editor.opened == nil).help("The photo without your changes (O)")
            if editor.brightest > 1 {
                Choice(values: [(false, "SDR"), (true, "HDR")], selected: editor.isHDR, width: 48) { editor.setHDR($0) }
                    .disabled(editor.opened == nil)
                    .help("HDR shows the photo’s highlights brighter than normal white, as far as this screen can. It is remembered for each photo.")
            }
            Choice(values: [(true, "Fit"), (false, "100%")], selected: editor.isFit, width: 52) { _ in editor.toggleZoom() }
                .disabled(editor.isCropping).help("Click the photo to switch (Z)")
            Button(editor.showsStrip ? "Hide photos" : "Show photos") { editor.showsStrip.toggle() }.buttonStyle(SmallButton())
        }
        .focusable(false)
        .padding(.horizontal, 14).frame(height: 50)
    }

    private var position: String {
        guard let (place, count) = library.stripPosition else { return "" }
        return "\(place.formatted()) of \(count.formatted())" + (library.stripIsPart ? " selected" : "")
    }
}

// MARK: the panels

private struct AdjustSidebar: View {
    let library: Library
    @ObservedObject var editor: Editor

    var body: some View {
        GeometryReader { area in
            VStack(spacing: 0) {
                ScopesView(scopes: editor.scopes, clipping: editor.clipping, height: min(max(area.size.height * 0.16, 80), 140))
                Rectangle().fill(Color.border).frame(height: 1)
                LookButtons(library: library).padding(.horizontal, 14).padding(.vertical, 9)
                Rectangle().fill(Color.border).frame(height: 1)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Editor.Panel.allCases, id: \.self) { panel in
                            PanelView(editor: editor, panel: panel)
                            Rectangle().fill(Color.border).frame(height: 1)
                        }
                    }
                    .disabled(editor.isLocked).opacity(editor.isLocked ? 0.45 : 1)
                }
            }
        }
        .background(Color.sidebar)
    }
}

struct PanelView: View {
    @ObservedObject var editor: Editor
    let panel: Editor.Panel

    var body: some View {
        let isOpen = editor.openPanels.contains(panel), isReady = editor.opened != nil
        // an area has only a part of it
        let name = editor.target != nil && panel == .finish ? "Detail" : panel.rawValue
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button { if isOpen { editor.openPanels.remove(panel) } else { editor.openPanels.insert(panel) } } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(isOpen ? 90 : 0)).foregroundStyle(Color.secondaryText)
                        Text(name).font(.system(size: 14, weight: .semibold))
                        Spacer(minLength: 0)
                    }
                    .frame(height: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(name), \(isOpen ? "open" : "closed")")
                Button("Reset") { editor.reset(panel) }.buttonStyle(SmallButton()).disabled(!editor.isChanged(panel))
                Choice(values: [(true, "On"), (false, "Off")], selected: editor.isOn(panel) || !isReady, width: 34) { editor.turn(panel, on: $0) }
                    .disabled(!isReady)
                    .help("Off shows the \(editor.target == nil ? "photo" : "area") without this panel’s changes. They are kept.")
            }
            if isOpen {
                VStack(alignment: .leading, spacing: 8) {
                    switch panel {
                    case .frame: FramePanel(editor: editor)
                    case .whiteBalance: WhitePanel(editor: editor)
                    case .light: LightPanel(editor: editor)
                    case .presence: PresencePanel(editor: editor)
                    case .toneCurves: ToneCurvesPanel(editor: editor)
                    case .color: ColorPanel(editor: editor)
                    case .colorCurves: ColorCurvesPanel(editor: editor)
                    case .pointColor: PointColorPanel(editor: editor)
                    case .finish: FinishPanel(editor: editor)
                    }
                }
                .opacity(editor.isOn(panel) || !isReady ? 1 : 0.5)
                .padding(.top, 2).padding(.bottom, 14)
            }
        }
        .focusable(false)
        .padding(.horizontal, 14)
    }
}

/// A menu that looks like the other buttons.
struct Pick: View {
    let title: String, items: [(name: String, action: () -> Void)?]
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Menu {
            ForEach(items.indices, id: \.self) { k in
                if let item = items[k] {
                    Button { item.action() } label: {
                        if item.name == title { Label(item.name, systemImage: "checkmark") } else { Text(item.name) }
                    }
                } else {
                    Divider()
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.secondaryText)
            }
            .padding(.horizontal, 10).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.raised))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: Look.color(0x4c4c4c))))
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(Plain()).menuIndicator(.hidden).focusable(false)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

/// Settings that few people need, one step deeper.
struct Deeper<Content: View>: View {
    @ObservedObject var editor: Editor
    let detail: Editor.Detail, title: String
    @ViewBuilder let content: Content

    var body: some View {
        let isOpen = editor.openDetails.contains(detail)
        Button { if isOpen { editor.openDetails.remove(detail) } else { editor.openDetails.insert(detail) } } label: {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(isOpen ? 90 : 0))
                Text(title)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.secondaryText).frame(height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(isOpen ? "open" : "closed")")
        if isOpen { VStack(alignment: .leading, spacing: 8) { content }.padding(.leading, 16) }
    }
}

func note(_ text: String) -> some View {
    Text(text).font(.system(size: 12)).foregroundStyle(Color.secondaryText).fixedSize(horizontal: false, vertical: true)
}

private struct WhitePanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        if editor.opened?.isMonochrome ?? false {
            note("This camera records no colors, so there is nothing to balance.")
        } else if editor.isGray, editor.target != nil {
            note("The photo is black and white, so an area has no colors to balance.")
        } else {
            let isReady = editor.opened != nil, isArea = editor.target != nil
            Group {
                HStack(spacing: 6) {
                    Button("Pick a neutral") { editor.pick(.white) }.buttonStyle(SmallButton(isOn: editor.picking == .white))
                        .help("Then click something in the photo that should be neutral gray or white")
                    if !isArea {
                        Button("Auto") { editor.findWhite() }.buttonStyle(SmallButton())
                            .help("Guess the color of the light from the photo")
                    }
                    Button(editor.usualLight) { editor.useAsShot() }.buttonStyle(SmallButton(isOn: isReady && editor.light == editor.usualLight))
                        .help(isArea ? "The same light as in the rest of the photo" : "What the camera has chosen")
                    Spacer(minLength: 0)
                }
                HStack {
                    Text("Light source").opacity(isReady ? 1 : 0.45)
                    Spacer()
                    Pick(title: editor.light, items: [(editor.usualLight, { editor.useAsShot() }), nil]
                         + Editor.lights.map { light in (light.name, { editor.use(light) }) }
                         + (editor.light == "Custom" ? [nil, ("Custom", {})] : []))
                        .frame(width: 150)
                }
            }
            .disabled(!isReady)
            ControlSlider(editor: editor, name: "Temperature", control: TT_TEMPERATURE, look: .temperature,
                          help: "To the left the photo gets cooler, to the right warmer.")
            ControlSlider(editor: editor, name: "Tint", control: TT_TINT, look: .tint, help: "To the left greener, to the right more magenta.")
        }
    }
}

private struct LightPanel: View {
    @ObservedObject var editor: Editor

    private static let tones: [(value: tt_tone, name: String)] = [(TT_SMOOTH, "Smooth"), (TT_FILMIC, "Filmic"), (TT_AGX, "AgX")]
    private static let inFile = "As in the file"
    /// What sets them apart, measured on a chart of six colors and gray.
    private static let lines = [
        "Smooth": "Strong colors that fade slowly to white in very bright parts.",
        "Filmic": "Softer contrast and calmer colors. Bright colors last longer, but white comes sooner.",
        "AgX": "Much like Smooth, but bright colors turn pale sooner."]

    private var tone: String {
        Self.tones.first { Float($0.value.rawValue) == editor.adjust[editor.toneControl] }?.name ?? Self.inFile
    }

    var body: some View {
        let isReady = editor.opened != nil, isRaw = editor.opened?.isRaw ?? true
        // a film has a tone mapping of its own
        let isArea = editor.target != nil
        let isFilm = editor.hasFilmTone, hasNone = isReady && !isArea && (isFilm || tone == Self.inFile)
        let names = (isRaw ? [] : [(value: TT_AS_IN_FILE, name: Self.inFile)]) + Self.tones
        if !isArea { toneMapping(names, isReady, isFilm) }
        ControlSlider(editor: editor, name: "Exposure", control: TT_EXPOSURE, help: "The brightness of everything. One stop is twice or half the light.")
        ControlSlider(editor: editor, name: "Contrast", control: editor.contrastControl, help: "The difference between dark and bright.")
            .disabled(hasNone).opacity(hasNone ? 0.45 : 1)
        ControlSlider(editor: editor, name: "Highlights", control: TT_HIGHLIGHTS, help: "Bright parts, like a sky.")
        ControlSlider(editor: editor, name: "Shadows", control: TT_SHADOWS, help: "Dark parts that still have detail.")
        ControlSlider(editor: editor, name: "Whites", control: TT_WHITES, help: "The bright end of the photo. To the right bright parts become white, to the left they turn gray.")
        ControlSlider(editor: editor, name: "Blacks", control: TT_BLACKS, help: "The dark end of the photo. To the left dark parts become black, to the right they get lighter.")
        Deeper(editor: editor, detail: .steps, title: "Brightness in nine steps") {
            note("Each slider is for one brightness, about as gray as the field beside it. They come on top of Highlights and Shadows.")
            ForEach(Self.steps.indices.reversed(), id: \.self) { k in
                HStack(alignment: .center, spacing: 10) {
                    RoundedRectangle(cornerRadius: 3).fill(Color(white: Self.gray(tt_step_stops(Int32(k)))))
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color(nsColor: Look.color(0x4c4c4c))))
                        .frame(width: 26, height: 26).accessibilityHidden(true)
                    ControlSlider(editor: editor, name: Self.steps[k], control: Editor.Panel.steps[k],
                                  help: "Makes this brightness lighter or darker, and what is close to it a little less. 100 is one and a half stops.")
                }
            }
        }
    }

    private static let steps = ["Darkest", "Nearly black", "Very dark", "Dark", "Fairly dark", "Middle gray", "Bright", "Very bright", "Brightest"]
    /// About how bright a photo shows this light, in stops from middle gray.
    private static func gray(_ stops: Float) -> Double {
        let gray = 0.1845, light = pow(gray * pow(2, Double(stops)), 1.5), shown = light / (light + pow(gray, 1.5) * (1 - gray) / gray)
        return shown <= 0.0031308 ? 12.92 * shown : 1.055 * pow(shown, 1 / 2.4) - 0.055
    }

    @ViewBuilder private func toneMapping(_ names: [(value: tt_tone, name: String)], _ isReady: Bool, _ isFilm: Bool) -> some View {
        HStack {
            Text("Tone mapping").opacity(isReady && !isFilm ? 1 : 0.45).help("How the light in the scene is fitted into what a screen or paper can show")
            Spacer()
            Pick(title: isReady ? tone : "Smooth", items: names.map { tone in
                (tone.name, { editor.set(editor.toneControl, to: Float(tone.value.rawValue)) })
            })
            .frame(width: 150)
        }
        .disabled(!isReady || isFilm)
        if isReady, isFilm {
            note("The film look “\(editor.film?.name ?? "")” takes the place of Tone mapping and Contrast. They come back as they were when you choose None under Detail and finish.")
        } else if isReady, tone == Self.inFile { note("This picture was finished before, so it has no tone mapping of ours, and Contrast has nothing to work on. Choose one to use it.") } else if isReady, let line = Self.lines[tone] { note(line) }
    }
}

private struct ColorPanel: View {
    @ObservedObject var editor: Editor
    var body: some View {
        let isReady = editor.opened != nil, isArea = editor.target != nil
        if editor.opened?.isMonochrome ?? false { note("This camera records no colors. The wheels tint the \(isArea ? "area" : "photo").") }
        if !isArea {
            Choice(values: [(false, "Color"), (true, "Black and white")], selected: editor.isGray) { editor.setGray($0) }
                .disabled(!isReady)
        }
        if editor.isGray, isArea {
            note("The photo is black and white, so an area has no colors to change.")
        } else if editor.isGray {
            note("How bright each color becomes in gray").padding(.top, 2)
            ControlSlider(editor: editor, name: "Red", control: TT_GRAY_RED, look: .red)
            ControlSlider(editor: editor, name: "Green", control: TT_GRAY_GREEN, look: .green)
            ControlSlider(editor: editor, name: "Blue", control: TT_GRAY_BLUE, look: .blue)
        } else {
            VStack(spacing: 14) {
                ForEach([[Wheel.shadows, .mids], [.highs, .overall]], id: \.self) { pair in
                    HStack(spacing: 18) { ForEach(pair, id: \.self) { WheelView(editor: editor, wheel: $0) } }
                }
            }
            .padding(.vertical, 4)
            ControlSlider(editor: editor, name: "Vibrance", control: TT_VIBRANCE, help: "Strengthens weak colors more than strong ones.")
            ControlSlider(editor: editor, name: "Saturation", control: TT_SATURATION, help: "The strength of all colors.")
            Deeper(editor: editor, detail: .ranges, title: "Where shadows and highlights begin") {
                ControlSlider(editor: editor, name: "Middle", control: TT_MIDDLE, help: "The brightness where the Shadows wheel ends and the Highs wheel begins.")
                ControlSlider(editor: editor, name: "Reach of the shadows", control: TT_SHADOWS_REACH, help: "How far the Shadows wheel goes into the middle tones.")
                ControlSlider(editor: editor, name: "Reach of the highlights", control: TT_HIGHS_REACH, help: "How far the Highs wheel goes into the middle tones.")
            }
        }
    }
}
