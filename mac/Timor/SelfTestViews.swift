/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import ImageIO
import QuartzCore

/// The large views, the filters, tags, and ten minutes of work.
extension SelfTest {
    var panes: [PictureView] { library.zoom.all.filter { $0.photo != nil } }
    /// For what did not work.
    private func describe() {
        for view in panes {
            guard let photo = view.photo else { continue }
            let shot = library.pictures[photo.id]
            func size(_ p: Picture?) -> String { p.map { "\($0.width) x \($0.height)" } ?? "none" }
            say("        \(photo.name), \(photo.width) x \(photo.height): small \(size(shot?.small)), large \(size(shot?.large)), "
                + "\(shot.map { "\($0.detail)" } ?? "nothing"), complete \(shot?.isComplete ?? false), \(view.isSharp ? "sharp" : "soft"), at \(view.placeForTest)")
        }
    }
    func pane(_ id: Int32?) -> PictureView? { panes.first { $0.photo?.id == id } }
    private var areSharp: Bool { !panes.isEmpty && panes.allSatisfy(\.isSharp) }

    /// Milliseconds from doing this until the screen shows that it is done.
    private func time(_ act: () -> Void, within seconds: Double = 15, until isThere: @escaping () -> Bool) async -> Double? {
        result = nil
        act()
        awaited = (CACurrentMediaTime(), isThere)
        _ = await wait(seconds) { result != nil }
        awaited = nil
        return result
    }

    private func mouse(_ type: NSEvent.EventType, _ view: NSView, _ point: NSPoint, _ modifiers: NSEvent.ModifierFlags = [], by delta: CGSize = .zero) {
        guard let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: modifiers,
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { return }
        if delta != .zero, let cg = event.cgEvent {
            cg.setDoubleValueField(.mouseEventDeltaX, value: delta.width)
            cg.setDoubleValueField(.mouseEventDeltaY, value: delta.height)
            if let moved = NSEvent(cgEvent: cg) { view.mouseDragged(with: moved) }
        } else {
            NSApp.postEvent(event, atStart: false)
        }
    }

    private func click(_ view: NSView, _ part: CGPoint = CGPoint(x: 0.5, y: 0.5)) {
        let point = NSPoint(x: view.bounds.width * part.x, y: view.bounds.height * part.y)
        mouse(.leftMouseDown, view, point)
        mouse(.leftMouseUp, view, point)
    }

    func type(_ text: String) async {
        for letter in text { press(String(letter)); await pause(0.02) }
        await pause(0.1)
    }

    func pictureIfAsked(_ name: String, of window: NSWindow? = nil) async { if options["--pictures"] != nil { await picture(name, of: window) } }
    private func ids(_ range: Range<Int>) -> [Int32] { range.map { library.photo(at: $0).id } }

    func prepare() async {
        library.show(.grid)
        library.filter = Filter()
        library.filter.showsRejected = true
        library.movesOn = true
        library.zoom.set(nil)
        library.showsPeaking = false
        library.editor.clipping.isShown = false
        await settle()
    }

    // MARK: the window gets another size

    /// Whether every photo that should be on screen is there, one after the other in full rows and none over another.
    private var isInOrder: Bool {
        let there = grid.boxesOnScreen
        guard there.map(\.photo) == grid.wantedOnScreen, let right = there.map(\.box.maxX).max() else { return false }
        return right <= grid.bounds.width && right > grid.bounds.width - 40 && zip(there, there.dropFirst()).allSatisfy { one, next in
            next.box.minY == one.box.minY ? next.box.minX >= one.box.maxX : next.box.minY >= one.box.maxY && next.box.minX <= one.box.minX
        }
    }

    private var firstRow: [Int32] {
        let there = grid.boxesOnScreen
        return there.filter { $0.box.minY == there[0].box.minY }.map(\.photo)
    }

    /// A window as people have it, before an import.
    func makeSmall() async {
        let least = window.contentMinSize
        window.setContentSize(NSSize(width: least.width + 200, height: least.height + 100)); await pause(0.4)
    }

    /// As with a double click on the title.
    func maximize(while what: String) async {
        let before = firstRow.count
        window.zoom(nil); await pause(0.8)
        check("made larger \(what), \(before) and then \(firstRow.count) photos in a row: each is in its place", isInOrder && firstRow.count > before)
    }

    func resizing() async {
        await prepare()
        guard let screen = window.screen?.visibleFrame, library.shown.count >= 100 else { return check("100 photos and a screen for other sizes", false) }
        let old = window.frame
        await makeSmall()
        let small = window.frame.size, narrow = window.frameRect(forContentRect: NSRect(origin: .zero, size: window.contentMinSize)).size
        func size(_ new: NSSize) async {
            window.setFrame(NSRect(x: screen.minX, y: screen.maxY - new.height, width: new.width, height: new.height), display: true)
            await pause(0.5)
        }
        grid.scroll(NSPoint(x: 0, y: grid.frame.height / 3)); await pause(0.4)
        check("a small window, \(firstRow.count) in a row", isInOrder)
        let first = firstRow[0]
        for (name, new) in [("only taller", NSSize(width: small.width, height: screen.height)), ("maximized", screen.size), ("as narrow as it can be", narrow),
                            ("only wider", NSSize(width: screen.width, height: narrow.height)), ("small again", small)] {
            await size(new)
            check("\(name), \(firstRow.count) in a row: each photo is in its place, and the one at the top stays there", isInOrder && firstRow.contains(first))
        }
        library.select(library.photo(at: library.shown.count / 2).id); await go(.adjust)
        await size(screen.size)
        check("Adjust: the row of photos goes on to the edge of a larger window", library.strip.isFilled && library.strip.onScreen > 0)
        await go(.culling)
        check("and back in Culling each photo is in its place", isInOrder)
        window.setFrame(old, display: true); await pause(0.4)
    }

    // MARK: what the views do

    func views() async {
        await prepare()
        guard library.shown.count >= 11 else { return check("enough photos for the views", false) }
        let before = marks()
        library.select(library.photo(at: 0).id); await settle()

        // Single
        if let cell = grid.cellForTest {
            for count in [1, 2] {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    NSEvent.mouseEvent(with: type, location: cell.convert(NSPoint(x: 60, y: 60), to: nil), modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                       eventNumber: 1, clickCount: count, pressure: 1).map { NSApp.postEvent($0, atStart: false) }
                }
            }
            await settle()
            check("a double click opens Single", library.mode == .single)
            press("\u{1b}"); await settle()
        }
        press("\r"); await settle()
        check("Return opens Single", library.mode == .single && panes.count == 1)
        _ = await wait(15) { areSharp }
        await pictureIfAsked("single")
        arrow(NSRightArrowFunctionKey); await settle()
        check("right arrow shows the next photo", library.current?.id == ids(1..<2)[0] && pane(library.current?.id) != nil)
        arrow(NSDownArrowFunctionKey); await settle(); arrow(NSUpArrowFunctionKey); await settle(); arrow(NSLeftArrowFunctionKey); await settle()
        check("the arrows go forth and back", library.current?.id == ids(0..<1)[0])
        press("z"); await settle()
        check("Z shows 100%", library.zoom.scale == 1)
        _ = await wait(15) { areSharp }
        check("full detail arrives", areSharp)
        await pictureIfAsked("single-100")
        if let view = panes.first {
            let center = library.zoom.center
            view.pan(by: CGSize(width: -150, height: -100)); await settle()
            check("dragging moves the photo", library.zoom.center.x > center.x && library.zoom.center.y > center.y)
            for _ in 0..<60 { view.pan(by: CGSize(width: -500, height: -500)) }
            check("but not past its edge", library.zoom.center.x < 1 && library.zoom.center.y < 1)
            click(view); await settle()
            check("a click goes back to the whole photo", library.zoom.scale == nil)
            click(view, CGPoint(x: 0.7, y: 0.4)); await settle()
            check("a click shows 100% at that point", library.zoom.scale == 1 && library.zoom.center.x > 0.5 && library.zoom.center.y < 0.5)
            let kept = library.zoom.center
            arrow(NSRightArrowFunctionKey); await settle()
            check("the next photo shows the same part", library.zoom.scale == 1 && library.zoom.center == kept)
            press("z"); await settle()
        }
        press("p"); await settle()
        _ = await wait(15) { self.library.current.flatMap { self.library.pictures[$0.id]?.peaking } != nil }
        check("Focus peaking", library.showsPeaking && library.current.flatMap { library.pictures[$0.id]?.peaking } != nil)
        await pictureIfAsked("single-peaking")
        press("p"); await settle()
        press("j"); await settle()
        _ = await wait(15) { self.library.current.flatMap { self.library.pictures[$0.id]?.clipping } != nil }
        check("Show clipping", library.editor.clipping.isShown && library.current.flatMap { library.pictures[$0.id]?.clipping } != nil)
        await pictureIfAsked("single-clipping")
        press("j"); await settle()
        check("and off again", !library.editor.clipping.isShown)
        library.select(ids(2..<3)[0]); await settle()
        let old = library.current!.marks, new = old.stars == 4 ? 1 : 4
        press("\(new)"); await settle()
        check("a mark moves on in Single", library.photo(at: 2).marks.stars == new && library.current?.id == ids(3..<4)[0])
        press("z", .command); await settle()
        check("Cmd+Z takes it back and shows that photo", library.photo(at: 2).marks == old && library.current?.id == ids(2..<3)[0])
        press("\u{1b}"); await settle()
        check("Esc goes back to the grid, with the photo selected", library.mode == .grid && library.selection == [ids(2..<3)[0]])

        // Compare
        let five = ids(1..<6)
        library.select(five[0]); library.extend(to: five[4]); await settle()
        press("3", .command); await settle()
        check("Compare: the first selected photo is the favorite, the second the challenger",
              library.mode == .compare && library.favorite?.id == five[0] && library.challenger?.id == five[1] && panes.count == 2)
        arrow(NSRightArrowFunctionKey); await settle()
        check("Next changes only the challenger", library.favorite?.id == five[0] && library.challenger?.id == five[2])
        press("f"); await settle()
        check("Make favorite puts the challenger on the left", library.favorite?.id == five[2] && library.challenger?.id == five[3])
        _ = await wait(15) { areSharp }
        await pictureIfAsked("compare")
        if let view = pane(five[3]) {
            click(view, CGPoint(x: 0.6, y: 0.6)); await settle()
            view.pan(by: CGSize(width: 40, height: 30)); await settle()
            check("both are zoomed in at the same place", library.zoom.scale == 1 && Set(panes.map(\.placeForTest)).count == 1)
            _ = await wait(15) { areSharp }
            await pictureIfAsked("compare-100")
        }
        let marked = library.challenger!.marks
        let stars = marked.stars == 3 ? 2 : 3 // one that changes something
        press("\(stars)"); await settle()
        check("a mark goes to the challenger and moves on", library.photos.first { $0.id == five[3] }?.marks.stars == stars
              && library.challenger?.id == five[4] && library.favorite?.id == five[2])
        press("z", .command); await settle()
        check("Cmd+Z takes it back", library.photos.first { $0.id == five[3] }?.marks == marked && library.challenger?.id == five[3])
        if let view = pane(five[2]) {
            click(view); await settle()
            check("a click on the favorite chooses it for marks", library.selection == [five[2]] && library.favorite?.id == five[2])
            let stars = library.favorite?.marks.stars == 5 ? 4 : 5
            press("\(stars)"); await settle()
            check("a mark on the favorite changes neither side", library.favorite?.marks.stars == stars && library.challenger?.id == five[3])
            press("z", .command); await settle()
        }
        library.filter.showsRejected = false; await settle()
        library.select(library.challenger?.id); await settle()
        let gone = library.challenger?.id
        if library.challenger?.marks.rejected == false {
            press("x"); await settle()
            check("a rejected challenger makes room for another", library.challenger?.id != gone && library.challenger != nil && library.favorite?.id == five[2])
            press("z", .command); await settle()
        }
        library.filter.showsRejected = true; await settle()

        // Survey
        press("4", .command); await settle()
        check("Survey shows the five photos", library.mode == .survey && Set(library.survey.map(\.id)) == Set(five) && panes.count == 5)
        library.zoom.set(nil)
        _ = await wait(15) { areSharp }
        await pictureIfAsked("survey-5")
        let all = library.counts.all
        library.removeFromSurvey(five[1]); await settle()
        check("Remove from survey takes one out of the view, not out of the library",
              library.survey.count == 4 && library.counts.all == all && library.photos.first { $0.id == five[1] }?.marks.removed == false)
        library.zoom.set(1); await settle()
        check("all four show the same part", Set(panes.map(\.placeForTest)).count == 1)
        _ = await wait(20) { areSharp }
        check("full detail arrives in all four", areSharp)
        describe()
        await pictureIfAsked("survey-100")
        press("1", .command); await settle()
        check("back in the grid the four are selected", library.mode == .grid && library.selection == Set(five).subtracting([five[1]]))
        check("every photo is as it was before", marks() == before)
        await prepare()
    }

    // MARK: filters, tags, removal

    func filters() async {
        await prepare()
        guard library.shown.count > 12 else { return check("enough photos for the filters", false) }
        let before = marks(), all = library.photos.filter { !$0.marks.removed }
        var steps = 0

        // tags
        library.select(library.photo(at: 0).id); library.extend(to: library.photo(at: 3).id); await settle()
        press("t", .command); await pause(0.2)
        await type("harbor x3"); press("\r"); await settle(); steps += 1
        check("typing a tag gives it to all four, and marks nothing", (0..<4).allSatisfy { library.photo(at: $0).marks.tags.contains("harbor x3") }
              && (0..<4).allSatisfy { k in all.first { $0.id == library.photo(at: k).id }!.marks.stars == library.photo(at: k).marks.stars })
        check("it is among the last ones used", library.recentTags.first == "harbor x3")
        check("the keys belong to the photos again", window.firstResponder === grid)
        library.tag("HARBOR X3", false); await settle(); steps += 1
        check("other capitals mean the same tag; taken away again", (0..<4).allSatisfy { !library.photo(at: $0).marks.tags.contains("harbor x3") })
        press("z", .command); await settle(); steps -= 1
        check("Cmd+Z brings the tag back to all four", (0..<4).allSatisfy { library.photo(at: $0).marks.tags.contains("harbor x3") })
        library.select(library.photo(at: 1).id); library.tag("one only", true); await settle(); steps += 1
        library.extend(to: library.photo(at: 5).id); press("t", .command); await pause(0.2); await type("har")
        await pictureIfAsked("tags")
        press("\u{1b}"); await settle()

        // each kind of filter, against the plain rule
        let some = all[all.count / 2]
        func tryOut(_ name: String, _ change: (inout Filter) -> Void, _ rule: @escaping (Photo) -> Bool) async {
            var filter = Filter()
            filter.showsRejected = true
            library.filter = filter
            await pause(0.15)
            change(&filter)
            let wanted = library.photos.filter { !$0.marks.removed && rule($0) }.map(\.id)
            let shown = await time({ library.filter = filter }) { self.filled || wanted.isEmpty }
            check("\(name): \(wanted.count) of \(all.count) photos, on the screen after \(shown.map { text($0) } ?? "?") ms",
                  library.shown.map { library.photos[$0].id } == wanted && library.counts.shown == wanted.count)
        }
        await tryOut("file name", { $0.text = String(some.name.dropLast(5)); $0.place = .name }) { Filter.folded($0.name).contains(Filter.folded(String(some.name.dropLast(5)))) }
        await tryOut("text anywhere", { $0.text = "harbor" }) { $0.marks.tags.contains("harbor x3") }
        await tryOut("at least 3 stars", { $0.stars = 3 }) { $0.marks.stars >= 3 }
        await tryOut("no color label", { $0.labels = [0] }) { $0.marks.label == .none }
        await tryOut("not edited", { $0.edited = false }) { !$0.edited }
        await tryOut("not exported", { $0.exported = false }) { !$0.exported }
        for field in Filter.Field.allCases {
            let value = field.value(some)
            await tryOut(field.rawValue.lowercased() + " \(field.shown(value))", { $0.toggle(value, field) }) { field.value($0) == value }
        }

        // with the keys, and with the bar open
        library.filter = Filter()
        library.filter.showsRejected = true
        press("f", .command); await pause(0.25)
        await type("harbor 3")
        check("typing into the search field filters, and marks nothing", library.filter.text == "harbor 3" && library.counts.shown == 4)
        await pictureIfAsked("filter-text")
        press("\r"); await settle()
        check("after Return the keys belong to the photos", window.firstResponder === grid)
        library.openFilter = .attribute; library.filter.labels = [0]; await pause(0.2)
        await pictureIfAsked("filter-attribute")
        library.openFilter = .metadata; library.filter = Filter(); library.filter.toggle(some.camera.isEmpty ? Filter.unknown : some.camera, .camera); await pause(0.2)
        await pictureIfAsked("filter-metadata")
        library.isNaming = true; await pause(0.25)
        await type("Test album")
        await pictureIfAsked("album-name")
        press("\r"); await settle(); let kept = library.filter
        check("typing a name saves the filters as a smart album", library.albums["Test album"] == kept && !library.isNaming && window.firstResponder === grid)
        library.openFilter = .location; library.filter = Filter(); await pause(0.2)
        await pictureIfAsked("filter-location")
        library.openAlbum("Test album"); await settle()
        check("a smart album brings its filters back", library.filter == kept && library.album == "Test album")
        library.saveAlbum("Another"); library.deleteAlbum("Another")
        check("albums can be deleted", library.albums.names == ["Test album"])
        library.filter.text = "nothing has this name"; await pause(0.2)
        check("nothing matches", library.counts.shown == 0 && library.current == nil)
        await pictureIfAsked("filter-nothing")
        library.openFilter = nil

        // removal
        await prepare()
        let three = ids(2..<5), next = library.photo(at: 5).id, count = library.counts.all
        library.select(three[0]); library.extend(to: three[2]); await settle()
        press("\u{7f}"); await settle(); steps += 1
        check("Delete takes three photos out of the library", library.counts.all == count - 3 && library.removed == (3, 0)
              && three.allSatisfy { library.place(of: $0) == nil } && library.current?.id == next)
        check("and leaves their files alone", three.allSatisfy { id in FileManager.default.fileExists(atPath: library.photos.first { $0.id == id }!.path) })
        await pictureIfAsked("removed")
        press("z", .command); await settle(); steps -= 1
        check("Cmd+Z brings them back and selects them", library.counts.all == count && library.selection == Set(three) && library.removed == (0, 0))
        for _ in 0..<steps { press("z", .command); await settle() }
        library.deleteAlbum("Test album")
        check("Cmd+Z \(steps) times: every photo is as it was before",
              marks().components(separatedBy: "last tags").first == before.components(separatedBy: "last tags").first)
        await prepare()
    }

    // MARK: how fast

    private func toSharp() async { _ = await wait(25) { areSharp } }

    func speed() async {
        await prepare()
        guard library.shown.count > 200 else { return check("enough photos to measure", false) }
        if options["--speed"] == "detail" { library.show(.single); return await detail() }
        // the next photo
        library.select(library.photo(at: 20).id)
        library.show(.single); await toSharp(); await pause(0.5)
        for (name, gap) in [("one every 0.7 s", 0.7), ("three a second", 0.33), ("eight a second", 0.12)] {
            var times: [Double] = [], late = 0
            frames = []; lastTime = 0; recording = true
            for _ in 0..<30 {
                let began = CACurrentMediaTime()
                guard let place = library.current.flatMap({ library.place(of: $0.id) }) else { break }
                let next = library.photo(at: place + 1).id
                if let ms = await time({ arrow(NSRightArrowFunctionKey) }, within: 3, until: { self.pane(next)?.isSharp == true }) { times.append(ms) } else { late += 1 }
                await pause(max(0, gap - (CACurrentMediaTime() - began)))
            }
            recording = false
            say("Single, next photo, \(name): key to the screen \(spread(times))" + (late > 0 ? ", \(late) not within 3 s" : ""))
        }

        await detail()
        // from one to the next while zoomed in
        library.select(library.photo(at: 60).id); library.zoom.set(1); await toSharp(); await pause(3)
        var ready: [Double] = []
        for _ in 0..<15 {
            guard let place = library.current.flatMap({ library.place(of: $0.id) }) else { break }
            let next = library.photo(at: place + 1).id
            if let ms = await time({ arrow(NSRightArrowFunctionKey) }, within: 20, until: { self.pane(next)?.isSharp == true }) { ready.append(ms) }
            await pause(2.5)
        }
        say("100%, next photo every 2.5 s: full detail \(spread(ready))")
        library.zoom.set(nil); await settle()
        if let ms = await time({ press("p") }, until: { self.library.current.flatMap { self.library.pictures[$0.id]?.peaking } != nil }) {
            say("Focus peaking: \(text(ms)) ms"); press("p"); await settle()
        }
        say("memory after Single: \(memory())")

        // linked zoom
        for count in [2, 4, 8] {
            library.show(.grid); library.select(library.photo(at: 100).id); library.extend(to: library.photo(at: 99 + count).id); await settle()
            for mode in count == 2 ? [Library.Mode.compare, .survey] : [.survey] {
                library.show(mode); await toSharp()
                library.zoom.set(1); await toSharp(); await pause(0.3)
                let detail = areSharp ? "" : " (NOT ALL SHARP)"
                for (name, move) in [("panning", { (t: Double) in self.library.zoom.set(1, center: CGPoint(x: 0.5 + 0.3 * sin(t * 2), y: 0.5 + 0.3 * cos(t * 1.3))) }),
                                     ("zooming", { (t: Double) in self.library.zoom.set(0.55 - 0.45 * cos(t * 2.2), center: CGPoint(x: 0.45, y: 0.55)) })] {
                    frames = []; lastTime = 0; recording = true
                    let begin = CACurrentMediaTime()
                    perFrame = { link in move(link.targetTimestamp - begin) }
                    await pause(4)
                    perFrame = nil; recording = false
                    linked("\(mode.rawValue) with \(panes.count) photos, \(name)\(detail)")
                }
                library.zoom.set(nil)
                say("  memory: \(memory())")
                library.show(.grid); library.select(library.photo(at: 100).id); library.extend(to: library.photo(at: 99 + count).id); await settle()
            }
        }
        await prepare()
    }

    /// How long 100 % takes for each camera.
    private func detail() async {
        let samples = Dictionary(grouping: library.photos, by: \.camera).sorted { $0.key < $1.key }
        for (k, (camera, all)) in samples.enumerated() where all.count > 3 * k + 2 {
            let photos = Array(all.dropFirst(3 * k)) // far from the last one, so that it is not prepared yet
            library.zoom.set(nil)
            library.pictures.forgetAll()
            library.select(photos[1].id); await toSharp(); await pause(1.5)
            let data = Engine.preview(photos[1].path, atLeast: 1_000_000)
            let own = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                .map { max($0.width, $0.height) } ?? 0
            let isEnough = own >= max(photos[1].width, photos[1].height) * 9 / 10
            let source = isEnough ? "camera’s picture" : "engine, camera’s picture has \(own) pixels"
                + (library.pictures[photos[1].id]?.isComplete == true ? ", so it was made before" : "")
            let ms = await time({ press("z") }, within: 25, until: { self.areSharp && self.library.zoom.scale == 1 })
            say("100%, \(camera.isEmpty ? "unknown camera" : camera), \(photos[1].width) x \(photos[1].height) (\(source)): full detail after \(ms.map { text($0) } ?? "more than 25,000") ms")
        }
    }

    private func linked(_ name: String) {
        let ms = frames.map { $0.time * 1000 }, usual = (frames.map(\.length).min() ?? 0) * 1000
        guard !ms.isEmpty else { return }
        say("\(name): \(ms.count) frames of \(text(usual, 1)) ms, \(ms.filter { $0 > usual * 1.5 }.count) took longer, worst \(text(ms.max()!, 1)) ms")
    }

    /// Goes through the photos like a person does, and watches the memory.
    func culling(_ minutes: Double) async {
        await prepare()
        library.filter = Filter()
        library.select(library.photo(at: 0).id)
        let end = CACurrentMediaTime() + minutes * 60
        var round = 0, minute = 1, seen: Set<Int32> = [], made = 0
        drawn = []; onScreen = []
        func watch() {
            if CACurrentMediaTime() > end - (minutes - Double(minute)) * 60 { say("  after \(minute) min: \(memory())"); minute += 1 }
        }
        while CACurrentMediaTime() < end {
            library.show(.single); await settle()
            for k in 0..<24 where CACurrentMediaTime() < end {
                library.current.map { _ = seen.insert($0.id) }
                await pause(0.55)
                if k % 6 == 2 { press("z"); await pause(1.2); press("z"); await pause(0.2) }
                if k % 12 == 7 { press("p"); await pause(0.8); press("p") }
                press(["3", "x", "1", "4", "2", "5"][(k + round) % 6]); made += 1
                await pause(0.15)
                watch()
            }
            guard let id = library.current?.id, let place = library.place(of: id) else { break }
            library.show(.grid); await settle()
            library.extend(to: library.photo(at: min(place + 4, library.shown.count - 1)).id)
            press("3", .command); await pause(0.8)
            press("z"); await pause(1)
            for key in ["f", "2", "x"] { press(key); await pause(0.8) }
            press("4", .command); await pause(1.2); press("z"); await pause(0.4); watch()
            press("1", .command); await pause(0.3)
            library.tag(["harbor", "family", "to print"][round % 3], true)
            library.filter.stars = 3; await pause(0.6); library.filter = Filter(); await pause(0.3)
            // on behind these, or from the start again
            let last = library.shown.count - 1
            library.select(library.photo(at: place + 8 < last - 30 ? place + 8 : 0).id)
            round += 1
            watch()
        }
        say("culling for \(text(minutes)) min: \(seen.count) photos seen large, \(made) marks, \(round) rounds of Compare and Survey; key to the screen, about: \(spread(onScreen))")
        say("memory at the end of it: \(memory())")
        library.show(.grid)
        await pause(1)
        say("back in the grid: \(memory())")
    }

    /// The last thing before the app is killed.
    func lastChanges() async {
        await prepare()
        library.select(library.photo(at: 10).id); library.extend(to: library.photo(at: 14).id)
        library.tag("kept for good", true)
        library.filter = Filter()
        library.filter.toggle(library.photo(at: 3).camera, .camera)
        library.saveAlbum("From before the crash")
        library.filter = Filter()
        press("5"); await pause(0.3)
        await lastEdit()
    }
}
