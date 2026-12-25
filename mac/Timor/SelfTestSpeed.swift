/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import TimorBridge

/// Mouse to screen where the most is going on: many areas, all tabs of Presence, the scopes in their window, the mist filter.
extension SelfTest {
    func moreSpeed() async {
        library.filter = Filter()
        for name in (options["--photos"] ?? "fuji-xt4").split(separator: ",") {
            await go(.culling)
            guard let photo = library.shown.map({ library.photo(at: $0) }).first(where: { $0.name.lowercased().hasPrefix(name.lowercased()) }) else { check("photo \(name) is there", false); continue }
            library.select(photo.id)
            await go(.adjust)
            guard await ready(), let opened = editor.opened else { check("\(name) opens", false); continue }
            let size = editor.view?.convertToBacking(editor.view?.bounds ?? .zero).size ?? .zero
            say("\n\(photo.name), \(opened.width) x \(opened.height), shown in \(Int(size.width)) x \(Int(size.height)) pixels")
            editor.scopes.restore([.histogram, .waveform])
            if wants("areas") { await areaSpeed(opened.start) }
            if wants("presence") { await tabSpeed(opened.start) }
            if wants("scopes") { await scopesSpeed(opened.start) }
            if wants("mist") { await mistSpeed(opened.start) }
        }
        await go(.culling)
    }

    private func areaSpeed(_ start: Adjust) async {
        await go(.edit)
        guard await ready() else { return check("the photo is open in Edit", false) }
        var used = start
        used[TT_EXPOSURE] = 0.5; used[TT_SATURATION] = 20; used[TT_CLARITY] = 20; used[TT_SHADOWS] = 20
        editor.set(areas: { areas in
            areas = (0..<4).map { k in
                var mask = Mask(kind: .linear)
                mask.from = [0.5, 0.1 * Float(k)]; mask.to = [0.5, 0.3 + 0.1 * Float(k)]
                return Area(id: Int32(k + 1), name: "Area \(k + 1)", feather: 50, masks: [mask], adjust: used)
            }
        })
        editor.end(); _ = await ready()
        editor.areas.select(3); await settle()
        if editor.areas.showsMask { editor.areas.toggleMask() }
        await openEverything()
        for isClose in [false, true] {
            if isClose { editor.toggleZoom() }
            await settle(); _ = await ready()
            say("third of four areas, \(isClose ? "at 100 %" : "fitted"):")
            for (name, control, reach) in [("Exposure", TT_EXPOSURE, Float(2)), ("Highlights", TT_HIGHLIGHTS, 90), ("Shadows", TT_SHADOWS, 90)] {
                let times = await measure(name, control, around: 0, by: reach).sorted()
                if !isClose { check("\(name): median under 80 ms", !times.isEmpty && times[times.count / 2] < 80) }
            }
        }
        editor.fit()
        editor.set(areas: { $0 = [] }); editor.end(); _ = await ready()
        await go(.adjust); _ = await ready()
    }

    /// Numbers in all four tabs of Presence.
    private func fillTabs(_ start: Adjust) async {
        editor.openPanels = [.light, .presence]
        editor.change {
            $0 = start
            for (k, tones) in Tones.allCases.enumerated() { $0[tones.texture] = [20, 15, -15, 30][k]; $0[tones.clarity] = [25, 20, 20, -20][k] }
        }
        editor.end(); editor.presenceTab = .highs
        await settle(); _ = await ready()
    }

    private func tabSpeed(_ start: Adjust) async {
        await fillTabs(start)
        for isClose in [false, true] {
            if isClose { editor.toggleZoom(); await settle(); _ = await ready() }
            say("Highs, with all four tabs in use, \(isClose ? "at 100 %" : "fitted"):")
            _ = await measure("Texture: highs", TT_TEXTURE_HIGHS, around: 0, by: 90)
            _ = await measure("Clarity: highs", TT_CLARITY_HIGHS, around: 0, by: 90)
        }
        editor.fit(); editor.presenceTab = .all
        editor.change { $0 = start }; editor.end(); _ = await ready()
    }

    /// The same drags with the scopes in the sidebar and in their window, twice, as other things change as well.
    private func scopesSpeed(_ start: Adjust) async {
        await fillTabs(start)
        for (name, shown, apart) in [("one scope in the sidebar", [Scopes.Kind.histogram], false), ("two in the sidebar", [.histogram, .waveform], false), ("all four in their window", [.histogram, .waveform], true),
                                     ("two in the sidebar, again", [.histogram, .waveform], false), ("all four in their window, again", [.histogram, .waveform], true)] {
            editor.scopes.restore(shown); editor.scopes.setApart(apart)
            await settle(); _ = await ready(); await pause(0.5)
            say("scopes: \(name):")
            _ = await measure("Exposure", TT_EXPOSURE, around: 0, by: 2)
            _ = await measure("Clarity: highs", TT_CLARITY_HIGHS, around: 0, by: 90)
        }
        editor.scopes.setApart(false); editor.presenceTab = .all
        editor.change { $0 = start }; editor.end(); _ = await ready()
    }

    private func mistSpeed(_ start: Adjust) async {
        guard let film = editor.films.first(where: { !$0.isSlide && !$0.isGray }) else { return check("there is a film", false) }
        editor.openPanels = [.light, .finish]; editor.openDetails = [.film]
        editor.useFilm(film); await settle(); _ = await ready(10)
        let filmed = editor.adjust
        for isClose in [false, true] {
            if isClose { editor.toggleZoom(); await settle(); _ = await ready(10) }
            say("with \(film.name), \(isClose ? "at 100 %" : "fitted"):")
            _ = await measure("Exposure", TT_EXPOSURE, around: 0, by: 2)
            for middle in [Float(10), 50, 95] {
                editor.change { $0[TT_FILM_MIST] = middle }; editor.end(); _ = await ready(10)
                say("  Mist filter around \(Int(middle)):")
                _ = await measure("Mist filter", TT_FILM_MIST, around: middle, by: middle < 50 ? 10 : 5)
                _ = await measure("Exposure", TT_EXPOSURE, around: 0, by: 2)
            }
            editor.change { $0 = filmed }; editor.end(); _ = await ready(10)
        }
        editor.fit(); editor.useFilm(nil); await settle()
        editor.change { $0 = start }; editor.end(); _ = await ready(10)
    }
}
