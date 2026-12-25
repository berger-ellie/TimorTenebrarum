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

/// The Edit tab, driven with the mouse and the keys: areas of every kind, and healing and cloning.
/// Places are parts of the photo as it is shown, from its top left corner.
extension SelfTest {
    private var areas: Areas { editor.areas }
    private var retouching: Retouching { editor.retouching }

    private func at(_ x: Double, _ y: Double) -> NSPoint {
        guard let view = editor.view, let point = view.point(of: CGPoint(x: x, y: y)) else { return .zero }
        return view.convert(point, to: nil)
    }

    private func line(_ from: (Double, Double), _ to: (Double, Double), steps: Int = 10) -> [NSPoint] {
        (0...steps).map { k in
            let part = Double(k) / Double(steps)
            return at(from.0 + (to.0 - from.0) * part, from.1 + (to.1 - from.1) * part)
        }
    }

    private func click(_ x: Double, _ y: Double, _ modifiers: NSEvent.ModifierFlags = []) async {
        mouse(.leftMouseDown, at(x, y), modifiers)
        mouse(.leftMouseUp, at(x, y), modifiers)
        await settle()
    }

    /// The color on screen around a place, in linear light.
    private func color(_ x: Double, _ y: Double) async -> SIMD3<Double> {
        guard let image = await drawnPhoto(), let point = editor.view?.point(of: CGPoint(x: x, y: y)),
              let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return .zero }
        let scale = window.backingScaleFactor, side = 12
        let left = min(max(Int(point.x * scale) - side / 2, 0), image.width - side), top = min(max(Int(point.y * scale) - side / 2, 0), image.height - side)
        return bytes.withMemoryRebound(to: Float16.self, capacity: image.width * image.height * 4) { p in
            var sum = SIMD3<Double>.zero
            for row in top..<top + side {
                for column in left..<left + side {
                    let k = 4 * (row * image.width + column)
                    sum += SIMD3(Double(p[k]), Double(p[k + 1]), Double(p[k + 2]))
                }
            }
            return sum / Double(side * side)
        }
    }

    private func isSame(_ a: SIMD3<Double>, _ b: SIMD3<Double>, within part: Double = 0.01) -> Bool {
        let off = a - b
        return max(abs(off.x), abs(off.y), abs(off.z)) <= part * max(a.max(), b.max()) + 1e-3
    }

    /// Without any change.
    private func clean() async {
        guard let start = editor.opened?.start else { return }
        areas.select(nil)
        retouching.close()
        editor.changeEdits { $0 = Edits(adjust: start) }
        await settle(); _ = await ready()
    }

    func editing() async {
        library.filter = Filter()
        await go(.edit)
        guard await ready(), await wait(10, until: { areas.tools?.places != nil }) else { return check("a photo is open in the Edit tab", false) }
        await clean()
        editor.openPanels.insert(.light)
        check("no areas and no spots", areas.list.isEmpty && retouching.spots.isEmpty)
        await pictureIfAsked("edit")

        await everyKind()
        await objects()
        await combining()
        await spots()
        await together()
        await clean()
        await go(.culling)
    }

    /// The masks that are made with the mouse, each with a place inside and one outside.
    private func everyKind() async {
        let kinds: [(kind: Mask.Kind, inside: (Double, Double), make: () async -> Void)] = [
            (.radial, (0.3, 0.3), { await self.drag(self.line((0.3, 0.3), (0.42, 0.45))) }),
            (.linear, (0.2, 0.5), { await self.drag(self.line((0.4, 0.5), (0.6, 0.5))) }),
            (.shape, (0.35, 0.35), {
                for (x, y) in [(0.2, 0.2), (0.5, 0.2), (0.5, 0.5), (0.2, 0.5)] { await self.click(x, y) }
                self.press("\r", code: 36); await self.settle()
            }),
            (.brush, (0.3, 0.3), {
                self.areas.brush.size = 70
                await self.drag(self.line((0.2, 0.3), (0.4, 0.3)))
            }),
        ]
        for (kind, inside, make) in kinds {
            let before = await color(inside.0, inside.1), outside = await color(0.8, 0.8)
            areas.make(kind); await settle()
            check("\(kind.name): there are words about what to do", areas.hint != nil)
            await make()
            _ = await ready()
            guard let mask = areas.chosenMask, areas.list.count == 1, mask.kind == kind else { check("\(kind.name): the mouse makes an area", false); await clean(); continue }
            let shows = await wait(5) { areas.showsMask && areas.tools?.picture != nil }
            check("\(kind.name): the mouse makes an area, \(areas.area?.name ?? ""), and red shows where it is", shows)
            check("  its small picture is in the list", await wait(5) { areas.previews[areas.selected ?? 0] != nil })
            await pictureIfAsked("edit-\(kind.name)")
            if kind == .brush {
                await drag(line((0.2, 0.5), (0.4, 0.5)))
                let strokes = areas.chosenMask?.strokes.count
                press("z", .command); await settle(); _ = await ready()
                check("  undo takes the last stroke back, and painting goes on",
                      strokes == 2 && areas.chosenMask?.strokes.count == 1 && areas.task == .paint)
                press("\u{1b}", code: 53); await settle()
                check("  Esc stops painting", areas.task == .handles && areas.selected != nil)
            }
            let global = editor.edits.adjust
            guard let exposure = track("Exposure") else { check("  slider Exposure is there", false); await clean(); continue }
            await drag(exposure, to: -2)
            await settle(); _ = await ready()
            let after = await color(inside.0, inside.1), there = await color(0.8, 0.8)
            check("  Exposure darkens it: \(text(before.y, 4)) to \(text(after.y, 4))", after.y < before.y * 0.9 || before.y < 0.002)
            check("  the rest stays: \(text(outside.y, 4)) to \(text(there.y, 4))", isSame(outside, there) && editor.edits.adjust == global)
            check("  the red is gone", !areas.showsMask)
            press("m"); await settle()
            check("  M shows it again", areas.showsMask)
            press("m"); await settle()
            press("z", .command); await settle(); _ = await ready()
            check("  one undo takes the darkening back", isSame(await color(inside.0, inside.1), before) && areas.list.count == 1)
            await handle(kind)
            press("\u{7f}", code: 51); await settle(); _ = await ready()
            check("  Delete removes the area", isSame(await color(inside.0, inside.1), before) && areas.list.isEmpty)
        }
        // these two are found in the photo
        areas.make(.color); await settle()
        await click(0.5, 0.5)
        check("Color range: a click picks the color", await wait(5) { areas.list.count == 1 && areas.chosenMask?.kind == .color })
        check("  and red shows where it is", await wait(10) { areas.tools?.picture != nil })
        await pictureIfAsked("edit-Color range")
        await clean()
        areas.make(.brightness); await settle()
        check("Brightness range: the bright half, to begin with", areas.list.count == 1 && areas.chosenMask?.kind == .brightness)
        if let track = track("Area: darkest") {
            await drag(track, to: 30); await settle()
            check("  Darkest moves where it begins", abs((areas.chosenMask?.values[0] ?? 0) - 0.3) < 0.02)
        }
        check("  and red shows where it is", await wait(10) { areas.tools?.picture != nil })
        await clean()
    }

    /// The point in the middle moves a mask that has one, and nothing else about it.
    private func handle(_ kind: Mask.Kind) async {
        guard let view = editor.view, let old = areas.chosenMask, let frame = view.photoFrame,
              let grip = areas.tools?.grips(of: old).first(where: { $0.grip == .middle })?.point else { return }
        let way = frame.width * 0.08
        await drag((0...8).map { k in view.convert(NSPoint(x: grip.x + way * Double(k) / 8, y: grip.y), to: nil) })
        _ = await ready()
        guard let new = areas.chosenMask, let now = areas.tools?.grips(of: new).first(where: { $0.grip == .middle })?.point else { return check("  its handles", false) }
        check("  the point in the middle moves it", abs(now.x - grip.x - way) < 3 && abs(now.y - grip.y) < 3 && new.kind == kind)
    }

    private func objects() async {
        guard areas.canFindObjects else { return say("there is no model for objects here, so none to test") }
        let start = CACurrentMediaTime()
        areas.make(.object); await settle()
        await click(0.5, 0.5)
        guard await wait(60, until: { areas.chosenMask?.kind == .object }) else { return check("Object: a click selects one (\(areas.hint?.words ?? "no words"))", false) }
        check("Object: the first click selects one, after \(text((CACurrentMediaTime() - start) * 1000)) ms", areas.chosenMask?.object.isEmpty == false && areas.task == .click)
        check("  red shows where it is", await wait(5) { areas.tools?.picture != nil })
        await pictureIfAsked("edit-Object")
        let first = areas.chosenMask
        let again = CACurrentMediaTime()
        await click(0.1, 0.1, .option)
        check("  Option takes a place away", await wait(20) { areas.chosenMask?.clicks.count == 2 && areas.chosenMask?.clicks.last?.kind == .out })
        say("  a further click takes \(text((CACurrentMediaTime() - again) * 1000)) ms")
        press("z", .command); await settle()
        check("  undo takes the last click back, and clicking goes on", areas.chosenMask == first && areas.task == .click)
        await drag(line((0.3, 0.3), (0.7, 0.7)))
        check("  a box replaces nothing but an older box", await wait(20) { areas.chosenMask?.clicks.filter { $0.kind == .corner }.count == 2 && areas.chosenMask?.clicks.count == 3 })
        await pictureIfAsked("edit-Object-box")
        press("\u{1b}", code: 53); await settle()
        check("  Esc ends the clicks, and the object stays", areas.task == .handles && areas.chosenMask?.kind == .object)
        await clean()
    }

    /// Several masks for one area, and the switches of an area.
    private func combining() async {
        let middle = await color(0.35, 0.35), edge = await color(0.35, 0.6)
        areas.make(.radial); await settle()
        await drag(line((0.35, 0.35), (0.65, 0.75)))
        guard let id = areas.selected else { return check("an area to combine", false) }
        areas.drag(shaping: true) { $0.feather = 0 }
        areas.drag { $0.adjust[TT_EXPOSURE] = -2 }
        editor.end(); areas.dragEnded()
        await settle(); _ = await ready()
        let dark = await color(0.35, 0.35), darkEdge = await color(0.35, 0.6)
        areas.make(.radial, .subtract, in: id); await settle()
        await drag(line((0.35, 0.35), (0.45, 0.45)))
        areas.stop(); await settle(); _ = await ready()
        check("Subtract: a second mask in the same area", areas.list.count == 1 && areas.area?.masks.count == 2 && areas.area?.masks.last?.use == .subtract)
        var (now, nowEdge) = (await color(0.35, 0.35), await color(0.35, 0.6))
        check("  its middle is as before, and what is around it still dark",
              isSame(now, middle) && isSame(nowEdge, darkEdge) && !isSame(dark, middle) && !isSame(darkEdge, edge))
        areas.removeMask(1); await settle(); _ = await ready()
        check("  without the second mask it is dark again", isSame(await color(0.35, 0.35), dark))
        areas.change(id) { $0.isInverted = true }; await settle(); _ = await ready()
        check("Invert: now everything else is dark", isSame(await color(0.35, 0.35), middle))
        areas.change(id) { ($0.isInverted, $0.isOn) = (false, false) }; await settle(); _ = await ready()
        (now, nowEdge) = (await color(0.35, 0.35), await color(0.35, 0.6))
        check("Off: the photo is as it was", isSame(now, middle) && isSame(nowEdge, edge))
        areas.change(id) { ($0.isOn, $0.opacity) = (true, 50) }; await settle(); _ = await ready()
        let half = await color(0.35, 0.35)
        check("Opacity 50 is between the two", half.y < middle.y && half.y > dark.y || middle.y < 0.002)
        areas.duplicate(id); await settle(); _ = await ready()
        check("Duplicate: \(areas.list.map(\.name).joined(separator: ", "))", areas.list.count == 2 && areas.list[0].masks == areas.list[1].masks && Set(areas.list.map(\.name)).count == 2)
        await clean()
    }

    private func spots() async {
        let before = await color(0.5, 0.5)
        retouching.open(); await settle()
        retouching.drag(\.size, to: 60); editor.end()
        await click(0.5, 0.5)
        await settle(); _ = await ready()
        guard let spot = retouching.spot, let places = areas.tools?.places else { return check("Heal: a click makes a spot", false) }
        check("Heal: a click makes a spot, and finds a place to take the picture from", retouching.spots.count == 1 && spot.kind == .heal && spot.way != .zero)
        await pictureIfAsked("edit-heal")
        // a clone looks exactly like the place that it comes from
        retouching.choose(.clone); await settle(); _ = await ready()
        func from() -> (Double, Double) {
            let place = places.place(of: SIMD2<Double>(retouching.spot?.source ?? .zero))
            return (place.x, place.y)
        }
        let source = from()
        check("Clone: it looks like the place that it comes from", isSame(await color(0.5, 0.5), await color(source.0, source.1), within: 0.05))
        // the dashed outline moves that place, also far away
        let away = (source.0 < 0.5 ? 0.8 : 0.2, 0.75)
        await drag(line(source, away)); _ = await ready()
        check("  its outline can be dragged", hypot(from().0 - away.0, from().1 - away.1) < 0.01 && retouching.spot?.points == spot.points)
        // the copy can be off by a part of a point, which shows where the photo has fine detail
        let (now, there) = (await color(0.5, 0.5), await color(away.0, away.1))
        var finest = 0.0
        if let size = editor.view?.photoFrame?.size {
            for (x, y) in [(1.0, 0.0), (-1, 0), (0, 1), (0, -1)] {
                finest = max(finest, abs(await color(away.0 + x / size.width, away.1 + y / size.height).y - there.y))
            }
        }
        check("  and the spot shows that place", isSame(now, there, within: 0.05) || abs(now.y - there.y) < finest)
        retouching.findAnother(); await settle(); _ = await ready()
        check("  Another place finds one", hypot(from().0 - away.0, from().1 - away.1) > 0.01)
        retouching.setOn(false); await settle(); _ = await ready()
        check("Off: the photo is as it was", isSame(await color(0.5, 0.5), before))
        retouching.setOn(true); await settle()
        retouching.select(nil); await settle()
        await drag(line((0.25, 0.3), (0.35, 0.35))); await settle(); _ = await ready()
        check("a drag paints a line: \(retouching.summary)", retouching.spots.count == 2 && (retouching.spot?.points.count ?? 0) > 1)
        await pictureIfAsked("edit-retouch")
        let size = retouching.brush.size
        press("]"); await settle()
        check("] makes the spot larger", retouching.brush.size == size + 5 && (retouching.spot?.size ?? 0) > Retouching.Brush.radius(size))
        press("\u{7f}", code: 51); await settle()
        check("Delete removes it", retouching.spots.count == 1 && retouching.selected == nil)
        press("z", .command); await settle()
        check("and undo brings it back", retouching.spots.count == 2)
        press("\u{1b}", code: 53); await settle()
        if retouching.isOpen { press("\u{1b}", code: 53); await settle() }
        check("Esc closes Retouch, and the spots stay", !retouching.isOpen && retouching.spots.count == 2)
        await clean()
    }

    /// Several areas and a spot, and the photo closed and opened again.
    private func together() async {
        guard let id = editor.photo?.id, let other = library.photos.first(where: { $0.id != id && !$0.marks.removed })?.id else { return say("only one photo, so none to open in between") }
        areas.make(.linear); await settle()
        await drag(line((0.5, 0.3), (0.5, 0.6)))
        areas.drag { $0.adjust[TT_EXPOSURE] = -1; $0.adjust[TT_SATURATION] = 40 }
        editor.end()
        if let first = areas.selected { areas.rename(first, to: "  Sky ") }
        areas.make(.radial); await settle()
        await drag(line((0.6, 0.6), (0.7, 0.72)))
        areas.drag { $0.adjust[TT_EXPOSURE] = 1; $0.adjust[TT_TEXTURE] = -40 }
        editor.end()
        if let second = areas.selected { areas.rename(second, to: "Face") }
        retouching.open(); await settle()
        await click(0.2, 0.8)
        await settle(); _ = await ready()
        check("two areas with names, and a spot: \(areas.list.map { "\($0.name) (\(areas.changes(of: $0).joined(separator: ", ")))" }.joined(separator: ", "))",
              areas.list.map(\.name) == ["Sky", "Face"] && retouching.spots.count == 1)
        check("  each area has its small picture", await wait(10) { areas.list.allSatisfy { areas.previews[$0.id] != nil } })
        await pictureIfAsked("edit-together")
        let edits = editor.edits, colors = await brightnessOfColors()
        await go(.adjust); _ = await ready()
        check("Adjust shows the photo's own Exposure, and the areas are still in the photo",
              isSame(await brightnessOfColors(), colors) && editor.adjust[TT_EXPOSURE] == edits.adjust[TT_EXPOSURE])
        await go(.culling); library.select(other); await settle()
        await go(.edit); _ = await ready()
        check("another photo has none of it", editor.photo?.id == other && areas.list.isEmpty && retouching.spots.isEmpty)
        await go(.culling); library.select(id); await settle()
        await go(.edit); _ = await ready()
        check("opened again, everything is there and the photo looks the same", isSame(await brightnessOfColors(), colors, within: 0.001) && editor.edits == edits)
        await framed(edits)
    }

    /// What Adjust does to the whole photo: areas and spots go with what they are on, and a new look leaves them alone.
    private func framed(_ edits: Edits) async {
        guard let face = areas.list.last, let start = editor.opened?.start else { return }
        press("c"); await settle()
        check("the crop belongs to Adjust: C does nothing here", !editor.isCropping)
        /// The middle of the last area's handles and of the spot, in the photo as it shows.
        func places() async -> [CGPoint] {
            areas.select(face.id); await settle(); _ = await ready()
            guard let view = editor.view, let mask = areas.chosenMask, let dot = retouching.dots.first?.place,
                  let grip = areas.tools?.grips(of: mask).first(where: { $0.grip == .middle })?.point, let middle = view.anyPlace(at: grip) else { return [] }
            return [middle, dot]
        }
        let old = await places()
        await go(.adjust); _ = await ready()
        editor.turn(TT_TURN_RIGHT); await settle(); _ = await ready()
        await go(.edit); _ = await ready()
        let turned = await places()
        check("turned to the right in Adjust, the area and the spot turn with the photo", old.count == 2 && turned.count == 2
              && zip(old, turned).allSatisfy { abs($1.x - (1 - $0.y)) < 0.01 && abs($1.y - $0.x) < 0.01 })
        await pictureIfAsked("edit-turned")
        press("R", [.command, .shift])
        check("Reset all: Adjust is as at first, and the areas and the spot stay", await wait(20) { !library.isPasting && editor.edits.adjust == start }
              && editor.edits.areas == edits.areas && editor.edits.retouch == edits.retouch)
        press("z", .command)
        check("undo turns it again", await wait(20) { !library.isPasting && editor.edits.adjust[TT_TURN] != 0 })
        press("z", .command); await settle(); _ = await ready()
        check("and once more: all as before", await wait(20) { editor.edits == edits })
    }
}
