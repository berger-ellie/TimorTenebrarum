/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import Metal
import QuartzCore
import TimorBridge

/// The Adjust tab, driven with the mouse and the keys like a person does.
extension SelfTest {
    var editor: Editor { library.editor }

    func all<V: NSView>(_ type: V.Type, in view: NSView? = nil) -> [V] {
        guard let view = view ?? window.contentView else { return [] }
        return (view as? V).map { [$0] } ?? view.subviews.flatMap { all(type, in: $0) }
    }
    func track(_ name: String) -> Track? { all(Track.self).first { $0.accessibilityLabel() == name } }
    private func disc(_ wheel: Wheel) -> Disc? { all(Disc.self).first { $0.accessibilityLabel() == wheel.rawValue + ": color" } }

    func mouse(_ type: NSEvent.EventType, _ place: NSPoint, _ modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        if let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1) {
            NSApp.postEvent(event, atStart: false)
        }
    }

    /// One drag along these places in the window.
    func drag(_ places: [NSPoint], every seconds: Double = 0.016, _ modifiers: NSEvent.ModifierFlags = []) async {
        guard let first = places.first, let last = places.last else { return }
        mouse(.leftMouseDown, first, modifiers)
        for place in places.dropFirst() {
            let start = CACurrentMediaTime()
            await pause(seconds)
            holding.append((CACurrentMediaTime() - start - seconds) * 1000)
            mouse(.leftMouseDragged, place, modifiers)
        }
        await pause(seconds)
        mouse(.leftMouseUp, last, modifiers)
        await pause(0.05)
    }

    func drag(_ track: Track, to value: Float, steps: Int = 12) async {
        track.scrollToVisible(track.bounds)
        await settle()
        let from = track.place(of: track.value), to = track.place(of: value)
        await drag((0...steps).map { k in NSPoint(x: from.x + (to.x - from.x) * Double(k) / Double(steps), y: from.y) })
    }

    /// Open, and as sharp as it gets with the latest change.
    func ready(_ seconds: Double = 25) async -> Bool {
        await wait(seconds) { editor.opened != nil && editor.view?.isSharp ?? false && upToDate }
    }
    var upToDate: Bool { (editor.view?.picture?.info.change ?? 0) >= editor.lastChange }

    func go(_ tab: Library.Tab) async { library.tab = tab; await pause(0.15) }

    /// What the photo's view has drawn, as a picture.
    func drawnPhoto() async -> CGImage? {
        guard let view = editor.view, view.picture != nil else { return nil }
        var result: CGImage?, done = false
        view.draw { buffer, width, height in
            let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
            if let provider = CGDataProvider(data: Data(bytes: buffer.contents(), count: width * height * 8) as CFData) {
                result = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: width * 8,
                                 space: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!, bitmapInfo: info, provider: provider,
                                 decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
            done = true
        }
        _ = await wait(3) { done }
        return result
    }

    /// How bright the photo is on screen, on average, in linear light.
    func brightness() async -> Double {
        guard let image = await drawnPhoto(), let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return 0 }
        return bytes.withMemoryRebound(to: Float16.self, capacity: image.width * image.height * 4) { p in
            var sum = 0.0, n = 0.0
            for k in stride(from: 0, to: image.width * image.height, by: 7) { sum += Double(p[4 * k + 1]); n += 1 }
            return sum / n
        }
    }

    /// How bright each color is: saturation can change without the brightness.
    func brightnessOfColors() async -> SIMD3<Double> {
        guard let image = await drawnPhoto(), let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return .zero }
        return bytes.withMemoryRebound(to: Float16.self, capacity: image.width * image.height * 4) { p in
            var sum = SIMD3<Double>.zero, n = 0.0
            for k in stride(from: 0, to: image.width * image.height, by: 7) {
                sum += SIMD3(Double(p[4 * k]), Double(p[4 * k + 1]), Double(p[4 * k + 2])); n += 1
            }
            return sum / n
        }
    }

    // MARK: what it does

    static let sliders: [(name: String, control: tt_control, to: Float)] = [
        ("Temperature", TT_TEMPERATURE, 3400), ("Tint", TT_TINT, 40), ("Exposure", TT_EXPOSURE, 1.2), ("Contrast", TT_CONTRAST, 45),
        ("Highlights", TT_HIGHLIGHTS, -60), ("Shadows", TT_SHADOWS, 55), ("Whites", TT_WHITES, 40), ("Blacks", TT_BLACKS, -35),
        ("Very dark", TT_STEP_3, 40), ("Brightest", TT_STEP_9, -50),
        ("Shadows: brightness", TT_SHADOWS_BRIGHTNESS, 30), ("Mids: brightness", TT_MIDS_BRIGHTNESS, -25),
        ("Highs: brightness", TT_HIGHS_BRIGHTNESS, 25), ("Overall: brightness", TT_OVERALL_BRIGHTNESS, 20),
        ("Vibrance", TT_VIBRANCE, 50), ("Saturation", TT_SATURATION, -30), ("Middle", TT_MIDDLE, 1),
        ("Reach of the shadows", TT_SHADOWS_REACH, 40), ("Reach of the highlights", TT_HIGHS_REACH, -40),
        ("Texture", TT_TEXTURE, 60), ("Clarity", TT_CLARITY, 50), ("Dehaze", TT_DEHAZE, 40), ("Noise reduction", TT_NOISE, 60),
        ("Noise reduction: brightness", TT_NOISE_BRIGHTNESS, 40), ("Noise reduction: color", TT_NOISE_COLOR, 70),
        ("Sharpening", TT_SHARPNESS, 50), ("Width of the edges", TT_SHARP_RADIUS, 3), ("Leave out weak edges", TT_SHARP_THRESHOLD, 30),
        ("Grain: amount", TT_GRAIN, 40), ("Grain: size", TT_GRAIN_SIZE, 70), ("Vignette: amount", TT_VIGNETTE, 60),
        ("Vignette: size", TT_VIGNETTE_SIZE, 70), ("Vignette: softness", TT_VIGNETTE_SOFTNESS, 30)]

    func openEverything() async {
        editor.openPanels = Set(Editor.Panel.allCases)
        editor.openDetails = [.steps, .ranges, .noise, .sharpness]
        editor.presenceTab = .all
        editor.showsStrip = true
        if editor.isGray { editor.setGray(false) }
        await pause(0.2)
    }

    func adjusting() async {
        await go(.culling)
        library.filter = Filter(); library.filter.showsRejected = true
        library.show(.grid)
        guard library.shown.count > 7 else { return check("enough photos", false) }
        let photo = library.photo(at: 2), before = marks()
        library.select(photo.id); await settle()

        // opening
        let start = CACurrentMediaTime()
        library.tab = .adjust
        let isThere = await wait(25) { editor.opened?.id == photo.id && editor.view?.picture != nil }
        let first = (CACurrentMediaTime() - start) * 1000, sharp = await ready()
        check("Adjust opens the photo selected in Culling: \(photo.name)", isThere && sharp)
        say("  picture after \(text(first)) ms, sharp after \(text((CACurrentMediaTime() - start) * 1000)) ms")
        await openEverything()
        guard let view = editor.view, let start0 = editor.opened?.start else { return check("the photo is open", false) }
        editor.change { $0 = start0 }
        _ = await ready()
        await pictureIfAsked("adjust")

        // every slider: a drag is one step
        for (name, control, to) in Self.sliders {
            guard let track = track(name) else { check("slider \(name) is there", false); continue }
            _ = await ready(5)
            let old = editor.adjust, light = await brightness()
            await drag(track, to: to)
            let new = editor.adjust, range = Adjust.range(control), close = (range.upperBound - range.lowerBound) * 0.02
            let moved = abs(new[control] - to) <= max(close, 0.02)
            _ = await ready(5)
            press("z", .command); await settle()
            let back = editor.adjust == old
            _ = await ready(5)
            let same = abs(await brightness() - light) < 0.002
            press("Z", [.command, .shift]); await settle()
            check("\(name): a drag to \(to) gives \(new[control]), one undo brings it back, redo sets it again",
                  moved && back && same && editor.adjust == new)
        }
        for tones in Tones.allCases.dropFirst() {
            editor.presenceTab = tones; await settle()
            for (name, control) in [("Texture", tones.texture), ("Clarity", tones.clarity)] {
                guard let track = track("\(name): \(tones.rawValue.lowercased())") else { check("slider \(name) for \(tones.rawValue) is there", false); continue }
                let old = editor.adjust
                await drag(track, to: 60); _ = await ready(5)
                var only = old
                only[control] = editor.adjust[control]
                check("\(name) for \(tones.rawValue): \(editor.adjust[control]), and nothing else changes", abs(editor.adjust[control] - 60) < 4 && editor.adjust == only)
            }
        }
        await pictureIfAsked("presence-lows")
        editor.presenceTab = .all; await settle()
        for wheel in Wheel.allCases {
            guard let disc = disc(wheel) else { check("wheel \(wheel.rawValue) is there", false); continue }
            disc.scrollToVisible(disc.bounds); await settle()
            let old = editor.adjust
            await drag([0, 15, 30, 45].map { disc.place(120, $0) })
            let new = editor.adjust
            press("z", .command); await settle()
            let back = editor.adjust == old
            press("Z", [.command, .shift]); await settle()
            check("wheel \(wheel.rawValue): hue \(new[wheel.hue]), strength \(new[wheel.strength]), one undo brings it back",
                  abs(new[wheel.hue] - 120) < 4 && abs(new[wheel.strength] - 45) < 3 && back && editor.adjust == new)
        }
        _ = await ready()
        await pictureIfAsked("adjust-everything")

        // undo while the mouse is down, and another photo while the mouse is down
        if let track = track("Exposure") {
            track.scrollToVisible(track.bounds); await settle()
            let old = editor.adjust, y = track.place(of: 0).y
            func at(_ value: Float) -> NSPoint { NSPoint(x: track.place(of: value).x, y: y) }
            mouse(.leftMouseDown, at(track.value)); await settle()
            mouse(.leftMouseDragged, at(-1)); await settle()
            press("z", .command); await settle()
            let undone = editor.adjust == old
            mouse(.leftMouseDragged, at(-2)); await settle(); mouse(.leftMouseUp, at(-2)); await settle()
            let moved = editor.adjust != old
            press("z", .command); await settle()
            check("undo during a drag, and the rest of the drag is a step of its own", undone && moved && editor.adjust == old)
            mouse(.leftMouseDown, at(track.value)); await settle()
            arrow(NSRightArrowFunctionKey); await settle()
            for k in 0..<40 { mouse(.leftMouseDragged, at(-1 - Float(k % 5) / 5)); await pause(0.03) }
            _ = await ready(); await settle()
            for k in 0..<5 { mouse(.leftMouseDragged, at(-1 - Float(k % 5) / 5)); await pause(0.03) }
            mouse(.leftMouseUp, at(-1)); await settle()
            let untouched = editor.adjust == editor.opened?.start
            arrow(NSLeftArrowFunctionKey); _ = await wait(20) { editor.opened?.id == photo.id }; _ = await ready()
            check("the next photo is not changed by a drag that began on this one", untouched && editor.adjust == old)
        }

        // finer with Shift, typing, a double-click on the name
        if let track = track("Vibrance") {
            track.scrollToVisible(track.bounds); await settle()
            let old = track.value, at = track.place(of: old)
            await drag((0...10).map { NSPoint(x: at.x + Double($0) * 4, y: at.y) }, [.shift])
            let fine = track.value - old, middle = track.place(of: track.value)
            await drag((0...10).map { NSPoint(x: middle.x + Double($0) * 4, y: middle.y) })
            check("Shift moves a slider in smaller steps: \(fine) instead of \(track.value - old - fine)", fine > 0 && fine < (track.value - old - fine) / 2.5)
        }
        if let field = all(NumberField.Field.self).first(where: { $0.accessibilityLabel() == "Exposure" }) {
            field.scrollToVisible(field.bounds); await settle()
            window.makeFirstResponder(field); await pause(0.05)
            await type("-0,75"); press("\r"); await settle()
            check("a typed number: \(editor.adjust[TT_EXPOSURE]), and the keys are back with the photos",
                  editor.adjust[TT_EXPOSURE] == -0.75 && window.firstResponder === grid && field.stringValue == "-0.75 stops")
            window.makeFirstResponder(field); await pause(0.05)
            await type("3"); press("\u{1b}", code: 53); await settle()
            check("Esc keeps the old number", editor.adjust[TT_EXPOSURE] == -0.75 && window.firstResponder === grid)
            window.makeFirstResponder(field); await pause(0.05)
            await type("99"); press("\r"); await settle()
            check("too much is limited: \(editor.adjust[TT_EXPOSURE])", editor.adjust[TT_EXPOSURE] == 4)
            press("z", .command); await settle()
        } else { check("number fields are there", false) }
        if let track = track("Exposure") {
            // the name is above the track, at its left end
            let place = track.convert(NSPoint(x: 12, y: track.isFlipped ? -9 : track.bounds.height + 9), to: nil)
            for clicks in 1...2 { mouse(.leftMouseDown, place, clicks: clicks); mouse(.leftMouseUp, place, clicks: clicks) }
            await pause(0.4)
            check("a double-click on the name sets it back: \(editor.adjust[TT_EXPOSURE])", editor.adjust[TT_EXPOSURE] == 0)
        }

        // panels, with something changed in each of them
        let plain = editor.adjust
        await pickColor(CGPoint(x: 0.5, y: 0.3))
        editor.change {
            $0[Curve.rgb.raw] = [Curve.Point(0, 0), Curve.Point(0.5, 0.4), Curve.Point(1, 1)]
            $0[Curve.hueLum.raw] = [Curve.Point(0.2, -0.3), Curve.Point(0.6, -0.3)]
            $0[point: 0].light = -60
            $0[point: 0].range = 100
            $0[TT_STRAIGHTEN] = 5
        }
        await settle()
        for panel in Editor.Panel.allCases {
            let old = editor.adjust
            _ = await ready(5)
            let with = await brightnessOfColors()
            editor.turn(panel, on: false); await settle(); _ = await ready(5)
            let without = await brightnessOfColors(), kept = panel.controls.allSatisfy { editor.adjust[$0] == old[$0] }
            editor.turn(panel, on: true); await settle(); _ = await ready(5)
            let again = await brightnessOfColors()
            let change = (with - without) / with, back = (with - again) / with
            let most = max(abs(change.x), abs(change.y), abs(change.z)) * 100, left = max(abs(back.x), abs(back.y), abs(back.z)) * 100
            check("\(panel.rawValue) off and on: changes a color by \(text(most, 1)) %, then \(text(left, 2)) % are left, the numbers stay",
                  kept && left < 0.1 && editor.adjust == old && most > 1)
            editor.reset(panel); await settle()
            check("\(panel.rawValue): Reset leaves nothing changed", !editor.isChanged(panel))
            press("z", .command); await settle()
            check("  and undo brings it all back", editor.adjust == old)
        }
        editor.change { $0 = plain }
        await settle()

        // black and white, which has the same step in the engine as white balance
        let colored = editor.adjust
        editor.setGray(true); await settle(); _ = await ready(8)
        check("black and white is gray everywhere", await isGray())
        editor.set(TT_GRAY_TONE, to: Float(TT_AGX.rawValue))
        if let track = track("Red") { await drag(track, to: 60) } else { check("slider Red is there", false) }
        if let track = track("Blue") { await drag(track, to: -40) }
        if let track = track("Contrast") { await drag(track, to: -20) }
        if let track = track("Temperature") { await drag(track, to: 7000) }
        _ = await ready(8)
        check("still gray with the sliders and another white balance", await isGray())
        await pictureIfAsked("adjust-gray")
        let gray = editor.adjust
        editor.setGray(false); await settle(); _ = await ready(8)
        var expected = colored
        for control in [TT_GRAY_TONE, TT_GRAY_CONTRAST, TT_GRAY_RED, TT_GRAY_GREEN, TT_GRAY_BLUE, TT_TEMPERATURE, TT_WHITE_CHOSEN] { expected[control] = gray[control] }
        let stillGray = await isGray()
        check("back in color everything is as it was, with the new white balance", editor.adjust == expected && !stillGray)
        editor.setGray(true); await settle()
        check("black and white has kept its own settings, tone mapping too", editor.adjust == gray && editor.adjust[TT_GRAY_TONE] == Float(TT_AGX.rawValue))
        press("z", .command); await settle()

        // white balance
        editor.useAsShot(); await settle()
        let asShot = editor.adjust
        check("As shot: \(asShot[TT_TEMPERATURE]) K, tint \(asShot[TT_TINT])", editor.light == "As shot" && asShot[TT_TEMPERATURE] == start0[TT_TEMPERATURE])
        for light in Editor.lights {
            editor.use(light); await settle()
            if editor.light != light.name { check("light source \(light.name)", false) }
        }
        check("each light source shows its own name", true)
        editor.findWhite()
        let guessed = await wait(8) { editor.light != "Flash" }
        check("Auto: \(editor.adjust[TT_TEMPERATURE]) K, tint \(editor.adjust[TT_TINT])", guessed)
        editor.pick(.white); await settle()
        check("picking a neutral tells what to do", editor.notice != nil && view.onPick != nil)
        if let place = view.point(of: CGPoint(x: 0.5, y: 0.6)) {
            let old = editor.adjust, at = view.convert(place, to: nil)
            mouse(.leftMouseDown, at); mouse(.leftMouseUp, at)
            _ = await wait(8) { editor.adjust != old || editor.notice?.hasPrefix("This place") ?? false }
            say("  picked: \(editor.adjust != old ? "\(editor.adjust[TT_TEMPERATURE]) K, tint \(editor.adjust[TT_TINT])" : editor.notice ?? "nothing")")
        }
        editor.stopPicking()

        // the view
        _ = await ready(8)
        let edited = await brightness()
        press("o"); await settle()
        _ = await wait(8) { view.picture?.info.original ?? false && view.isSharp }
        let original = await brightness()
        press("o"); await settle()
        _ = await wait(8) { !(view.picture?.info.original ?? true) && view.isSharp }
        let after = await brightness()
        check("Show original and back: \(text(edited, 4)), \(text(original, 4)), \(text(after, 4))", abs(after - edited) < 0.002 && abs(original - edited) > 0.002)
        let place = view.convert(NSPoint(x: view.bounds.width * 0.3, y: view.bounds.height * 0.4), to: nil)
        let under = view.place(at: view.convert(place, from: nil))
        var time = CACurrentMediaTime()
        mouse(.leftMouseDown, place); mouse(.leftMouseUp, place); await settle()
        let isZoomed = await ready(8), still = view.place(at: view.convert(place, from: nil))
        check("a click shows 100 % around the same place, sharp after \(text((CACurrentMediaTime() - time) * 1000)) ms",
              isZoomed && !editor.isFit && under != nil && still != nil && hypot(under!.x - still!.x, under!.y - still!.y) < 0.12)
        await pictureIfAsked("adjust-100")
        let center = view.center!
        time = CACurrentMediaTime()
        view.scrollWheel(with: Self.scroll(-120, -80)); await settle()
        let isMoved = await ready(8) && view.center != center
        check("scrolling moves it, sharp after \(text((CACurrentMediaTime() - time) * 1000)) ms", isMoved)
        press("z"); await settle()
        let isBack = await ready(8)
        check("Z goes back to the whole photo", editor.isFit && isBack)

        // HDR
        say("  this screen can show \(text(editor.brightest, 1)) times white")
        editor.change { $0[TT_HDR] = 1 }; await settle()
        let isHDR = await ready(8)
        check("HDR is on for this photo", view.usesHDR && isHDR)
        await pause(1.2)
        say("  brightest now \(text(Double(view.picture?.info.headroom ?? 1), 2)), scopes end at \(text(editor.scopes.scale.top)) times white, white at \(text(editor.scopes.scale.white, 3))")
        await pictureIfAsked("adjust-hdr")

        // scopes: one or two
        for kind in Scopes.Kind.allCases {
            if !editor.scopes.shown.contains(kind) { editor.scopes.toggle(kind) }
            let isThere = await wait(5) { editor.scopes.latest[kind] != nil }
            check("\(kind.rawValue) shows, \(editor.scopes.shown.count) at a time", isThere && editor.scopes.shown.contains(kind) && editor.scopes.shown.count <= 2)
            await pictureIfAsked("scope-\(kind.rawValue.lowercased())")
        }
        for kind in editor.scopes.shown { editor.scopes.toggle(kind) }
        check("one stays on", editor.scopes.shown.count == 1)

        // all of them in a window of their own
        let one = editor.scopes.shown, kinds = editor.scopes.kinds
        var apart: NSWindow? { NSApp.windows.first { $0.title == "Scopes" && $0.isVisible } }
        editor.scopes.clear()
        editor.scopes.setApart(true)
        let areThere = await wait(5) { apart != nil && Scopes.Kind.allCases.allSatisfy { self.editor.scopes.latest[$0] != nil } }
        check("a window with all four scopes opens", areThere)
        check("the keys stay with the photo", apart?.isKeyWindow != true)
        await pictureIfAsked("scopes-window", of: apart)
        await pictureIfAsked("scopes-sidebar")
        apart?.performClose(nil)
        let areBack = await wait(5) { apart == nil && !self.editor.scopes.isApart }
        check("closing it brings back the ones that were on", areBack && editor.scopes.shown == one && editor.scopes.kinds == kinds)

        // the other photos
        let next = library.photo(at: 3), mine = editor.adjust
        arrow(NSRightArrowFunctionKey); await settle()
        let isNext = await ready()
        check("the next photo starts with nothing changed", library.current?.id == next.id && isNext && !(Editor.Panel.allCases.contains { editor.isChanged($0) }))
        check("SDR there, because HDR belongs to a photo", !view.usesHDR)
        if let place = library.strip.box(of: photo.id) {
            let at = library.strip.convert(NSPoint(x: place.midX, y: place.midY), to: nil)
            mouse(.leftMouseDown, at); mouse(.leftMouseUp, at); await settle()
        }
        let isAgain = await ready()
        check("a click in the row goes back, and all is as it was", library.current?.id == photo.id && isAgain && editor.adjust == mine && view.usesHDR)
        editor.change { $0[TT_HDR] = 0 }

        // in Culling
        let bright = library.thumbnails[photo.id].flatMap(Self.mean)
        editor.change { $0[TT_LIGHT] = 1; $0[TT_EXPOSURE] = 3 }
        let renewed = await wait(8) { library.thumbnails[photo.id].flatMap(Self.mean).map { $0 > (bright ?? 0) + 5 } ?? false }
        check("the thumbnail follows: \(bright.map { text($0) } ?? "none"), \(library.thumbnails[photo.id].flatMap(Self.mean).map { text($0) } ?? "none") of 255", renewed)
        check("and the row shows it", library.strip.image(of: photo.id) != nil)
        await go(.culling)
        check("the same photo is selected in Culling", library.current?.id == photo.id && library.selection == [photo.id])
        library.filter.edited = true; await settle()
        check("the filter Edited shows only edited photos: \(library.shown.count)", !library.shown.isEmpty && library.shown.allSatisfy { library.photos[$0].edited } && library.place(of: photo.id) != nil)
        library.show(.single)
        // with everything in use the engine needs several seconds for all of its pixels
        let asked = CACurrentMediaTime()
        let large = await wait(30) { all(PictureView.self).first { $0.photo?.id == photo.id }?.isSharp ?? false }
        check("Single shows the edited photo, sharp after \(text((CACurrentMediaTime() - asked) * 1000)) ms", large)
        await pictureIfAsked("single-edited")
        library.show(.grid)
        library.filter.edited = false; await settle()
        check("Not edited leaves it out", library.place(of: photo.id) == nil && library.shown.allSatisfy { !library.photos[$0].edited })
        library.filter.edited = nil; await settle()

        // steps over tabs: a mark, then an edit
        library.select(next.id); press("4"); await settle()
        library.select(photo.id)
        await go(.adjust); _ = await ready()
        let exposed = editor.adjust
        editor.set(TT_EXPOSURE, to: -1); await settle()
        await go(.culling)
        library.select(next.id); await settle()
        press("z", .command)
        check("undo from Culling goes to the edited photo in Adjust", await wait(20) { library.tab == .adjust && library.current?.id == photo.id && editor.opened?.id == photo.id && editor.adjust == exposed })
        press("z", .command); await settle()
        check("the step before it was a mark in Culling", library.tab == .culling && library.photos.first { $0.id == next.id }?.marks.stars == next.marks.stars)
        press("Z", [.command, .shift]); await settle()
        press("Z", [.command, .shift])
        check("redo does both again", await wait(20) { library.tab == .adjust && editor.opened?.id == photo.id && editor.adjust[TT_EXPOSURE] == -1 })
        press("z", .command); await settle()

        // back to nothing
        editor.change { $0 = start0 }; await settle()
        check("with everything reset the photo is not Edited", await wait(5) { library.photos.first { $0.id == photo.id }?.edited == false })
        press("z", .command); await settle()
        check("and with undo it is again", await wait(5) { library.photos.first { $0.id == photo.id }?.edited == true })
        await go(.culling)
        press("z", .command)
        _ = await wait(20) { editor.opened != nil && !editor.isWaiting }
        await go(.culling)
        library.select(next.id); press("0"); await settle()
        check("no mark was changed by all this", marks() == before || next.marks.stars != 0)
    }

    /// How much of the view is painted as too bright and too dark.
    private func painted() async -> (bright: Double, dark: Double) {
        guard let image = await drawnPhoto(), let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return (-1, -1) }
        let count = image.width * image.height
        return bytes.withMemoryRebound(to: Float16.self, capacity: count * 4) { p in
            var found = [0, 0]
            for k in 0..<count {
                let pixel = SIMD3(Float(p[4 * k]), Float(p[4 * k + 1]), Float(p[4 * k + 2]))
                for (n, mark) in PhotoView.marks.enumerated() {
                    let off = pixel - SIMD3(mark.x, mark.y, mark.z)
                    if max(abs(off.x), abs(off.y), abs(off.z)) < 1e-3 { found[n] += 1 }
                }
            }
            return (Double(found[0]) / Double(count), Double(found[1]) / Double(count))
        }
    }

    /// Show clipping in Adjust and Edit: what is painted is what the picture says, and dragging stays as fast.
    func clipping() async {
        await go(.adjust)
        guard await ready(), let start = editor.opened?.start, let view = editor.view else { return check("a photo is open for Show clipping", false) }
        let switched = editor.clipping
        switched.isShown = false
        for (name, exposure) in [("brighter", Float(3)), ("darker", -7)] {
            editor.change {
                $0 = start; $0[TT_EXPOSURE] = start[TT_EXPOSURE] + exposure
                // Smooth does not go down to black
                if exposure < 0 { $0[TT_TONE] = Float(TT_AGX.rawValue); $0[TT_CONTRAST] = 70; $0[TT_BLACKS] = -100 }
            }
            _ = await ready()
            let without = await painted()
            press("j"); await settle()
            let with = await painted(), known = view.picture!.clipped(), info = view.picture!.info
            let part = Double(info.width * info.height) / Double(view.size.width * view.size.height)
            check("\(name): J paints \(text(with.bright * 100, 2)) % as too bright and \(text(with.dark * 100, 2)) % as too dark, as the picture says; before \(text((without.bright + without.dark) * 100, 2)) %",
                  switched.isShown && abs(with.bright - known.bright * part) < 0.002 && abs(with.dark - known.dark * part) < 0.002
                  && (exposure > 0 ? with.bright : with.dark) > 0.001 && without.bright + without.dark < 0.001)
            await pictureIfAsked("clipping-\(name)")
            press("z"); await settle(); _ = await ready()
            let close = await painted()
            check("\(name): also at 100 %: \(text(close.bright * 100, 2)) % and \(text(close.dark * 100, 2)) %", close.bright >= 0)
            press("z"); await settle(); _ = await ready()
            press("j"); await settle()
            let after = await painted()
            check("\(name): J again, and it is gone", !switched.isShown && after.bright + after.dark < 0.001)
        }
        editor.change { $0 = start; $0[TT_EXPOSURE] = start[TT_EXPOSURE] + 3 }
        _ = await ready()
        switched.isShown = true
        await go(.edit); _ = await ready()
        let inEdit = await painted()
        check("in Edit, too: \(text(inEdit.bright * 100, 2)) %", inEdit.bright > 0.001)
        await pictureIfAsked("clipping-edit")
        await go(.adjust); _ = await ready()
        editor.setCropping(true); await settle(); _ = await ready()
        let cropping = await painted()
        check("and while cropping: \(text(cropping.bright * 100, 2)) %", cropping.bright > 0.001)
        editor.setCropping(false); await settle(); _ = await ready()
        await openEverything()
        // the switch and the lines of text also fit into the smallest window
        let old = window.frame
        window.setContentSize(window.contentMinSize); await pause(0.5); _ = await ready()
        for (tone, name) in [(TT_SMOOTH, "smooth"), (TT_FILMIC, "filmic"), (TT_AGX, "agx")] {
            editor.set(TT_TONE, to: Float(tone.rawValue)); _ = await ready()
            if let track = track("Contrast") { track.scrollToVisible(track.bounds.insetBy(dx: 0, dy: -120)); await pause(0.2) }
            await pictureIfAsked("clipping-small-\(name)")
        }
        await go(.culling); library.show(.single); await settle()
        await pictureIfAsked("clipping-small-culling")
        let first = library.photo(at: 0).id
        library.show(.grid); library.extend(to: library.photo(at: 3).id); library.show(.single); await settle()
        await pictureIfAsked("clipping-small-selected")
        library.show(.compare); await settle()
        await pictureIfAsked("clipping-small-compare")
        library.show(.single); library.select(first)
        window.setFrame(old, display: true); await pause(0.3)
        await go(.adjust); _ = await ready()
        for isOn in [false, true, false, true] {
            switched.isShown = isOn; await pause(0.3)
            say("  with the marks \(isOn ? "on" : "off"):")
            fast(await measure("Exposure", TT_EXPOSURE, around: 1.2, by: 1))
        }
        switched.isShown = false
        editor.change { $0 = start }
        _ = await ready()
    }

    func isGray() async -> Bool {
        guard let image = await drawnPhoto(), let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return false }
        return bytes.withMemoryRebound(to: Float16.self, capacity: image.width * image.height * 4) { p in
            stride(from: 0, to: image.width * image.height, by: 101).allSatisfy { k in
                let c = (0..<3).map { Float(p[4 * k + $0]) }
                return c.max()! - c.min()! < 0.004 + 0.01 * c.max()!
            }
        }
    }

    private static func scroll(_ x: Double, _ y: Double) -> NSEvent {
        let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0)!
        return NSEvent(cgEvent: cg)!
    }

    private static func mean(_ entry: Thumbnails.Picture) -> Double? {
        guard case .image(let image) = entry,
              let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        let p = context.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<256).reduce(0.0) { $0 + Double(p[4 * $1 + 1]) } / 256
    }

    /// Files that are no raw, too small, cut off or gone. The one that begins with
    /// "d-gone" is deleted, so this is only for a folder made for it.
    func odd() async {
        func open(_ name: String) async -> Bool {
            guard let photo = library.photos.first(where: { $0.name.hasPrefix(name) }) else { check("a photo \(name)", false); return false }
            library.select(photo.id); await settle()
            return await wait(25) { editor.opened?.id == photo.id && editor.view?.isSharp ?? false || editor.problem != nil } && editor.problem == nil
        }
        await go(.culling)
        await go(.adjust)
        editor.scopes.restore([.histogram, .waveform])
        await openEverything()
        for name in ["b-photo", "f-small"] {
            let isOpen = await open(name)
            if let start = editor.opened?.start { editor.change { $0 = start }; await settle(); _ = await ready() }
            check("\(name) opens as in the file", isOpen && editor.adjust[TT_TONE] == Float(TT_AS_IN_FILE.rawValue) && editor.opened?.isRaw == false)
            await pictureIfAsked("file-\(name)")
            let light = await brightness()
            if let track = track("Exposure") { await drag(track, to: 1) }
            _ = await ready(); let more = await brightness()
            check("  Exposure works: \(text(light, 4)), \(text(more, 4))", more > light * 1.3)
            editor.set(TT_TONE, to: Float(TT_SMOOTH.rawValue)); await settle(); _ = await ready()
            if let track = track("Contrast") { await drag(track, to: 50) }
            check("  with a tone mapping, Contrast works too", editor.adjust[TT_CONTRAST] == 50 && (editor.adjust[TT_TONE] == 1))
            if let track = track("Temperature") { await drag(track, to: 4500) }
            _ = await ready()
            await pictureIfAsked("file-\(name)-changed")
            editor.setGray(true); await settle(); _ = await ready()
            check("  black and white", await isGray())
            editor.setGray(false); await settle()
            editor.toggleZoom(); await settle()
            let isSharp = await ready(8)
            check("  100 %", isSharp)
            await pictureIfAsked("file-\(name)-100")
            editor.fit()
        }
        let cut = await open("c-cut")
        say("  a raw file whose end is missing: " + (cut ? "opens" : editor.problem ?? "nothing happens"))
        await pictureIfAsked("file-cut")
        if let gone = library.photos.first(where: { $0.name.hasPrefix("d-gone") }), gone.path.contains("/test-tmp/") {
            try? FileManager.default.removeItem(atPath: gone.path)
            let isOpen = await open("d-gone")
            check("a file that is gone says so: \(editor.problem ?? "no")", !isOpen && editor.problem != nil)
            await pictureIfAsked("file-gone")
        }
        let good = await open("e-last")
        check("and the next one opens as always", good && editor.problem == nil)
        // the smallest window
        let old = window.frame
        window.setContentSize(window.contentMinSize); await pause(0.5); _ = await ready()
        say("  smallest window: \(Int(window.frame.width)) x \(Int(window.frame.height))")
        await pictureIfAsked("adjust-small")
        window.setFrame(old, display: true); await pause(0.3)
        await go(.culling)
    }

    // MARK: speed

    /// From the mouse event to the time the screen shows it.
    func latency(_ act: () async -> Void) async -> (times: [Double], scopes: [Double], missing: Int) {
        var waiting: [(change: UInt64, start: Double)] = [], times: [Double] = []
        var forScopes: [(change: UInt64, start: Double)] = [], scopes: [Double] = []
        editor.onChange = { change in
            guard let event = NSApp.currentEvent, event.type == .leftMouseDragged || event.type == .leftMouseDown else { return }
            waiting.append((change, event.timestamp))
            forScopes.append((change, event.timestamp))
        }
        editor.view?.onShown = { frame, time in
            guard time > 0 else { return }
            let change = frame.info.change
            self.rendering.append(frame.info.render_ms)
            self.modules.append(frame.info.modules_ms)
            self.showing.append((time - frame.info.began) * 1000 - frame.info.render_ms)
            self.queued += waiting.filter { $0.change <= change }.map { (frame.info.began - $0.start) * 1000 }
            times += waiting.filter { $0.change <= change }.map { (time - $0.start) * 1000 }
            waiting.removeAll { $0.change <= change }
        }
        editor.scopes.onShown = { change in
            let now = CACurrentMediaTime()
            scopes += forScopes.filter { $0.change <= change }.map { (now - $0.start) * 1000 }
            forScopes.removeAll { $0.change <= change }
        }
        rendering = []; holding = []; queued = []; showing = []; modules = []
        await act()
        _ = await wait(3) { waiting.isEmpty && forScopes.isEmpty }
        editor.onChange = nil
        editor.view?.onShown = nil
        editor.scopes.onShown = nil
        return (times, scopes, waiting.count)
    }

    func adjustSpeed() async {
        library.filter = Filter()
        await go(.adjust)
        guard await ready() else { return check("a photo is open", false) }
        await openEverything()
        let start = editor.opened!.start
        editor.scopes.restore([.histogram, .waveform])
        for isHeavy in [false, true] {
            editor.change {
                $0 = start
                if isHeavy {
                    for (_, control, to) in Self.sliders { $0[control] = to }
                    $0[TT_WHITE_CHOSEN] = 1
                    for (k, wheel) in Wheel.allCases.enumerated() { $0[wheel.hue] = Float(k) * 80; $0[wheel.strength] = 30 }
                }
            }
            _ = await ready()
            say(isHeavy ? "\neverything in use:" : "\nonly the slider in use:")
            var every: [Double] = [], everyScope: [Double] = []
            for (name, control, _) in Self.sliders {
                guard let track = track(name) else { check("slider \(name) is there", false); continue }
                track.scrollToVisible(track.bounds); await pause(0.1)
                editor.focus(control); await pause(0.25)
                let from = track.place(of: track.value).x, range = Adjust.range(control)
                let low = track.place(of: range.lowerBound).x, high = track.place(of: range.upperBound).x, y = track.place(of: track.value).y
                let width = (high - low) * 0.3, way = from + width > high ? -1.0 : 1.0
                let places = (0...60).map { k in NSPoint(x: from + way * width * abs(sin(Double(k) / 60 * 2 * .pi)), y: y) }
                let (times, scopes, missing) = await latency { await drag(places, every: 0.016) }
                every += times; everyScope += scopes
                say("  \(name): \(spread(times)); scopes \(spread(scopes))" + (missing > 0 ? ", \(missing) not shown" : ""))
                press("z", .command); await pause(0.1)
                _ = await ready(5)
            }
            if let disc = disc(.mids) {
                disc.scrollToVisible(disc.bounds); await pause(0.35)
                let places = (0...60).map { k in disc.place(Float(k) * 6, 50) }
                let (times, scopes, _) = await latency { await drag(places, every: 0.016) }
                every += times; everyScope += scopes
                say("  wheel Mids: \(spread(times)); scopes \(spread(scopes))")
                press("z", .command); await pause(0.1); _ = await ready(5)
            }
            say("  all: \(spread(every)); scopes \(spread(everyScope))")
            check("slider to screen under 100 ms for \(every.filter { $0 < 100 }.count) of \(every.count) changes", Double(every.filter { $0 < 100 }.count) > Double(every.count) * 0.98)
        }
        // black and white, and at 100 %
        editor.setGray(true); _ = await ready(8)
        if let track = track("Green") {
            track.scrollToVisible(track.bounds); await pause(0.1)
            editor.focus(TT_GRAY_GREEN); await pause(0.25) // as the mouse would
            let y = track.place(of: 0).y
            let (times, _, _) = await latency { await drag((0...60).map { NSPoint(x: track.place(of: 60 * sin(Float($0) / 10)).x, y: y) }) }
            say("  black and white, Green: \(spread(times))")
            press("z", .command); await settle()
        }
        editor.setGray(false); _ = await ready(8)
        editor.toggleZoom(); _ = await ready(8)
        if let track = track("Exposure") {
            track.scrollToVisible(track.bounds); await pause(0.1)
            editor.focus(TT_EXPOSURE); await pause(0.25) // as the mouse would
            let y = track.place(of: 0).y
            let (times, scopes, _) = await latency { await drag((0...60).map { NSPoint(x: track.place(of: 1.2 + sin(Float($0) / 10)).x, y: y) }) }
            say("  Exposure at 100 %: \(spread(times)); scopes \(spread(scopes))")
        }
        editor.fit()
        editor.change { $0 = start }
        _ = await ready()
    }

    // MARK: looking at it

    /// Every slider at its ends, side by side, for photos whose names begin like this.
    func looks(_ names: String) async {
        let edges = (options["--edges"] ?? "").split(separator: ",").map { place in
            let p = place.split(separator: "/").compactMap { Double($0) }
            return CGPoint(x: p[0], y: p[1])
        }
        await go(.adjust)
        editor.scopes.restore([.histogram, .waveform])
        for name in names.split(separator: ",") {
            guard let photo = library.photos.first(where: { $0.name.hasPrefix(name) }) else { check("a photo \(name)", false); continue }
            library.select(photo.id); await settle()
            guard await ready() else { check("\(photo.name) opens", false); continue }
            let start = editor.opened!.start
            func shot(_ change: (inout Adjust) -> Void) async -> CGImage? {
                editor.change { $0 = start; change(&$0) }
                await settle(); _ = await ready(10)
                return await cropped()
            }
            var sheets: [(String, [(String, CGImage?)])] = []
            var row: [(String, CGImage?)] = []
            if edges.isEmpty {
            row = [("Smooth", await shot { _ in })]
            for (name, tone) in [("Filmic", TT_FILMIC), ("AgX", TT_AGX)] { row.append((name, await shot { $0[TT_TONE] = Float(tone.rawValue) })) }
            sheets.append(("tone", row))
            for (name, control, _) in Self.sliders.prefix(8) where control != TT_TEMPERATURE {
                let far: Float = control == TT_EXPOSURE ? 2 : 100
                var row: [(String, CGImage?)] = []
                for value in [-far, -far / 2, 0, far / 2, far] { row.append(("\(name) \(value)", await shot { $0[control] = value; if control == TT_TINT { $0[TT_WHITE_CHOSEN] = 1 } })) }
                sheets.append((name.lowercased(), row))
            }
            row = []
            for value in [2800, 4000, 5500, 7500, 11000] as [Float] { row.append(("\(value) K", await shot { $0[TT_TEMPERATURE] = value; $0[TT_WHITE_CHOSEN] = 1 })) }
            sheets.append(("temperature", row))
            for control in [(TT_VIBRANCE, "vibrance"), (TT_SATURATION, "saturation")] {
                row = []
                for value in [-100, -50, 0, 50, 100] as [Float] { row.append(("\(control.1) \(value)", await shot { $0[control.0] = value })) }
                sheets.append((control.1, row))
            }
            for wheel in Wheel.allCases {
                row = []
                for hue in [30, 260] as [Float] { row.append(("\(wheel.rawValue) \(hue)°", await shot { $0[wheel.hue] = hue; $0[wheel.strength] = 60 })) }
                row.append(("nothing", await shot { _ in }))
                for value in [-60, 60] as [Float] { row.append(("\(wheel.rawValue) brightness \(value)", await shot { $0[wheel.brightness] = value })) }
                sheets.append(("wheel-" + wheel.rawValue.lowercased(), row))
            }
            row = [("black and white", await shot { $0[TT_BLACK_AND_WHITE] = 1; $0[TT_GRAY_TONE] = $0[TT_TONE] })]
            for (name, control) in [("red", TT_GRAY_RED), ("green", TT_GRAY_GREEN), ("blue", TT_GRAY_BLUE)] {
                for value in [-100, 100] as [Float] { row.append(("\(name) \(value)", await shot { $0[TT_BLACK_AND_WHITE] = 1; $0[TT_GRAY_TONE] = $0[TT_TONE]; $0[control] = value })) }
            }
            sheets.append(("gray", row))
            }
            row = []
            for (name, h, s, w, b) in [("nothing", 0, 0, 0, 0), ("H−100 S+100", -100, 100, 0, 0), ("H−100 S+100 W+100 B−100", -100, 100, 100, -100),
                                       ("H+100 S−100", 100, -100, 0, 0), ("all −100", -100, -100, -100, -100), ("all +100", 100, 100, 100, 100)] as [(String, Float, Float, Float, Float)] {
                row.append((name, await shot { $0[TT_HIGHLIGHTS] = h; $0[TT_SHADOWS] = s; $0[TT_WHITES] = w; $0[TT_BLACKS] = b }))
            }
            sheets.append(("extremes", row))
            // halos would be at strong edges, at 100 %
            for (k, place) in edges.enumerated() {
                editor.change { $0 = start }
                editor.view?.look(at: place)
                row = []
                for (name, h, s, w, b) in [("nothing", 0, 0, 0, 0), ("H−100 S+100", -100, 100, 0, 0), ("H+100 S−100", 100, -100, 0, 0),
                                           ("H−100 S+100 W−100 B+100", -100, 100, -100, 100)] as [(String, Float, Float, Float, Float)] {
                    editor.change { $0 = start; $0[TT_HIGHLIGHTS] = h; $0[TT_SHADOWS] = s; $0[TT_WHITES] = w; $0[TT_BLACKS] = b }
                    await settle(); _ = await ready(10)
                    let all = await drawnPhoto()
                    row.append((name, all?.cropping(to: CGRect(x: all!.width / 2 - 640, y: all!.height / 2 - 400, width: 1280, height: 800))))
                }
                sheet("\(name)-edges-\(k)", row)
                editor.fit()
            }
            if !edges.isEmpty { continue }
            editor.change { $0 = start }
            for (file, row) in sheets { sheet("\(name)-\(file)", row) }
            say("looked at \(photo.name)")
        }
    }

    /// The photo without what is around it, smaller.
    func cropped() async -> CGImage? {
        guard let image = await drawnPhoto(), let view = editor.view, let a = view.point(of: .zero), let b = view.point(of: CGPoint(x: 1, y: 1)) else { return nil }
        let scale = window.backingScaleFactor
        return image.cropping(to: CGRect(x: a.x * scale, y: a.y * scale, width: (b.x - a.x) * scale, height: (b.y - a.y) * scale).integral)
    }

    func sheet(_ name: String, _ pictures: [(String, CGImage?)]) {
        guard let first = pictures.first?.1 else { return }
        let columns = pictures.count > 4 ? 3 : pictures.count == 4 ? 2 : pictures.count, rows = (pictures.count + columns - 1) / columns
        let w = 640, h = w * first.height / first.width, line = 22
        guard let context = CGContext(data: nil, width: columns * (w + 6), height: rows * (h + line), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        context.setFillColor(Look.window.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (k, (title, image)) in pictures.enumerated() {
            let x = (k % columns) * (w + 6), y = (rows - 1 - k / columns) * (h + line)
            if let image { context.draw(image, in: CGRect(x: x, y: y, width: w, height: h)) }
            (title as NSString).draw(at: NSPoint(x: x + 4, y: y + h + 3), withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Look.text])
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage(), let file = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out + "/look-\(name).jpg") as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        CGImageDestinationFinalize(file)
    }

    // MARK: many photos, restarts

    func many(_ count: Int) async {
        library.filter = Filter()
        await go(.culling)
        library.select(library.photo(at: 0).id)
        await go(.adjust)
        editor.scopes.restore([.histogram, .waveform])
        await openEverything()
        say("before: \(memory())")
        var opening: [Double] = []
        for k in 0..<min(count, library.shown.count) {
            let start = CACurrentMediaTime()
            if k > 0 { arrow(NSRightArrowFunctionKey); await pause(0.03) }
            guard await ready() else { check("photo \(k + 1) opens", false); continue }
            opening.append((CACurrentMediaTime() - start) * 1000)
            for name in ["Exposure", "Shadows", "Vibrance"] {
                if let track = track(name) { await drag(track, to: name == "Exposure" ? Float(k % 5) * 0.4 - 0.8 : Float(k % 7) * 12 - 30, steps: 6) }
            }
            // and the heavier ones in turn
            let heavy = ["Clarity", "Dehaze", "Noise reduction", "Sharpening", "Grain: amount"][k % 5]
            if let track = track(heavy) { await drag(track, to: Float(20 + k % 6 * 10), steps: 6) }
            if k % 4 == 1, let film = editor.films.dropFirst(k % max(editor.films.count, 1)).first { editor.useFilm(film) }
            if k % 2 == 0 { await someCurves(k) }
            if k % 5 == 2 { press("z"); _ = await ready(8); press("z") }
            if (k + 1) % 10 == 0 { say("  after \(k + 1) photos: \(memory())") }
        }
        say("from one photo to the next, until sharp: \(spread(opening))")
        await pause(2)
        say("after a pause: \(memory())")
        await go(.culling)
        await pause(24)
        say("half a minute after going back to Culling: \(memory())")
        check("all of them are Edited", library.photos.filter(\.edited).count >= min(count, library.shown.count))
    }

    /// Every edited photo's numbers, in a file for after the restart.
    func writeEdits() async {
        await go(.adjust)
        var lines: [String] = []
        for photo in library.photos where photo.edited {
            library.select(photo.id); await settle()
            guard await ready() else { continue }
            lines.append(line())
        }
        try? lines.joined(separator: "\n").write(toFile: out + "/edits.txt", atomically: true, encoding: .utf8)
        say("\(lines.count) edited photos written down")
    }

    /// All of a photo's adjustments, by the names that the library has for them.
    private func numbers(_ adjust: Adjust) -> [String: String] {
        var all = ["lut": adjust.lut, "film": adjust.film, "paper": adjust.paper, "lens": adjust.lens]
        for k in 0..<TT_CONTROLS.rawValue {
            if let name = tt_control_name(tt_control(k), nil, nil) { all[String(cString: name)] = "\(adjust[tt_control(k)])" }
        }
        for curve in Curve.allCases { all["\(curve.rawValue) curve"] = adjust[curve.raw].map { "\($0.x),\($0.y)" }.joined(separator: ";") }
        for k in 0..<Adjust.mostColors {
            let p = adjust[point: k]
            all["Color \(k + 1)"] = "\(p.state),\(p.hue),\(p.chroma),\(p.lightness),\(p.turn),\(p.saturation),\(p.light),\(p.range)"
        }
        return all
    }

    /// The current photo's id and name, and then its adjustments, with tabs between them.
    private func line() -> String {
        guard let photo = library.current else { return "" }
        return (["\(photo.id)", photo.name] + numbers(editor.adjust).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }).joined(separator: "\t")
    }

    /// The same from such a line. Up to version 229 it had only the photo's name, and the numbers without theirs. These
    /// can be told only if there are as many as today, as new ones came in between.
    private func numbers(in line: String) -> [String: String]? {
        if line.contains("\t") {
            let pairs = line.split(separator: "\t").dropFirst(2).map { $0.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init) }
            return Dictionary(pairs.map { ($0[0], $0.last ?? "") }) { $1 }
        }
        var rest = line.split(separator: " ", omittingEmptySubsequences: false).dropFirst().map(String.init), all: [String: String] = [:]
        let film = rest.popLast()?.dropFirst("film:".count).split(separator: "/", omittingEmptySubsequences: false).map(String.init) ?? []
        (all["film"], all["paper"]) = (film.first, film.last)
        let lut = rest.popLast().map { String($0.dropFirst("lut:".count)) }, now = editor.adjust.lut
        all["lut"] = now.replacingOccurrences(of: " ", with: "_") == lut ? now : lut
        for k in (0..<Adjust.mostColors).reversed() { all["Color \(k + 1)"] = rest.popLast() }
        for curve in Curve.allCases.reversed() { all["\(curve.rawValue) curve"] = rest.popLast() }
        guard rest.count == Int(TT_CONTROLS.rawValue) else { return nil }
        for (k, value) in rest.enumerated() {
            if let name = tt_control_name(tt_control(UInt32(k)), nil, nil) { all[String(cString: name)] = value }
        }
        return all
    }

    func afterRestart(_ file: String) async {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return check("the numbers from before", false) }
        await go(.adjust)
        var good = 0
        let lines = text.split(separator: "\n").map(String.init)
        for line in lines {
            let id = line.contains("\t") ? line.split(separator: "\t").first.flatMap { Int32($0) } : nil
            // versions of a photo have one name, so an old line can stand for any of them
            let photos = library.photos.filter { photo in id.map { $0 == photo.id } ?? line.hasPrefix(photo.name + " ") }
            var other = "it is not there"
            for photo in photos where !other.isEmpty {
                library.select(photo.id); await settle()
                _ = await ready()
                // what an earlier version did not know is as in a new photo
                guard let old = numbers(in: line) else { return check("the numbers from before are from a version that wrote no names", false) }
                let new = numbers(editor.adjust), start = numbers(editor.opened?.start ?? Adjust())
                other = Set(old.keys).union(new.keys).sorted().filter { new[$0] != old[$0] ?? start[$0] }
                    .map { "\($0) \(new[$0] ?? "unknown") instead of \(old[$0] ?? start[$0] ?? "")" }.joined(separator: ", ")
                if other.isEmpty, !photo.edited { other = "it is not Edited" }
            }
            if other.isEmpty { good += 1 } else { say("  other than before, \(id.map { "photo \($0)" } ?? "a photo"): \(other)") }
        }
        check("all \(lines.count) edited photos have their numbers from before", good == lines.count && good > 0 && library.photos.filter(\.edited).count == good)
        await go(.culling)
    }

    /// For the restart and the hard end: a few photos, the last one just now.
    func lastEdit() async {
        await go(.culling)
        library.filter = Filter()
        for k in 4..<7 {
            library.select(library.photo(at: k).id)
            await go(.adjust); _ = await ready()
            await openEverything()
            for (name, _, to) in [Self.sliders[k - 2], Self.sliders[k], Self.sliders[k + 13], Self.sliders[k + 18]] { if let track = track(name) { await drag(track, to: to) } }
            await someCurves(k)
            if k == 4, let film = editor.films.first(where: { !$0.isSlide }) {
                editor.useFilm(film); editor.usePaper(editor.papers.last); await settle()
                check("a film", editor.adjust.film == film.id && !editor.adjust.paper.isEmpty)
            }
            if k == 5, let file = writeLUT("Written before the restart") {
                editor.addLUT(file)
                check("a LUT", await wait(5) { !editor.adjust.lut.isEmpty })
            }
        }
        // and a version, which has the same name but numbers of its own
        let version = await made { press("d", .command) }.first
        check("a version of the last one", version != nil)
        _ = await wait(20) { editor.opened?.id == version?.id }; _ = await ready()
        if let track = track("Exposure") { await drag(track, to: -0.7) }
        await writeEdits()
        library.select(library.photo(at: 5).id); _ = await ready()
        if let track = track("Saturation") { await drag(track, to: 77) }
        if let graph = graph(.rgb) { await drag([graph.place(of: .init(0.3, 0.3)), graph.place(of: .init(0.3, 0.2))]) }
        await pause(0.25)
        // the last one is written down now, and stored by itself
        if let old = try? String(contentsOfFile: out + "/edits.txt", encoding: .utf8) {
            let id = "\(library.current?.id ?? 0)\t", new = old.split(separator: "\n").map { $0.hasPrefix(id) ? line() : String($0) }
            try? new.joined(separator: "\n").write(toFile: out + "/edits.txt", atomically: true, encoding: .utf8)
        }
    }
}
