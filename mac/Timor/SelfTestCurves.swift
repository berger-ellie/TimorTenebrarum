/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/


import AppKit
import QuartzCore
import TimorBridge

/// Curves and point color, driven with the mouse and the keys.
extension SelfTest {
    typealias Point = Curve.Point

    /// The editor for this curve, after its tab was chosen.
    func graph(_ curve: Curve) -> CurveGraph? {
        guard let graph = all(CurveGraph.self).first(where: { $0.curve == curve }) else { return nil }
        graph.scrollToVisible(graph.bounds)
        return graph
    }

    private func show(_ curve: Curve) async -> CurveGraph? {
        if curve.isDiagonal { editor.toneTab = curve } else { editor.colorTab = curve }
        await pause(0.1)
        let shown = graph(curve)
        await settle()
        return shown
    }

    private func points(_ curve: Curve) -> [Point] { editor.adjust[curve.raw] }

    private func click(_ at: NSPoint, _ clicks: Int = 1) async {
        for k in 1...clicks { mouse(.leftMouseDown, at, clicks: k); mouse(.leftMouseUp, at, clicks: k) }
        await settle()
    }

    private func type(_ text: String, into name: String) async -> Bool {
        guard let field = all(NumberField.Field.self).first(where: { $0.accessibilityLabel() == name }) else { return false }
        window.makeFirstResponder(field); await pause(0.05)
        await type(text); press("\r"); await settle()
        return true
    }

    /// Something for the tests with many photos and with restarts.
    func someCurves(_ k: Int) async {
        let tone = Curve.tones[k % 5], color = Curve.colors[k % 6]
        if let graph = await show(tone) { await drag([graph.place(of: Point(0.4, 0.4)), graph.place(of: Point(0.4, 0.48))]) }
        if let graph = await show(color) { await drag([graph.place(of: Point(0.6, 0)), graph.place(of: Point(0.6, 0.3))]) }
        if editor.colors.isEmpty { await pickColor(CGPoint(x: 0.5, y: 0.5)) }
        if let k = editor.selectedColor { editor.setColor(k, \.turn, to: 40); editor.setColor(k, \.range, to: 60); editor.end() }
        await settle()
        editor.toneTab = .rgb; await settle()
    }

    /// With the button's action and a click into the photo.
    func pickColor(_ place: CGPoint) async {
        let old = editor.colors.count
        editor.pick(.color); await settle()
        guard let view = editor.view, let at = view.point(of: place) else { return }
        await click(view.convert(at, to: nil))
        _ = await wait(8) { editor.colors.count > old || editor.picking == nil || !(editor.notice?.hasPrefix("Click the color") ?? false) }
        if editor.colors.count == old { say("  no color at \(place): \(editor.notice ?? "no answer")") }
        editor.stopPicking()
    }

    func curving() async {
        library.filter = Filter()
        await go(.adjust)
        guard await ready(), let view = editor.view, let start = editor.opened?.start else { return check("a photo is open", false) }
        await openEverything()
        editor.change { $0 = start }
        _ = await ready()

        // one curve and all that can be done with it
        guard let graph = await show(.rgb) else { return check("the RGB curve is there", false) }
        check("the photo's histogram is behind it", await wait(5) { editor.curvePhotos[.rgb] != nil })
        await click(graph.place(of: Point(0.5, 0.7)))
        check("a click adds a point: \(points(.rgb))", points(.rgb).count == 3 && abs(points(.rgb)[1].y - 0.7) < 0.02 && editor.selectedPoint(of: .rgb) == 1)
        let one = points(.rgb)
        await click(graph.place(of: Point(0.25, 0.4)))
        press("z", .command); await settle()
        check("a point is one step to undo", points(.rgb) == one)
        let light = await ready() ? await brightness() : 0
        await drag((0...12).map { graph.place(of: Point(0.5 - Float($0) * 0.01, 0.7 - Float($0) * 0.03)) })
        _ = await ready()
        let moved = points(.rgb), dark = await brightness()
        check("dragging moves it: \(moved[1]), brightness \(text(light, 4)) to \(text(dark, 4))",
              moved.count == 3 && abs(moved[1].x - 0.38) < 0.02 && abs(moved[1].y - 0.34) < 0.02 && dark < light * 0.8)
        press("z", .command); await settle(); _ = await ready()
        let undone = await brightness()
        check("one undo for the whole drag", points(.rgb) == one && abs(undone - light) < 0.002)
        press("Z", [.command, .shift]); await settle()
        check("and redo", points(.rgb) == moved)
        await drag([graph.place(of: moved[1]), graph.place(of: Point(2, 0.5)), graph.place(of: Point(3, 0.5))])
        check("a point stays between its neighbors: \(points(.rgb)[1].x)", points(.rgb).count == 3 && points(.rgb)[1].x < 1)
        press("z", .command); await settle()
        await click(graph.place(of: points(.rgb)[1]))
        check("typing: Before 40, After 55", await type("40", into: "RGB point: Before") && points(.rgb)[1].x == 0.4)
        check("  \(points(.rgb)[1])", await type("55", into: "RGB point: After, new") && abs(points(.rgb)[1].y - 0.55) < 1e-5)
        press("\u{7f}", code: 51); await settle()
        check("Delete removes the selected point, and a straight line is no change", points(.rgb).isEmpty && !editor.isChanged(.toneCurves))
        press("z", .command); await settle()
        await click(graph.place(of: points(.rgb)[1]), 2)
        check("so does a double-click", points(.rgb).isEmpty)
        await drag([graph.place(of: Point(1, 1)), graph.place(of: Point(0.9, 0.95)), graph.place(of: Point(0.8, 0.9))])
        await drag([graph.place(of: Point(0, 0)), graph.place(of: Point(0.03, 0)), graph.place(of: Point(0.06, 0))])
        check("the ends can be moved: \(points(.rgb))", points(.rgb).count == 2 && abs(points(.rgb)[1].x - 0.8) < 0.02 && abs(points(.rgb)[0].x - 0.06) < 0.02)
        await click(graph.place(of: points(.rgb)[1])); press("\u{7f}", code: 51); await settle()
        check("  but not removed: \(editor.notice ?? "")", points(.rgb).count == 2 && editor.notice != nil)
        for k in 0..<14 { await click(graph.place(of: Point(0.12 + 0.045 * Float(k), 0.2 + 0.045 * Float(k)))) }
        check("up to \(points(.rgb).count) points: \(editor.notice ?? "")", points(.rgb).count == Adjust.mostPoints && editor.notice != nil)
        await pictureIfAsked("curves-many-points")
        editor.reset(.rgb); await settle()
        check("Reset curve", points(.rgb).isEmpty)

        // the others with it at the same time
        for (curve, y) in [(Curve.rgb, 0.6), (.red, 0.6), (.green, 0.42), (.blue, 0.58), (.chroma, 0.7)] as [(Curve, Float)] {
            guard let graph = await show(curve) else { check("\(curve.rawValue) is there", false); continue }
            _ = await ready()
            let old = await average()
            await drag([graph.place(of: Point(0.5, 0.5)), graph.place(of: Point(0.5, (0.5 + y) / 2)), graph.place(of: Point(0.5, y))])
            _ = await ready()
            let new = await average()
            check("\(curve.rawValue): \(old.map { text($0, 3) }) to \(new.map { text($0, 3) })", points(curve).count == 3 && zip(old, new).contains { abs($0 - $1) > 0.003 })
        }
        check("all five are set at once", Curve.tones.allSatisfy { points($0).count == 3 })
        _ = await show(.red); await pictureIfAsked("curves-tone")
        editor.reset(.toneCurves); await settle()
        check("the panel's Reset resets all five", Curve.tones.allSatisfy { points($0).isEmpty } && !editor.isChanged(.toneCurves))

        // the color curves, with the picker
        for curve in Curve.colors {
            guard let graph = await show(curve) else { check("\(curve.rawValue) is there", false); continue }
            _ = await ready()
            _ = await wait(5) { editor.curvePhotos[curve] != nil }
            let old = await average(), where_ = colorful(curve)
            editor.pick(.curve(curve)); await settle()
            if let at = view.point(of: where_) { await click(view.convert(at, to: nil)) }
            let count = points(curve).count, is0 = points(curve).allSatisfy { $0.y == 0 }
            guard let k = editor.selectedPoint(of: curve) else { check("\(curve.rawValue): a point from the photo", false); continue }
            let point = points(curve)[k], wanted = editor.curvePhotos[curve]?.place(at: where_) ?? -1
            await drag([graph.place(of: point), graph.place(of: Point(point.x, 0.3)), graph.place(of: Point(point.x, 0.7))])
            _ = await ready()
            let new = await average()
            check("\(curve.rawValue): picked at \(text(Double(point.x), 3)), \(count) points, \(old.map { text($0, 3) }) to \(new.map { text($0, 3) })",
                  is0 && abs(point.x - wanted) < 0.01 && count >= 2 && points(curve).count == count && zip(old, new).contains { abs($0 - $1) > 0.0005 })
            // the mouse over the photo
            if let at = view.point(of: where_) { mouse(.mouseMoved, view.convert(at, to: nil)); view.onHover?(where_); await settle() }
            await pictureIfAsked("curves-\(curve.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))")
            view.onHover?(nil)
        }
        if let graph = await show(.hueLum) {
            editor.reset(.hueLum); await settle()
            await drag([graph.place(of: Point(0.005, 0)), graph.place(of: Point(0.005, 0.5))])
            let values = Curve.hueLum.values(points(.hueLum), softness: 40, from: 0, to: 1, count: 3)
            check("the two ends of a hue curve meet: \(values)", abs(values[0] - values[2]) < 1e-5 && values[0] > 0.3)
        }
        if let track = track("Softness") {
            await drag(track, to: 60)
            check("Softness: \(editor.adjust[TT_SOFTNESS]) for all of them", abs(editor.adjust[TT_SOFTNESS] - 60) < 3)
        } else { check("Softness is there", false) }
        editor.reset(.colorCurves); await settle()
        check("Reset for all six", !editor.isChanged(.colorCurves) && Curve.colors.allSatisfy { points($0).isEmpty })

        // point color
        _ = await ready()
        _ = await show(.hueSat); _ = await wait(5) { editor.curvePhotos[.hueSat] != nil }
        for place in [colorful(.hueSat), CGPoint(x: 0.25, y: 0.3), CGPoint(x: 0.75, y: 0.7)] { await pickColor(place) }
        check("three colors picked: \(editor.colors.map(\.name))", editor.colors.count == 3 && editor.selectedColor == 2)
        editor.selectColor(0); await settle()
        let name = editor.colors.first?.name ?? ""
        for (title, value, to) in [("Hue", \tt_point.turn, 60), ("Saturation", \.saturation, 40), ("Lightness", \.light, -30), ("Range", \.range, 75)] as [(String, WritableKeyPath<tt_point, Float>, Float)] {
            guard let track = track("\(name): \(title)") else { check("slider \(title) for \(name)", false); continue }
            _ = await ready()
            let old = editor.adjust, before = await average()
            await drag(track, to: to); _ = await ready()
            let new = editor.adjust, after = await average()
            press("z", .command); await settle()
            let back = editor.adjust == old
            press("Z", [.command, .shift]); await settle()
            check("\(name), \(title) \(new[point: 0][keyPath: value]): \(before.map { text($0, 4) }) to \(after.map { text($0, 4) }), one undo",
                  abs(new[point: 0][keyPath: value] - to) < 5 && back && editor.adjust == new && zip(before, after).contains { abs($0 - $1) > 0.00005 })
        }
        await pictureIfAsked("point-color")
        _ = await ready()
        let shown = await average()
        editor.hoverRange(0); await pause(0.4); _ = await ready()
        let range = await average()
        await pictureIfAsked("point-color-range")
        editor.hoverRange(nil); await pause(0.4); _ = await ready()
        let again = await average()
        check("Range shows what it reaches, and then the photo again", zip(shown, range).contains { abs($0 - $1) > 0.002 } && zip(shown, again).allSatisfy { abs($0 - $1) < 0.001 })
        let all = editor.adjust
        editor.turnColor(0, on: false); await settle(); editor.turnColor(0, on: true); await settle()
        check("a color off and on", editor.adjust == all)
        editor.removeColor(0); await settle()
        check("a color removed: \(editor.colors.map(\.name)) are left", editor.colors.count == 2 && editor.colors[0] == all[point: 1])
        press("z", .command); await settle()
        check("  and undo brings it back", editor.adjust == all)
        for k in 0..<5 { await pickColor(CGPoint(x: 0.1 + 0.18 * Double(k), y: 0.55)) }
        check("up to \(editor.colors.count) colors", editor.colors.count == Adjust.mostColors)
        await pictureIfAsked("point-color-eight")
        editor.reset(.pointColor); await settle()

        // black and white
        if let graph = await show(.hueHue) { await drag([graph.place(of: Point(0.3, 0)), graph.place(of: Point(0.3, 0.5))]) }
        let colored = editor.adjust
        editor.setGray(true); await settle(); _ = await ready()
        check("black and white shows only the curves that do something: \(editor.toneCurve.rawValue), \(editor.colorCurve.rawValue)",
              self.all(CurveGraph.self).allSatisfy { Curve.grays.contains($0.curve) } && editor.adjust[TT_GRAY_LAST] == 1)
        if let graph = self.graph(.hueLum) {
            _ = await wait(5) { editor.curvePhotos[.hueLum] != nil }
            let where_ = colorful(.hueLum), x = editor.curvePhotos[.hueLum]?.place(at: where_) ?? 0.1, old = await brightness()
            await drag([graph.place(of: Point(x, 0)), graph.place(of: Point(x, -0.4)), graph.place(of: Point(x, -0.9))])
            _ = await ready()
            let new = await brightness(), gray = await isGray()
            check("Hue vs Lum darkens one color in black and white: \(text(old, 4)) to \(text(new, 4))", new < old - 0.0005 && gray)
            await pictureIfAsked("curves-gray")
        } else { check("Hue vs Lum in black and white", false) }
        press("z", .command); press("z", .command); await settle()
        check("two steps back it is in color again", editor.adjust == colored)
        editor.change { $0 = start }; await settle()

        // HDR
        editor.change { $0[TT_HDR] = 1 }; await settle()
        if let graph = await show(.rgb) {
            await drag([graph.place(of: Point(1, 1)), graph.place(of: Point(1.2, 1.4)), graph.place(of: Point(1.5, 2))])
            check("HDR: the end goes above white, \(points(.rgb))", points(.rgb).last.map { abs($0.x - 1.5) < 0.05 && abs($0.y - 2) < 0.06 } ?? false)
            _ = await ready(); await pause(0.5)
            await pictureIfAsked("curves-hdr")
        }
        if await show(.lumSat) != nil { await pictureIfAsked("curves-hdr-lum-sat") }
        editor.largePanel = .colorCurves; _ = await show(.hueSat); await pause(0.5); _ = await ready()
        await pictureIfAsked("curves-larger")
        editor.largePanel = nil
        editor.change { $0 = start }; await settle()
        _ = await show(.rgb); _ = await show(.hueHue)
        await go(.culling)
    }

    /// A place in the photo with a strong, common color.
    private func colorful(_ curve: Curve) -> CGPoint {
        guard let photo = editor.curvePhotos[curve] else { return CGPoint(x: 0.5, y: 0.5) }
        let most = photo.histogram.indices.max { photo.histogram[$0] < photo.histogram[$1] } ?? 0
        let wanted = photo.from + (photo.to - photo.from) * Float(most) / Float(photo.histogram.count - 1)
        let k = photo.places.indices.min { abs(photo.places[$0] - wanted) < abs(photo.places[$1] - wanted) } ?? 0
        return CGPoint(x: (Double(k % photo.width) + 0.5) / Double(photo.width), y: (Double(k / photo.width) + 0.5) / Double(photo.height))
    }

    /// Red, green and blue on screen in linear light.
    private func average() async -> [Double] {
        guard let image = await drawnPhoto(), let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return [] }
        return bytes.withMemoryRebound(to: Float16.self, capacity: image.width * image.height * 4) { p in
            var sum = [0.0, 0, 0], n = 0.0
            for k in stride(from: 0, to: image.width * image.height, by: 11) { for c in 0..<3 { sum[c] += Double(p[4 * k + c]) }; n += 1 }
            return sum.map { $0 / n }
        }
    }

    // MARK: speed

    /// What this program has used so far, in seconds.
    static func processorTime() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    func curveSpeed() async {
        library.filter = Filter()
        await go(.adjust)
        guard await ready() else { return check("a photo is open", false) }
        await openEverything()
        editor.scopes.restore([.histogram, .waveform])
        let start = editor.opened!.start
        for state in ["one", "all", "near"] where wants(state) {
            let isHeavy = state != "one", isNear = state == "near"
            editor.change { $0 = start }
            _ = await ready()
            if isHeavy {
                for place in [CGPoint(x: 0.3, y: 0.3), CGPoint(x: 0.5, y: 0.6), CGPoint(x: 0.7, y: 0.4)] { await pickColor(place) }
                editor.change {
                    $0[TT_TONE] = Float(TT_FILMIC.rawValue)
                    for (_, control, to) in Self.sliders { $0[control] = to }
                    $0[TT_WHITE_CHOSEN] = 1
                    // to compare with versions that did not have them
                    if options["--without-finish"] != nil { $0[TT_PRESENCE] = 0; $0[TT_FINISH] = 0 }
                    for curve in Curve.tones { $0[curve.raw] = [Point(0, 0), Point(0.3, 0.27), Point(0.7, 0.74), Point(1, 1)] }
                    for curve in Curve.colors { $0[curve.raw] = [Point(0.2, 0.1), Point(0.6, -0.15)] }
                    for k in 0..<3 { $0[point: k].turn = 20; $0[point: k].light = 10 }
                    // each reaches the colors of the others, so they can't find their range themselves
                    if isNear { for k in 1..<3 { $0[point: k].hue = ($0[point: 0].hue + 0.02 * Float(k)).truncatingRemainder(dividingBy: 1) } }
                }
                _ = await ready()
            }
            say(isNear ? "\nthe same with three point colors that overlap:"
                : isHeavy ? "\nall curves, three point colors, every slider and Filmic in use:" : "\nonly the curve in use:")
            var every: [Double] = []
            func measure(_ name: String, _ places: [NSPoint]) async {
                let before = Self.processorTime(), began = CACurrentMediaTime()
                let (times, scopes, missing) = await latency { await drag(places, every: 0.016) }
                let busy = (Self.processorTime() - before) / (CACurrentMediaTime() - began) * 100
                every += times
                say("  \(name): \(spread(times)); scopes \(spread(scopes))" + (missing > 0 ? ", \(missing) not shown" : ""))
                say("      waits \(spread(queued)); engine \(spread(rendering)), modules \(spread(modules)); then to the screen \(spread(showing)); app late by \(spread(holding)); processor \(text(busy)) % of a core")
                press("z", .command); await pause(0.1); _ = await ready(5)
            }
            for curve in Curve.allCases where wants(curve.rawValue) && (!isNear || curve.raw == TT_CURVE_RGB || curve.raw == TT_HUE_LUM) {
                guard let graph = await show(curve) else { check("\(curve.rawValue) is there", false); continue }
                editor.focus(.curve(curve.raw)); await pause(0.25) // as the mouse would
                let middle: Float = curve.isDiagonal ? 0.5 : 0
                await measure(curve.rawValue, (0...60).map { graph.place(of: Point(0.45, middle + 0.2 * sin(Float($0) / 10))) })
            }
            if editor.colors.isEmpty { await pickColor(CGPoint(x: 0.5, y: 0.5)) }
            editor.selectColor(0); await pause(0.1)
            let name = editor.colors.first?.name ?? ""
            for title in ["Hue", "Saturation", "Lightness", "Range"] where wants(title) {
                guard let track = track("\(name): \(title)") else { check("slider \(title)", false); continue }
                track.scrollToVisible(track.bounds); await pause(0.1)
                editor.focus(title == "Range" ? .range(0) : .point(0)); await pause(0.25)
                let from: Float = title == "Range" ? 50 : 0, y = track.place(of: 0).y
                await measure("point color, \(title)", (0...60).map { NSPoint(x: track.place(of: from + 40 * sin(Float($0) / 10)).x, y: y) })
            }
            say("  all: \(spread(every))")
            check("mouse to screen under 100 ms for \(every.filter { $0 < 100 }.count) of \(every.count) changes", Double(every.filter { $0 < 100 }.count) > Double(every.count) * 0.98)
        }
        editor.change { $0 = start }
        _ = await ready()
        await go(.culling)
    }
}
