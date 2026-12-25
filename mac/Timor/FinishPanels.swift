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
import UniformTypeIdentifiers

struct PresencePanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        // an area is a part of the photo already
        let tones = editor.target == nil ? editor.presenceTab : .all
        if editor.target == nil {
            Choice(values: Tones.allCases.map { ($0, $0.rawValue) }, selected: tones, isTight: true, changed: changed) { editor.presenceTab = $0 }
                .disabled(editor.opened == nil)
            note(tones.help)
        }
        ControlSlider(editor: editor, name: "Texture", control: tones.texture,
                      help: "Fine detail like skin, fabric and bark: stronger to the right, softer to the left. Best judged at 100%.",
                      spoken: tones == .all ? nil : "Texture: \(tones.rawValue.lowercased())")
        ControlSlider(editor: editor, name: "Clarity", control: tones.clarity,
                      help: "The contrast of larger shapes: stronger to the right, softer to the left.",
                      spoken: tones == .all ? nil : "Clarity: \(tones.rawValue.lowercased())")
        ControlSlider(editor: editor, name: "Dehaze", control: TT_DEHAZE, help: "To the right haze goes away, to the left there is more of it.")
    }

    private var changed: Set<Tones> {
        guard let start = editor.start else { return [] }
        return Set(Tones.allCases.filter { tones in [tones.texture, tones.clarity].contains { editor.adjust[$0] != start[$0] } })
    }
}

struct FinishPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let isReady = editor.opened != nil
        HStack(alignment: .center, spacing: 10) {
            note(editor.isFit ? "Noise and sharpness can only be judged at 100%." : "At 100%, noise and sharpness look as they will in the exported photo.")
            Spacer(minLength: 0)
            Button(editor.isFit ? "Show 100%" : "Show all") { editor.toggleZoom() }.buttonStyle(SmallButton()).fixedSize()
        }
        .disabled(!isReady).opacity(isReady ? 1 : 0.45)
        if editor.target == nil {
            noise
            sharpening
            looks
        } else {
            if editor.areas.area?.hasRange ?? false {
                note("Noise reduction works before the colors of the photo are known. So it is not there for areas with a color or brightness range.")
            } else {
                noise
            }
            sharpening
        }
    }

    @ViewBuilder private var noise: some View {
        ControlSlider(editor: editor, name: "Noise reduction", control: TT_NOISE,
                      help: "Takes away the grain and color specks of photos made in little light. It knows how much noise this camera makes.")
        Deeper(editor: editor, detail: .noise, title: "Brightness and color noise") {
            ControlSlider(editor: editor, name: "Brightness", control: TT_NOISE_BRIGHTNESS, help: "How much of the grain goes away.",
                          spoken: "Noise reduction: brightness")
            ControlSlider(editor: editor, name: "Color", control: TT_NOISE_COLOR, help: "How much of the color specks goes away.",
                          spoken: "Noise reduction: color")
        }
    }

    @ViewBuilder private var sharpening: some View {
        ControlSlider(editor: editor, name: "Sharpening", control: TT_SHARPNESS, help: "Makes edges crisper.")
        Deeper(editor: editor, detail: .sharpness, title: "Which edges are sharpened") {
            ControlSlider(editor: editor, name: "Width of the edges", control: TT_SHARP_RADIUS,
                          help: "In pixels of the photo. Narrow for fine detail, wide for a photo that is a little out of focus.")
            ControlSlider(editor: editor, name: "Leave out weak edges", control: TT_SHARP_THRESHOLD,
                          help: "Further to the right only strong edges are sharpened, and smooth areas and noise stay as they are.")
        }
    }

    @ViewBuilder private var looks: some View {
        if !editor.films.isEmpty || !editor.adjust.film.isEmpty {
            line
            FilmPart(editor: editor)
        }
        line
        LUTPart(editor: editor)
        line
        grain
        line
        title("Vignette")
        ControlSlider(editor: editor, name: "Amount", control: TT_VIGNETTE, help: "To the right the edges of the photo get darker, to the left brighter.",
                      spoken: "Vignette: amount")
        ControlSlider(editor: editor, name: "Size", control: TT_VIGNETTE_SIZE, help: "How far it reaches from the corners into the photo.",
                      spoken: "Vignette: size")
        ControlSlider(editor: editor, name: "Softness", control: TT_VIGNETTE_SOFTNESS, help: "How gently it begins.", spoken: "Vignette: softness")
    }

    /// A film look has grain of its own, and one on top of the other would be too much.
    @ViewBuilder private var grain: some View {
        let isFilm = editor.hasFilmTone
        title("Grain").opacity(isFilm ? 0.45 : 1)
        Group {
            ControlSlider(editor: editor, name: "Amount", control: TT_GRAIN, help: "Grain as on film.", spoken: "Grain: amount")
            ControlSlider(editor: editor, name: "Size", control: TT_GRAIN_SIZE, help: "From fine to coarse.", spoken: "Grain: size")
        }
        .disabled(isFilm).opacity(isFilm ? 0.45 : 1)
        if isFilm {
            note("Off, as the film look has its own grain. Change that with Grain of the film, in the film’s settings above.")
        }
    }

    private var line: some View { Rectangle().fill(Color.border).frame(height: 1).padding(.vertical, 4) }
    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .semibold)).opacity(editor.opened == nil ? 0.45 : 1)
    }
}

/// The photo as if it had been taken on this film.
private struct FilmPart: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let isReady = editor.opened != nil, film = editor.film, isMissing = !editor.adjust.film.isEmpty && film == nil
        HStack {
            Text("Film look").font(.system(size: 13, weight: .semibold)).opacity(isReady ? 1 : 0.45)
                .help("How the photo would look on this film. It takes the place of Tone mapping and Contrast.")
            Spacer()
            // room for the longest name: the pushed films differ only at its end
            Pick(title: film?.name ?? "None", items: [("None", { editor.useFilm(nil) })] + groups).frame(width: 204)
        }
        .disabled(!isReady)
        if isMissing { note("The data for this photo’s film is not there, so the photo shows without it.") }
        if let film {
            if editor.isHDR { note("Films are SDR only: this one brings highlights down to the white of paper.") }
            Deeper(editor: editor, detail: .film, title: film.isSlide ? "Film settings" : "Paper and film settings") {
                if film.isSlide {
                    note("This is a slide film. It is seen as it is, without paper.")
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Print paper").opacity(isReady ? 1 : 0.45)
                        Pick(title: paperTitle, items: papers)
                    }
                    .disabled(!isReady)
                    ControlSlider(editor: editor, name: "Print brightness", control: TT_PRINT_BRIGHTNESS, help: "To the right the print gets brighter.")
                    ControlSlider(editor: editor, name: "Print contrast", control: TT_PRINT_CONTRAST, help: "The difference between dark and bright on the paper.")
                    ControlSlider(editor: editor, name: "Print warmth", control: TT_PRINT_WARMTH, help: "To the right the print gets more yellow, to the left more blue.")
                    ControlSlider(editor: editor, name: "Print tint", control: TT_PRINT_TINT, help: "To the right the print gets more magenta, to the left more green.")
                    ControlSlider(editor: editor, name: "Light on the film", control: TT_FILM_EXPOSURE,
                                  help: "As if the film had been exposed for longer or shorter. The print makes up for the brightness; the colors and the darkest and brightest parts change.")
                }
                ControlSlider(editor: editor, name: "Development", control: TT_FILM_PUSH,
                              help: "To the right the film is developed for longer, known as push, for more contrast. To the left shorter, known as pull, for less.")
                ControlSlider(editor: editor, name: "Glow around lights", control: TT_FILM_GLOW, help: "100 is as this film has it.")
                ControlSlider(editor: editor, name: "Grain of the film", control: TT_FILM_GRAIN, help: "100 is as this film has it.")
                VStack(alignment: .leading, spacing: 5) {
                    Text("Film size").opacity(isReady ? 1 : 0.45)
                    Choice(values: [(24, "Half frame"), (36, "35 mm"), (70, "Medium"), (127, "Large")], selected: editor.adjust[TT_FILM_SIZE], isTight: true) {
                        editor.set(TT_FILM_SIZE, to: $0)
                    }
                    .disabled(!isReady)
                }
                .help("How large the piece of film in the camera is. On larger film the same photo has finer grain and more detail.")
                ControlSlider(editor: editor, name: "Mist filter", control: TT_FILM_MIST,
                              help: "A filter in front of the lens that softens contrast and lets bright things glow.")
            }
        }
    }

    private typealias Items = [(name: String, action: () -> Void)?]

    /// Films for prints, slides, and black and white, with a line between them.
    private var groups: Items {
        let films = editor.films
        return [films.filter { !$0.isSlide && !$0.isGray }, films.filter { $0.isSlide && !$0.isGray }, films.filter(\.isGray)]
            .filter { !$0.isEmpty }.flatMap { group -> Items in [nil] + group.map { film in (film.name, { editor.useFilm(film) }) } }
    }

    private var usual: String { "Usual: \(editor.usualPaper?.name ?? "")" }
    private var paperTitle: String { editor.papers.first { $0.id == editor.adjust.paper }?.name ?? usual }
    private var papers: Items {
        [(usual, { editor.usePaper(nil) }), nil] + editor.papers.map { paper in (paper.name, { editor.usePaper(paper) }) }
    }
}

/// A look from a file, made with another program.
private struct LUTPart: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let isReady = editor.opened != nil, name = editor.adjust.lut, title = Editor.title(ofLUT: name)
        HStack {
            Text("LUT").font(.system(size: 13, weight: .semibold)).opacity(isReady ? 1 : 0.45)
                .help("A look from a .cube or .png file, made with another program")
            Spacer()
            Pick(title: name.isEmpty ? "None" : title, items: [("None", { editor.useLUT("") }), nil]
                 + editor.luts.map { lut in (Editor.title(ofLUT: lut), { editor.useLUT(lut) }) }
                 + (editor.luts.isEmpty ? [] : [nil]) + [("Choose a file…", choose)])
                .frame(width: 180)
        }
        .disabled(!isReady)
        if let problem = editor.lutProblem { note(problem) }
        if editor.isLUTMissing {
            note("The app’s copy of this LUT is gone, so the photo shows without it. Choose the file again.")
        } else if !name.isEmpty {
            ControlSlider(editor: editor, name: "Strength", control: TT_LUT_STRENGTH, help: "0 leaves the photo as it is.", spoken: "LUT: strength")
            if editor.isHDR { note("LUTs are SDR only: this one brings highlights down to normal white.") }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data, .png]
        panel.prompt = "Use"
        panel.message = "Choose a LUT as .cube or .png. The app keeps its own copy, so you can move the file later."
        if panel.runModal() == .OK, let file = panel.url { editor.addLUT(file) }
    }
}
