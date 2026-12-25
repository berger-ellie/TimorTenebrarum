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

/// The panel Frame, with the handles on the photo.
extension SelfTest {
    var cropView: CropView { editor.crop! }

    /// A place on the handles' view, as the mouse sees it.
    func onPhoto(_ x: Double, _ y: Double) -> NSPoint { cropView.convert(NSPoint(x: x, y: y), to: nil) }
    func way(_ from: NSPoint, _ to: NSPoint, _ steps: Int = 12) -> [NSPoint] {
        (0...steps).map { NSPoint(x: from.x + (to.x - from.x) * Double($0) / Double(steps), y: from.y + (to.y - from.y) * Double($0) / Double(steps)) }
    }

    /// The colors at 7 x 7 places in what is kept of the photo, each over a small area.
    func kept() async -> [SIMD3<Double>] { await kept(moved: [.zero]).first ?? [] }

    /// The same, taken a little beside it.
    private func kept(moved: [CGPoint]) async -> [[SIMD3<Double>]] {
        guard let image = await drawnPhoto(), let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data), let box = cropView.box else { return [] }
        let scale = window.backingScaleFactor
        return bytes.withMemoryRebound(to: Float16.self, capacity: image.width * image.height * 4) { p in
            moved.map { by in (0..<49).map { k in
                let x = box.minX + box.width * (0.08 + 0.14 * Double(k % 7)) + by.x / scale
                let y = box.minY + box.height * (0.08 + 0.14 * Double(k / 7)) + by.y / scale
                let left = (x - box.width * 0.04) * scale, right = (x + box.width * 0.04) * scale
                let top = (y - box.height * 0.04) * scale, bottom = (y + box.height * 0.04) * scale
                var sum = SIMD3<Double>.zero, n = 0.0
                for row in Int(top)...Int(bottom) where row >= 0 && row < image.height {
                    let down = min(bottom, Double(row + 1)) - max(top, Double(row))
                    for column in Int(left)...Int(right) where column >= 0 && column < image.width {
                        // the pixels at the rim count as much as is inside
                        let share = down * (min(right, Double(column + 1)) - max(left, Double(column))), at = 4 * (row * image.width + column)
                        sum += share * SIMD3(Double(p[at]), Double(p[at + 1]), Double(p[at + 2])); n += share
                    }
                }
                return sum / max(n, 1e-6)
            } }
        }
    }

    /// In full size a turned photo is exactly the same. Rendered smaller, its crop begins on a whole pixel of the
    /// small picture, so that two of them may lie a little beside each other. This finds how far.
    private func turnedDifference(_ a: [SIMD3<Double>]) async -> (steps: Double, place: Double, by: CGPoint) {
        let ways = stride(from: -4.0, through: 4, by: 0.5), moved = ways.flatMap { y in ways.map { CGPoint(x: $0, y: y) } }
        let all = zip(moved, await kept(moved: moved)).map { (difference(a, $1), $0) }
        let best = all.min { $0.0 < $1.0 } ?? (999, .zero)
        return (best.0, all.first { $0.1 == .zero }?.0 ?? 999, best.1)
    }

    /// The largest difference, in steps of 256 as the eye sees them.
    func difference(_ a: [SIMD3<Double>], _ b: [SIMD3<Double>]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 999 }
        func seen(_ v: Double) -> Double { pow(min(max(v, 0), 1), 1 / 2.2) * 255 }
        return zip(a, b).map { p, q in max(abs(seen(p.x) - seen(q.x)), abs(seen(p.y) - seen(q.y)), abs(seen(p.z) - seen(q.z))) }.max()!
    }

    /// The same places after the photo was turned to the right.
    private func turned(_ a: [SIMD3<Double>]) -> [SIMD3<Double>] { a.count == 49 ? (0..<49).map { k in a[7 * (6 - k % 7) + k / 7] } : [] }

    func framing() async {
        library.filter = Filter()
        await go(.adjust)
        guard await ready() else { return check("a photo is open", false) }
        await openEverything()
        editor.openDetails = [.perspective, .lens]
        editor.openPanels = [.frame]
        let start = editor.opened!.start
        editor.change { $0 = start }
        await settle(); _ = await ready()
        await pictureIfAsked("frame")
        check("one box: the photo", editor.crop?.box != nil && editor.shape == .original && !editor.isCropping)
        let whole = editor.outline!, all = await kept()

        // the handles
        press("c"); await settle()
        let isWhole = await wait(8) { editor.view?.shown?.uncropped ?? false && editor.view?.isSharp ?? false }
        check("C shows the crop on the whole photo", editor.isCropping && isWhole)
        guard let first = cropView.box else { return check("the crop is there", false) }
        let around = [first.minX, first.minY, cropView.bounds.width - first.maxX, cropView.bounds.height - first.maxY]
        check("with room for its handles around it: \(around.map { text($0) }.joined(separator: ", ")) points", around.min()! >= PhotoView.margin - 1)
        check("the photo looks the same there", difference(all, await kept()) < 3)
        await pictureIfAsked("frame-crop")
        editor.use(.free); await settle()
        let corner = NSPoint(x: first.maxX, y: first.maxY), goal = NSPoint(x: first.minX + first.width * 0.7, y: first.minY + first.height * 0.6)
        await drag(way(onPhoto(corner.x, corner.y), onPhoto(goal.x, goal.y))); await settle()
        func near(_ a: NSRect?, _ b: NSRect) -> Bool {
            guard let a else { return false }
            return max(abs(a.minX - b.minX), abs(a.maxX - b.maxX), abs(a.minY - b.minY), abs(a.maxY - b.maxY)) < 1.5
        }
        var expected = NSRect(x: first.minX, y: first.minY, width: goal.x - first.minX, height: goal.y - first.minY)
        check("a corner goes with the mouse, the opposite one stays", near(cropView.box, expected))
        await drag(way(onPhoto(expected.midX, expected.midY), onPhoto(expected.midX + 40, expected.midY + 30))); await settle()
        expected = expected.offsetBy(dx: 40, dy: 30)
        check("the middle moves all of it", near(cropView.box, expected))
        await drag(way(onPhoto(expected.minX, expected.midY), onPhoto(expected.minX + 50, expected.midY + 9))); await settle()
        expected = NSRect(x: expected.minX + 50, y: expected.minY, width: expected.width - 50, height: expected.height)
        check("a side moves only itself", near(cropView.box, expected))
        await drag(way(onPhoto(expected.midX, expected.midY), onPhoto(expected.midX - 900, expected.midY - 900))); await settle()
        check("it stays in the photo", near(cropView.box, NSRect(x: first.minX, y: first.minY, width: expected.width, height: expected.height)))
        press("z", .command); await settle()
        check("one undo takes back one drag, and the crop still shows", near(cropView.box, expected) && editor.isCropping)
        _ = await ready()
        let before = await kept(), box = editor.outline!.box
        await pictureIfAsked("frame-crop-free")

        // and without what is around it
        press("\r"); await settle()
        let isCropped = await wait(8) { !(editor.view?.shown?.uncropped ?? true) && editor.view?.isSharp ?? false }
        check("Return shows the cropped photo: \(Int(box.width)) x \(Int(box.height))", !editor.isCropping && isCropped)
        let info = editor.view!.shown!
        check("the picture has the size that the panel tells", Int(info.full_width) == Int(box.width) && Int(info.full_height) == Int(box.height))
        var off = difference(before, await kept())
        check("and the same part of the photo: \(text(off, 1)) of 256 steps apart", off < 4)
        await pictureIfAsked("frame-cropped")

        // turning
        let upright = await kept(), size = editor.outline!.box.size
        editor.turn(TT_TURN_RIGHT); await settle(); _ = await ready()
        var pair = await turnedDifference(turned(upright))
        // a portrait is shown smaller, so that a few pixels less take part in each average
        check("Rotate right turns the same part: \(text(pair.steps, 1)) steps, \(text(pair.place, 1)) without moving it by \(pair.by.x), \(pair.by.y) pixels", pair.steps < 2 && max(abs(pair.by.x), abs(pair.by.y)) <= 3 && editor.outline!.box.size == CGSize(width: size.height, height: size.width))
        await pictureIfAsked("frame-turned")
        let right = await kept()
        for _ in 0..<2 { editor.turn(TT_TURN_RIGHT) }
        await settle(); _ = await ready()
        pair = await turnedDifference(right.reversed())
        check("the other way up: \(text(pair.steps, 1)) steps, \(text(pair.place, 1)) without moving it by \(pair.by.x), \(pair.by.y) pixels", pair.steps < 2 && max(abs(pair.by.x), abs(pair.by.y)) <= 3)
        for _ in 0..<2 { editor.turn(TT_TURN_LEFT) }
        editor.turn(TT_TURN_LEFT); await settle(); _ = await ready()
        check("Rotate left turns it back", difference(upright, await kept()) < 1)
        editor.turn(TT_FLIP_ACROSS); await settle(); _ = await ready()
        off = difference((0..<49).map { upright[7 * ($0 / 7) + 6 - $0 % 7] }, await kept())
        check("Flip horizontally: \(text(off, 1)) steps", off < 4)
        press("z", .command); await settle(); _ = await ready()

        // shapes
        editor.use(.fixed(1, 1)); await settle(); _ = await ready()
        guard let square = cropView.box else { return check("a square", false) }
        check("1:1 is a square, and the crop shows", abs(square.width - square.height) < 1.5 && editor.isCropping && editor.shape == .fixed(1, 1))
        await drag(way(onPhoto(square.maxX, square.midY), onPhoto(square.maxX - 60, square.midY))); await settle()
        check("a side keeps the shape", cropView.box.map { abs($0.width - $0.height) < 1.5 && abs($0.width - square.width + 60) < 2 } ?? false)
        editor.use(.fixed(3, 2)); await settle()
        editor.swapCrop(); await settle()
        check("swapped 3:2 is 2:3", editor.shape == .fixed(2, 3) && editor.outline.map { abs($0.box.width / $0.box.height - 2 / 3) < 0.002 } ?? false)
        editor.use(.custom(0, 0)); await settle()
        check("a custom shape begins with this one", editor.shape == .custom(2, 3))
        editor.use(.custom(2.39, 1)); await settle()
        check("2.39 to 1", editor.outline.map { abs($0.box.width / $0.box.height - 2.39) < 0.005 } ?? false)
        await pictureIfAsked("frame-custom")
        editor.use(.custom(1000, 1)); await settle()
        check("a width that is too long gives way", editor.shape == .custom(30, 1)
              && editor.outline.map { abs($0.box.width / $0.box.height - 30) < 0.3 } ?? false)
        editor.use(.custom(30, 0.1)); await settle()
        check("and so does a height", editor.shape == .custom(30, 1))
        editor.use(.custom(2.39, 1)); await settle()
        editor.uncrop(); await settle()
        check("the whole photo is still there", editor.outline == whole && editor.shape == .original)

        // straightening
        guard let track = track("Straighten") else { return check("slider Straighten is there", false) }
        track.scrollToVisible(track.bounds); await settle()
        let from = track.place(of: 0), to = track.place(of: 6)
        mouse(.leftMouseDown, from); await pause(0.02)
        for place in way(from, to).dropFirst() { mouse(.leftMouseDragged, place); await pause(0.03) }
        _ = await wait(3) { upToDate }; await pause(0.1)
        check("lines to compare with while it is dragged", editor.isStraightening)
        let inDrag = await kept()
        await pictureIfAsked("frame-straighten")
        mouse(.leftMouseUp, to); await pause(0.1)
        _ = await ready()
        check("Straighten: \(text(Double(editor.adjust[TT_STRAIGHTEN]), 1))°, and the lines are gone", abs(editor.adjust[TT_STRAIGHTEN] - 6) < 0.6 && !editor.isStraightening)
        let tilted = await kept()
        check("the photo shows in the drag as it does after it: \(text(difference(inDrag, tilted), 1)) steps", difference(inDrag, tilted) < 8)
        editor.setCropping(false); await settle(); _ = await ready()
        off = difference(tilted, await kept())
        check("straightened, it is the same with and without what is around it: \(text(off, 1)) steps", off < 4)
        check("no empty corners", editor.outline.map { $0.box.width < whole.box.width && $0.box.height < whole.box.height } ?? false)

        // a line drawn 3 degrees off, on the photo as it shows now
        let old = editor.adjust[TT_STRAIGHTEN], middle = NSPoint(x: cropView.box!.midX, y: cropView.box!.midY)
        for isUpright in [false, true] {
            let angle = 3 * Double.pi / 180, long = 180.0
            let half = isUpright ? CGSize(width: -sin(angle) * long, height: cos(angle) * long) : CGSize(width: cos(angle) * long, height: sin(angle) * long)
            editor.pick(.level); await settle()
            if isUpright { await pictureIfAsked("frame-level") }
            await drag(way(onPhoto(middle.x - half.width, middle.y - half.height), onPhoto(middle.x + half.width, middle.y + half.height))); await settle()
            let new = editor.adjust[TT_STRAIGHTEN]
            check("a line 3° \(isUpright ? "from upright" : "from level"): Straighten goes from \(text(Double(old), 1)) to \(text(Double(new), 1))",
                  abs(new - old + 3) < 0.25 && editor.picking == nil)
            press("z", .command); await settle(); _ = await ready()
        }
        editor.pick(.level); await settle()
        await drag([onPhoto(middle.x, middle.y), onPhoto(middle.x + 4, middle.y)]); await settle()
        check("a short line is explained", editor.adjust[TT_STRAIGHTEN] == old && editor.notice != nil)
        press("\u{1b}"); await settle()
        check("Esc ends drawing", editor.picking == nil && editor.notice == nil)

        // perspective, at 100 %, picking, off and on
        for (name, value) in [("Perspective: vertical", Float(40)), ("Perspective: horizontal", -30)] {
            guard let track = self.track(name) else { check("slider \(name) is there", false); continue }
            await drag(track, to: value); await settle()
        }
        _ = await ready()
        check("perspective: \(text(Double(editor.adjust[TT_VERTICAL]))), \(text(Double(editor.adjust[TT_HORIZONTAL])))", abs(editor.adjust[TT_VERTICAL] - 40) < 3 && abs(editor.adjust[TT_HORIZONTAL] + 30) < 3)
        await pictureIfAsked("frame-perspective")
        press("c"); await settle(); _ = await ready()
        let leaning = await kept()
        await pictureIfAsked("frame-perspective-crop")
        press("\u{1b}"); await settle(); _ = await ready()
        off = difference(leaning, await kept())
        check("Esc shows the photo again, the same part: \(text(off, 1)) steps", !editor.isCropping && off < 4)
        press("z"); await settle()
        check("100 %", await ready() && !editor.isFit)
        press("c"); await settle()
        check("cropping shows all of it", editor.isFit && editor.isCropping)
        editor.pick(.white); await settle()
        check("picking a neutral ends cropping", !editor.isCropping && editor.picking == .white)
        editor.stopPicking()
        press("c"); await settle(); _ = await ready()
        press("o"); await settle(); _ = await ready()
        await pictureIfAsked("frame-crop-original")
        press("o"); await settle()
        let changed = editor.adjust, id = editor.photo?.id
        press("c"); await settle()
        editor.turn(.frame, on: false); await settle(); _ = await ready()
        check("Off: all of the photo as it was", difference(all, await kept()) < 6)
        press("z", .command); await settle()
        press("c"); await settle()
        arrow(NSRightArrowFunctionKey); await settle(); _ = await ready()
        check("the next photo is not being cropped", editor.photo?.id != id && !editor.isCropping && !(editor.view?.shown?.uncropped ?? true))
        arrow(NSLeftArrowFunctionKey); await settle(); _ = await ready()
        check("and this one is as it was left", editor.photo?.id == id && editor.adjust == changed)

        // its small picture has the crop's shape
        let shape = editor.outline!.box, ratio = shape.width / shape.height
        let isRight = await wait(15) {
            if case .image(let image)? = library.thumbnails[id ?? 0] { return abs(Double(image.width) / Double(image.height) / ratio - 1) < 0.02 }
            return false
        }
        check("the small picture is cropped too", isRight)
        // by the lines in it
        editor.reset(.frame); await settle(); _ = await ready()
        editor.findUpright()
        let isFound = await wait(8) { self.editor.adjust != start || self.editor.notice != nil }
        await settle(); _ = await ready()
        check("Auto: \(text(Double(editor.adjust[TT_STRAIGHTEN]), 1))°, \(text(Double(editor.adjust[TT_VERTICAL]))), \(text(Double(editor.adjust[TT_HORIZONTAL])))",
              isFound && editor.notice == nil && editor.adjust[TT_VERTICAL] != 0)
        await pictureIfAsked("frame-auto")
        press("z", .command); await settle(); _ = await ready()
        check("one undo takes it back", editor.adjust == start)
        press("Z", [.command, .shift]); await settle(); _ = await ready()
        editor.reset(.frame); await settle(); _ = await ready()
        check("Reset: as it began", editor.adjust == start && !editor.isChanged(.frame))
        editor.openDetails = []
        await openEverything()
        await go(.culling)
    }

    /// A photo whose file does not say which lens it was.
    func choosingLens() async {
        library.filter = Filter()
        await go(.adjust)
        await openEverything()
        editor.openPanels = [.frame]
        editor.openDetails = [.lens]
        var isThere = false
        for photo in library.photos where !isThere {
            library.select(photo.id); await settle()
            guard await wait(25, until: { self.editor.opened?.id == photo.id && self.editor.view?.isSharp ?? false || self.editor.problem != nil }), editor.problem == nil else { continue }
            isThere = editor.opened?.lens == TT_LENS_NOT_TOLD || editor.opened?.lens == TT_LENS_UNKNOWN
        }
        guard isThere, let photo = editor.opened else { return check("a photo without a known lens", false) }
        editor.change { $0 = photo.start }
        await settle(); _ = await ready()
        await pictureIfAsked("lens-none")
        let plain = await kept()
        editor.isChoosingLens = true
        check("the list of lenses comes", await wait(8) { !(self.editor.lenses?.all.isEmpty ?? true) })
        await settle()
        await pictureIfAsked("lens-list")
        let all = editor.lenses?.all ?? []
        let words = ["35mm f1.4", "35 MM F/1.4", "voigtlander", "nothing like this"].map { word in all.filter { $0.matches(word) }.count }
        check("\(all.count) lenses, \(all.filter(\.needsAdapter).count) with an adapter; found by words: \(words)", words[0] > 3 && words[0] == words[1] && words[2] > 3 && words[3] == 0)
        check("sorted by maker", zip(all, all.dropFirst()).allSatisfy { $0.maker.localizedStandardCompare($1.maker) != .orderedDescending })
        guard let lens = all.first(where: { !$0.zooms && $0.lengths.contains(24) }), let zoom = all.first(where: { $0.zooms && $0.lengths.contains(28) }) else { return check("a lens to choose", false) }
        editor.useLens(lens); editor.isChoosingLens = false
        await settle(); _ = await ready()
        let corrected = await kept()
        check("\(lens.model) changes the photo: \(text(difference(plain, corrected), 1)) steps", difference(plain, corrected) > 1 && editor.adjust[TT_LENS] == 1)
        await pictureIfAsked("lens-chosen")
        editor.set(TT_LENS, to: 0); await settle(); _ = await ready()
        check("Off", difference(plain, await kept()) < 0.5 && editor.adjust.lens == lens.id)
        press("z", .command); await settle(); _ = await ready()
        check("one undo and it is back", difference(corrected, await kept()) < 0.5)
        editor.useLens(zoom); await settle(); _ = await ready()
        check("a zoom takes the file's focal length, or its own shortest: \(text(Double(editor.adjust[TT_LENS_FOCAL])))",
              editor.adjust[TT_LENS_FOCAL] == (photo.focalLength > 0 ? 0 : zoom.lengths.lowerBound))
        let changed = editor.adjust
        arrow(NSRightArrowFunctionKey); await settle(); _ = await ready()
        if editor.photo?.id == photo.id { arrow(NSLeftArrowFunctionKey); await settle(); _ = await ready() }
        check("another photo has its own", editor.photo?.id != photo.id && editor.adjust.lens.isEmpty)
        library.select(photo.id); await settle(); _ = await ready()
        check("and this one keeps it", editor.photo?.id == photo.id && editor.adjust == changed)
        editor.useLens(nil); await settle(); _ = await ready()
        let again = await kept()
        check("No lens: as it was", editor.adjust == photo.start && difference(plain, again) < 0.5)
        editor.openDetails = []
        await openEverything()
        await go(.culling)
    }

    // MARK: speed

    /// A drag of this slider to and fro, as the mouse would do it.
    func measure(_ name: String, _ control: tt_control, around middle: Float, by reach: Float) async -> [Double] {
        guard let track = track(name) else { check("slider \(name) is there", false); return [] }
        track.scrollToVisible(track.bounds); await pause(0.1)
        editor.focus(control); await pause(0.4)
        let y = track.place(of: middle).y, old = editor.adjust
        let (times, scopes, missing) = await latency { await drag((0...60).map { NSPoint(x: track.place(of: middle + reach * sin(Float($0) / 10)).x, y: y) }) }
        let released = CACurrentMediaTime(), isSharp = await ready(8)
        say("  \(name): \(spread(times)); engine \(spread(rendering)); scopes \(spread(scopes)); sharp \(text((CACurrentMediaTime() - released) * 1000)) ms after it" + (isSharp ? "" : " (NOT)")
            + (missing > 0 ? ", \(missing) not shown" : ""))
        editor.change { $0 = old }; _ = await ready(8)
        return times
    }

    private func useEverything() async {
        editor.change { for (_, control, to) in Self.sliders { $0[control] = to }; $0[TT_WHITE_CHOSEN] = 1 }
        _ = await ready()
    }

    func fast(_ times: [Double]) {
        let good = times.filter { $0 < 100 }.count
        check("mouse to screen under 100 ms for \(good) of \(times.count) changes", Double(good) > Double(times.count) * 0.98)
    }

    /// The sliders of Frame, and the handles of the crop.
    func frameSpeed() async {
        library.filter = Filter()
        await go(.adjust)
        guard await ready() else { return check("a photo is open", false) }
        await openEverything()
        editor.openDetails = [.perspective, .lens]
        editor.scopes.restore([.histogram, .waveform])
        let start = editor.opened!.start
        for state in ["one", "cropped", "all"] where wants(state) {
            editor.change { $0 = start }
            _ = await ready()
            if state == "all" { await useEverything() }
            if state != "one" { editor.use(.fixed(4, 5)); _ = await ready() }
            say(state == "one" ? "\nonly the slider in use:" : state == "all" ? "\ncropped, and everything in use:" : "\ncropped:")
            var every = await measure("Straighten", TT_STRAIGHTEN, around: 0, by: 6)
            every += await measure("Perspective: vertical", TT_VERTICAL, around: 0, by: 40)
            every += await measure("Perspective: horizontal", TT_HORIZONTAL, around: 0, by: 40)
            fast(every)

            // the photo doesn't change here, only the frame on it
            editor.setCropping(true); await settle(); _ = await ready()
            if let box = cropView.box {
                onScreen = []
                let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { event in
                    MainActor.assumeIsolated { self.marked = event.timestamp }
                    return event
                }
                await drag((0...90).map { k in onPhoto(box.maxX - box.width * 0.25 * (1 - cos(Double(k) / 12)), box.maxY - box.height * 0.25 * (1 - cos(Double(k) / 12))) }, every: 0.016)
                if let monitor { NSEvent.removeMonitor(monitor) }
                say("  a corner of the crop: \(spread(onScreen))")
                check("the frame follows the mouse within three frames of the screen", !onScreen.isEmpty && onScreen.sorted()[onScreen.count * 95 / 100] < 50)
            } else { check("the crop is there", false) }
            editor.setCropping(false); await settle(); _ = await ready()
        }
        editor.change { $0 = start }
        _ = await ready()
        await go(.culling)
    }

    /// The same few things for every photo of a small import, to compare cameras: the photos are copies of one.
    /// A gradient from above and a circle in the middle, each with a few settings of its own.
    private func useAreas() async {
        guard let start = editor.opened?.start else { return }
        var sky = Mask(kind: .linear), middle = Mask(kind: .radial)
        sky.from = [0.5, 0.05]; sky.to = [0.5, 0.35]
        middle.from = [0.5, 0.33]; middle.radii = [0.2, 0.15]
        var darker = start, clearer = start
        darker[TT_EXPOSURE] = -0.6; darker[TT_CONTRAST] = 15; darker[TT_SATURATION] = 10
        clearer[TT_EXPOSURE] = 0.4; clearer[TT_CLARITY] = 25; clearer[TT_DEHAZE] = 15
        editor.set(areas: { $0 = [Area(id: 1, name: "Sky", masks: [sky], adjust: darker), Area(id: 2, name: "Middle", feather: 50, masks: [middle], adjust: clearer)] })
        editor.end()
        _ = await ready()
        check("the photo has two areas", editor.edits.areas.count == 2)
    }

    /// Highlights, Shadows, Whites and Blacks, for the whole photo and in an area.
    func lightSpeed() async {
        library.filter = Filter()
        await go(.culling)
        library.select(library.photo(at: 0).id)
        for tab in [Library.Tab.adjust, .edit] {
            await go(tab)
            guard await ready(), let start = editor.opened?.start else { return check("a photo is open", false) }
            if tab == .edit {
                var mask = Mask(kind: .linear), darker = start
                mask.from = [0.5, 0.05]; mask.to = [0.5, 0.45]
                darker[TT_EXPOSURE] = -0.3
                editor.set(areas: { $0 = [Area(id: 1, name: "One", feather: 40, masks: [mask], adjust: darker)] })
                editor.end()
                _ = await ready()
                editor.areas.select(1); await settle()
                if editor.areas.showsMask { editor.areas.toggleMask() }
            }
            await openEverything()
            for isClose in [false, true] {
                editor.fit()
                if isClose { editor.toggleZoom() }
                await settle(); _ = await ready()
                say("\n\(tab == .edit ? "in an area" : "the whole photo's"), \(isClose ? "at 100 %" : "fitted"):")
                var every: [Double] = []
                for (name, control) in [("Highlights", TT_HIGHLIGHTS), ("Shadows", TT_SHADOWS), ("Whites", TT_WHITES), ("Blacks", TT_BLACKS)] {
                    every += await measure(name, control, around: 0, by: 90)
                }
                fast(every)
            }
            editor.fit()
        }
        await go(.culling)
    }

    /// Short drags in an area that begin soon after a change, while its masks and what is behind its curves are looked for again.
    func maskSpeed() async {
        library.filter = Filter()
        await go(.culling)
        library.select(library.photo(at: 0).id)
        await go(.edit)
        guard await ready(), let start = editor.opened?.start else { return check("a photo is open", false) }
        var darker = start
        darker[TT_EXPOSURE] = -0.6; darker[TT_SATURATION] = 10
        for kind in [Mask.Kind.linear, .color, .brightness] {
            var mask = Mask(kind: kind)
            if kind == .linear { mask.from = [0.5, 0.05]; mask.to = [0.5, 0.35] }
            if kind == .color { mask.values = [130, 40, 50, 60, 0, 0, 0, 0] }
            if kind == .brightness { mask.values = [0.4, 1, 0, 0, 0, 0, 0, 0] }
            editor.set(areas: { $0 = [Area(id: 1, name: "One", feather: 40, masks: [mask], adjust: darker)] })
            editor.end()
            _ = await ready()
            editor.areas.select(1); await settle()
            await openEverything()
            for shows in [false, true] {
                if editor.areas.showsMask != shows { editor.areas.toggleMask() }
                await pause(1.5)
                guard let track = track("Exposure") else { return check("slider Exposure is there", false) }
                track.scrollToVisible(track.bounds); await pause(0.1)
                let y = track.place(of: 0).y
                var all: [Double] = [], longest: [Double] = []
                for k in 0..<21 {
                    editor.set(areas: { $0[0].feather = k % 2 == 0 ? 60 : 40 })
                    editor.end()
                    await pause([0.02, 0.08, 0.15, 0.25, 0.35, 0.5, 0.8][k % 7])
                    let (times, _, _) = await latency { await drag((0...12).map { NSPoint(x: track.place(of: -0.6 + 0.4 * sin(Float($0) / 4)).x, y: y) }) }
                    all += times
                    longest.append(times.max() ?? 0)
                }
                say("  \(kind), its mask \(shows ? "shown" : "hidden"): \(spread(all)); the longest of each drag: \(spread(longest))")
            }
        }
        await go(.culling)
    }

    func cameraSpeed() async {
        library.filter = Filter()
        await go(.culling)
        library.select(library.photo(at: 0).id)
        await go(.adjust)
        guard await ready() else { return check("a photo is open", false) }
        await openEverything()
        editor.scopes.restore([.histogram, .waveform])
        var first: [Double] = [], sharp: [Double] = []
        for k in 1..<library.shown.count {
            await pause(1.5)
            let next = library.photo(at: k).id, start = CACurrentMediaTime()
            var seen = 0.0
            editor.view?.onShown = { frame, time in if frame.info.photo == next, seen == 0, time > 0 { seen = time } }
            arrow(NSRightArrowFunctionKey); await pause(0.03)
            guard await wait(25, until: { self.editor.opened?.id == next && self.editor.view?.isSharp ?? false && self.upToDate }) else { check("photo \(k + 1) opens", false); continue }
            sharp.append((CACurrentMediaTime() - start) * 1000)
            _ = await wait(1) { seen > 0 }
            if seen > 0 { first.append((seen - start) * 1000) }
        }
        editor.view?.onShown = nil
        say("next photo: first picture from the engine \(spread(first)); sharp \(spread(sharp))")
        for state in ["one", "areas", "all"] {
            if state == "areas" { await useAreas() }
            if state == "all" { await useEverything() }
            say(["one": "\nonly the slider in use:", "areas": "\nwith two areas from Edit:"][state] ?? "\neverything in use, and the two areas:")
            fast(await measure("Exposure", TT_EXPOSURE, around: 0.5, by: 1))
            var zooms: [Double] = []
            for _ in 0..<4 {
                await pause(0.6)
                let start = CACurrentMediaTime()
                editor.toggleZoom(); await pause(0.02)
                _ = await wait(10) { self.editor.view?.isSharp ?? false && self.upToDate }
                zooms.append((CACurrentMediaTime() - start) * 1000)
                editor.fit(); _ = await ready()
            }
            say("  to 100 %, sharp: \(spread(zooms))")
            editor.toggleZoom(); _ = await ready()
            say("  at 100 %:")
            fast(await measure("Exposure", TT_EXPOSURE, around: 0.5, by: 1))
            editor.fit(); _ = await ready()
        }
        await go(.culling)
    }
}
