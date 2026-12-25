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

/// The panels Presence, and Detail and finish. Their sliders are in the test of all sliders.
extension SelfTest {
    /// A look that makes everything warmer.
    func writeLUT(_ name: String) -> URL? {
        let file = URL(fileURLWithPath: out).appendingPathComponent(name + ".cube"), steps = 9
        var text = "TITLE \"\(name)\"\nLUT_3D_SIZE \(steps)\n"
        for k in 0..<steps * steps * steps {
            let r = Double(k % steps) / 8, g = Double(k / steps % steps) / 8, b = Double(k / steps / steps) / 8
            text += "\(min(r * 1.1, 1)) \(g) \(b * 0.7)\n"
        }
        return (try? text.write(to: file, atomically: true, encoding: .utf8)) == nil ? nil : file
    }

    func finishing() async {
        library.filter = Filter()
        await go(.adjust)
        guard await ready() else { return check("a photo is open", false) }
        await openEverything()
        let start = editor.opened!.start
        editor.change { $0 = start }
        if let track = track("Dehaze") { track.scrollToVisible(track.bounds.insetBy(dx: 0, dy: -300)) }
        _ = await ready()
        await pictureIfAsked("presence")

        guard let file = writeLUT("Warm evening"), let broken = writeLUT("Broken") else { return check("test files", false) }
        try? "LUT_3D_SIZE 9\n0 0 0\n".write(to: broken, atomically: true, encoding: .utf8)
        editor.openPanels = [.finish]
        await pause(0.3)
        let before = await brightnessOfColors()
        editor.addLUT(broken)
        let isExplained = await wait(5) { editor.lutProblem != nil }
        check("a broken file is explained: \(editor.lutProblem ?? "")", isExplained && editor.adjust.lut.isEmpty)
        await pictureIfAsked("finish-problem")
        editor.addLUT(file)
        check("a LUT is used, and the text is gone", await wait(5) { !editor.adjust.lut.isEmpty } && editor.lutProblem == nil)
        await settle(); _ = await ready()
        let warm = await brightnessOfColors()
        check("the photo is warmer: red \(text(warm.x / before.x, 2)), blue \(text(warm.z / before.z, 2)) times", warm.x > before.x && warm.z < before.z * 0.95)
        await pictureIfAsked("finish")
        if let track = track("LUT: strength") {
            await drag(track, to: 0); _ = await ready()
            let none = await brightnessOfColors()
            check("strength 0 is the photo without it", abs(none.x - before.x) < 0.001 && abs(none.z - before.z) < 0.001)
            press("z", .command); await settle()
        } else { check("slider LUT: strength is there", false) }
        let name = editor.adjust.lut
        press("z", .command); await settle()
        check("one undo takes the LUT away", editor.adjust.lut.isEmpty && track("LUT: strength") == nil)
        press("Z", [.command, .shift]); await settle()
        check("and redo brings it back", editor.adjust.lut == name)
        try? FileManager.default.removeItem(at: file)
        editor.useLUT(""); await settle()
        check("None", editor.adjust.lut.isEmpty && editor.luts.contains(name))
        editor.useLUT(name); await settle(); _ = await ready()
        let again = await brightnessOfColors()
        check("without the file it can be chosen again and looks the same", abs(again.x - warm.x) < 0.001 && abs(again.z - warm.z) < 0.001 && !editor.isLUTMissing)
        editor.change { $0[TT_HDR] = 1 }; await settle(); _ = await ready()
        await pictureIfAsked("finish-hdr")
        editor.change { $0[TT_HDR] = 0 }
        editor.toggleZoom(); await settle(); _ = await ready()
        await pictureIfAsked("finish-100")
        editor.fit()
        editor.change { $0 = start }
        if editor.films.isEmpty { say("no film data here, so no films to test") } else { await filming() }
        editor.change { $0 = start }
        await openEverything()
        _ = await ready()
        await go(.culling)
    }

    /// A film takes the place of Tone mapping and Contrast, and gives it back.
    private func filming() async {
        editor.openPanels = [.light, .finish]
        editor.openDetails = [.film]
        editor.change { $0[TT_CONTRAST] = 30; $0[TT_GRAIN] = 40 }
        await settle(); _ = await ready()
        let before = await brightnessOfColors()
        check("Contrast and Grain can be moved", track("Contrast")?.isEnabled == true && track("Grain: amount")?.isEnabled == true)
        await showGrain("grain")
        guard let film = editor.films.first(where: { !$0.isSlide && !$0.isGray }), let slide = editor.films.first(where: \.isSlide) else { return check("films", false) }
        editor.useFilm(film); await settle(); _ = await ready(8)
        guard let paper = editor.papers.first(where: { $0.id != editor.usualPaper?.id }) else { return check("papers", false) }
        let printed = await brightnessOfColors()
        check("\(film.name) on \(editor.paper?.name ?? "nothing"): red \(text(printed.x / before.x, 2)), blue \(text(printed.z / before.z, 2)) times", printed != before)
        check("Contrast is off, with its value", track("Contrast")?.isEnabled == false && editor.adjust[TT_CONTRAST] == 30)
        check("Grain is, too", track("Grain: amount")?.isEnabled == false && track("Grain: size")?.isEnabled == false && editor.adjust[TT_GRAIN] == 40)
        await showGrain("grain-with-film")
        await pictureIfAsked("film")
        editor.usePaper(paper); await settle(); _ = await ready(8)
        check("another paper looks different", await brightnessOfColors() != printed)
        press("z", .command); await settle(); _ = await ready(8)
        check("and one undo brings the first one back", editor.adjust.paper.isEmpty && editor.adjust.film == film.id)
        if let track = track("Print brightness") {
            await drag(track, to: 50); await settle(); _ = await ready(8)
            let brighter = await brightnessOfColors()
            check("Print brightness makes it brighter", brighter.y > printed.y)
        } else { check("slider Print brightness is there", false) }
        editor.useFilm(slide); await settle(); _ = await ready(8)
        check("\(slide.name) has no paper", track("Print brightness") == nil && editor.paper == nil)
        await pictureIfAsked("film-slide")
        editor.change { $0[TT_HDR] = 1 }; await settle(); _ = await ready(8)
        await pictureIfAsked("film-hdr")
        editor.change { $0[TT_HDR] = 0 }
        editor.useFilm(nil); await settle(); _ = await ready(8)
        let after = await brightnessOfColors()
        check("None: the photo is as it was before", after == before && track("Contrast")?.isEnabled == true && track("Grain: amount")?.isEnabled == true
              && editor.adjust[TT_CONTRAST] == 30 && editor.adjust[TT_GRAIN] == 40)
        // what a drag feels like with one
        editor.useFilm(film); await settle(); _ = await ready(8)
        for (name, control) in [("Exposure", TT_EXPOSURE), ("Print brightness", TT_PRINT_BRIGHTNESS), ("Light on the film", TT_FILM_EXPOSURE)] {
            guard let track = track(name) else { check("slider \(name) is there", false); continue }
            track.scrollToVisible(track.bounds); await pause(0.6)
            let range = Adjust.range(control), middle = (range.lowerBound + range.upperBound) / 2, y = track.place(of: middle).y
            let places = (0...60).map { NSPoint(x: track.place(of: middle + (range.upperBound - middle) * 0.3 * sin(Float($0) / 10)).x, y: y) }
            let (times, _, missing) = await latency { await drag(places, every: 0.016) }
            say("  with a film, \(name): \(spread(times)); engine \(spread(rendering))" + (missing > 0 ? ", \(missing) not shown" : ""))
        }
        editor.openDetails = []
    }

    private func showGrain(_ name: String) async {
        guard options["--pictures"] != nil, let grain = track("Vignette: softness"), let top = track("Exposure") else { return }
        grain.scrollToVisible(grain.bounds); await pause(0.3)
        await picture(name)
        top.scrollToVisible(top.bounds); await pause(0.3)
    }

    /// Mouse to screen for the sliders of the two panels.
    func finishSpeed() async {
        library.filter = Filter()
        await go(.adjust)
        guard await ready() else { return check("a photo is open", false) }
        await openEverything()
        editor.scopes.restore([.histogram, .waveform])
        let start = editor.opened!.start, all: [Editor.Panel] = [.presence, .finish]
        let filmSliders: [(name: String, control: tt_control, to: Float)] = [
            ("Exposure", TT_EXPOSURE, 0), ("Print brightness", TT_PRINT_BRIGHTNESS, 0), ("Print contrast", TT_PRINT_CONTRAST, 0), ("Print warmth", TT_PRINT_WARMTH, 0),
            ("Print tint", TT_PRINT_TINT, 0), ("Light on the film", TT_FILM_EXPOSURE, 0), ("Development", TT_FILM_PUSH, 0), ("Glow around lights", TT_FILM_GLOW, 0),
            ("Grain of the film", TT_FILM_GRAIN, 0), ("Mist filter", TT_FILM_MIST, 0)]
        for state in ["one", "all", "100", "film", "film100"] where wants(state) {
            editor.change { $0 = start }
            let isFilm = state.hasPrefix("film")
            if isFilm {
                guard let film = editor.films.first(where: { !$0.isSlide && !$0.isGray }) else { continue }
                editor.openPanels = [.light, .finish]
                editor.openDetails = [.film]
                editor.useFilm(film); await settle()
            }
            if state.hasSuffix("100") { editor.toggleZoom() }
            _ = await ready(8)
            if state == "all" {
                editor.change { for (_, control, to) in Self.sliders { $0[control] = to }; $0[TT_WHITE_CHOSEN] = 1 }
                _ = await ready()
            }
            await pause(0.5)
            say(state == "one" ? "\nonly the slider in use:" : state == "all" ? "\nevery slider in use:" : "\nonly the slider in use, " + (isFilm ? "with a film" : "") + (state.hasSuffix("100") ? " at 100 %:" : ":"))
            var every: [Double] = []
            for (name, control, _) in isFilm ? filmSliders : Self.sliders where isFilm || all.contains(where: { $0.controls.contains(control) }) && wants(name) {
                // what it belongs to has to be on
                let first = [TT_NOISE_BRIGHTNESS: TT_NOISE, TT_NOISE_COLOR: TT_NOISE, TT_SHARP_RADIUS: TT_SHARPNESS, TT_SHARP_THRESHOLD: TT_SHARPNESS,
                             TT_GRAIN_SIZE: TT_GRAIN, TT_VIGNETTE_SIZE: TT_VIGNETTE, TT_VIGNETTE_SOFTNESS: TT_VIGNETTE] as [tt_control: tt_control]
                let old = editor.adjust
                if let on = first[control], old[on] == 0 { editor.change { $0[on] = 50 }; _ = await ready(8) }
                guard let track = track(name) else { check("slider \(name) is there", false); continue }
                track.scrollToVisible(track.bounds); await pause(0.1)
                editor.focus(control); await pause(0.4) // as the mouse would
                let range = Adjust.range(control), middle = (range.lowerBound + range.upperBound) / 2, y = track.place(of: middle).y
                let places = (0...60).map { NSPoint(x: track.place(of: middle + (range.upperBound - middle) * 0.8 * sin(Float($0) / 10)).x, y: y) }
                let (times, scopes, missing) = await latency { await drag(places, every: 0.016) }
                every += times
                let released = CACurrentMediaTime(), isSharp = await ready(8)
                say("  \(name): \(spread(times)); engine \(spread(rendering)); scopes \(spread(scopes)); sharp \(text((CACurrentMediaTime() - released) * 1000)) ms after it"
                    + (isSharp ? "" : " (NOT)") + (missing > 0 ? ", \(missing) not shown" : ""))
                editor.change { $0 = old }; _ = await ready(8)
            }
            say("  all: \(spread(every))")
            check("mouse to screen under 100 ms for \(every.filter { $0 < 100 }.count) of \(every.count) changes", Double(every.filter { $0 < 100 }.count) > Double(every.count) * 0.98)
            if state.hasSuffix("100") { editor.fit() }
        }
        editor.change { $0 = start }
        _ = await ready()
        await go(.culling)
    }
}
