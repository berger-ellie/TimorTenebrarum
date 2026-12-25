/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit

/// Stacks, similar shots, names for the color labels, the photo as the camera made it, and new names during an import.
extension SelfTest {
    private func ids(_ range: Range<Int>) -> [Int32] { range.map { library.photo(at: $0).id } }
    private var shownIds: [Int32] { (0..<library.shown.count).map { library.photo(at: $0).id } }
    private func stack(_ id: Int32) -> Int32 { library.photo(with: id)!.marks.stack }
    private func words(_ id: Int32) -> String { library.stackPlaces[id]?.words ?? "no stack" }
    private var esc: String { "\u{1b}" }

    func stacking() async {
        library.filter = Filter()
        library.movesOn = false
        library.show(.grid)
        await go(.culling)
        guard library.shown.count > 14 else { return check("enough photos", false) }
        let before = marks(), all = shownIds, some = Array(all[2..<7])
        var steps = 0
        func undone() async { while steps > 0 { press("z", .command); await settle(); steps -= 1 } }

        library.select(some[0]); library.extend(to: some[4]); await settle()
        press("g", .command); await settle(); steps += 1
        let top = some[0]
        check("Cmd+G: five photos take one place", library.shown.count == all.count - 4 && some.allSatisfy { stack($0) == top } && words(top) == "Stack of 5")
        check("the one on top is selected, and the others are counted: \(library.counts)", library.selection == [top] && library.current?.id == top && library.counts.inside == 4)
        check("the grid says so: \(grid.cellForTest?.accessibilityLabel() ?? "")", grid.cellForTest?.accessibilityLabel()?.contains("Stack of 5, closed") ?? false)
        await pictureIfAsked("stacks-closed")
        check("for a rename they all count", Set(library.toRename.map(\.id)) == Set(all) && library.toRename.map(\.id) == library.photos.filter { all.contains($0.id) }.map(\.id))
        check("for an export the inner ones are missing, and one is told", library.countInside(selected: false) == 4 && library.countInside(selected: true) == 4 && library.allShown.count == all.count - 4)

        press("s"); await settle()
        check("S opens it: every photo is where it was", shownIds == all && words(top) == "Top of 5" && words(some[2]) == "3 of 5" && library.counts.inside == 0)
        await pictureIfAsked("stacks-open")
        library.select(some[3]); await settle()
        press("t"); await settle(); steps += 1
        check("T puts another one on top, and the stack stays open", some.allSatisfy { stack($0) == some[3] } && words(some[3]) == "Top of 5" && shownIds == all)
        press("s"); await settle()
        check("S closes it: the new one is there, in the same place", library.place(of: some[3]) == 2 && library.current?.id == some[3] && library.shown.count == all.count - 4)
        func stars() -> [Int] { some.map { library.photo(with: $0)!.marks.stars } }
        var wanted = stars()
        wanted[3] = 4
        press("4"); await settle(); steps += 1
        check("stars go to the one on top only", stars() == wanted)
        press("x"); await settle(); steps += 1
        check("Reject: the next photo of the stack is there instead", library.current.map { some.contains($0.id) && $0.id != some[3] } ?? false && library.place(of: library.current!.id) == 2 && words(library.current!.id) == "Stack of 4")
        press("z", .command); await settle(); steps -= 1
        check("and back", library.current?.id == some[3] && words(some[3]) == "Stack of 5")
        func label() -> NSPoint { grid.cellForTest?.stackLabel.map { NSPoint(x: $0.midX, y: $0.midY) } ?? .zero }
        if let cell = grid.cellForTest {
            click(label(), in: cell); await settle()
            check("a click on its label opens it", library.stackPlaces[some[3]]?.isOpen ?? false)
            click(label(), in: grid.cellForTest ?? cell); await settle()
            check("and closes it", library.stackPlaces[some[3]]?.isOpen == false)
        } else { check("the cell is on screen", false) }

        // the large views are about the photos inside
        library.show(.compare); await settle()
        check("Compare with a closed stack is about its photos", library.scope == some && library.favorite != nil && library.challenger != nil)
        library.show(.survey); await settle()
        check("Survey too", library.survey.map(\.id) == some)
        await pictureIfAsked("stacks-survey")
        library.select(some[1]); press("t"); await settle(); steps += 1
        check("T works there as well", some.allSatisfy { stack($0) == some[1] })
        press(esc); await settle()
        check("back in the grid it is closed again, with the new one on top", library.mode == .grid && library.current?.id == some[1] && words(some[1]) == "Stack of 5" && library.selection == [some[1]])

        // versions
        var new: [Photo]?
        library.onMade = { new = $0 }
        press("d", .command); _ = await wait(20) { new != nil }; await settle()
        library.onMade = { _ in }
        check("a new version of the one on top opens the stack, so that one sees it", new?.count == 1 && library.current?.id == new?[0].id && library.stackPlaces[new?[0].id ?? 0]?.words == "3 of 6")
        press("z", .command); await settle()

        // more and fewer
        library.openAllStacks(false); await settle()
        library.select(some[1]); library.toggle(all[9]); library.toggle(all[10]); await settle()
        press("g", .command); await settle(); steps += 1
        check("a closed stack and two more photos make one", words(some[1]) == "Stack of 7" && stack(all[9]) == some[1] && library.selection == [some[1]])
        press("s"); await settle()
        library.select(all[9]); await settle()
        library.takeOut(); await settle(); steps += 1
        check("one is taken out", words(some[1]) == "Top of 6" && library.stackPlaces[all[9]] == nil && library.current?.id == all[9])
        // the import may have given stars to some of them, and the one with the most is next
        let others = (some + [all[10]]).filter { $0 != some[1] }, most = others.map { library.photo(with: $0)!.marks.stars }.max()
        let next = others.first { library.photo(with: $0)!.marks.stars == most }!
        library.select(some[1]); await settle(); library.takeOut(); await settle(); steps += 1
        check("the top one leaves, and the one with the most stars is on top", stack(some[1]) == 0 && others.allSatisfy { stack($0) == next })
        press("s"); await settle()
        library.select(next); await settle()
        library.removeSelected(); await settle(); steps += 1
        check("removed from the library: the others keep their stack", library.current.map { others.contains($0.id) } ?? false && library.stackPlaces[library.current!.id]?.count == 4)
        press("G", [.command, .shift]); await settle(); steps += 1
        check("Shift+Cmd+G: no stack any more, and nothing is lost", library.stackPlaces.isEmpty && library.shown.count == all.count - 1)
        let count = steps
        await undone()
        check("\(count) undos, and everything is as before", marks() == before && library.stackPlaces.isEmpty && shownIds == all)

        // filters
        library.select(some[0]); library.extend(to: some[4]); press("g", .command); await settle(); steps += 1
        library.select(all[1]); library.extend(to: all[12]); press("5"); await settle(); steps += 1
        library.filter.stars = 5; await settle()
        check("a filter leaves one photo of a stack: it looks like any other", library.stackPlaces.isEmpty && library.place(of: some[0]) != nil)
        await undone()
        library.filter = Filter(); await settle()

        await namingLabels(some[0])
        await showingOriginal()

        // for the next start
        library.select(all[2]); library.extend(to: all[4]); press("g", .command); await settle()
        library.setLabelNames([Photo.Label.green.rawValue: "To the client"])
        library.movesOn = true
        await pause(0.5)
        try? "\(all[2...4].map { "\($0)" }.joined(separator: " "))".write(toFile: out + "/stack.txt", atomically: true, encoding: .utf8)
    }

    /// After a restart, with the file that the run before has left.
    func stackAfterRestart(_ file: String) async {
        let ids = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: " ").compactMap { Int32($0) }
        check("the stack is there after a restart, and closed", ids.count == 3 && ids.allSatisfy { library.photo(with: $0)?.marks.stack == ids[0] } && library.stackPlaces[ids[0]]?.words == "Stack of 3")
        check("the name of the color too: \(library.words(for: .green))", library.words(for: .green) == "To the client (green)")
    }

    private func namingLabels(_ id: Int32) async {
        library.select(id); await settle()
        library.setLabelNames([:])
        check("a color is called by its name", library.words(for: .red) == "Red label" && library.name(of: .red) == "Red")
        library.isNamingLabels = true; await pause(0.3)
        await type("To the client"); press("\t"); await pause(0.1); await type("Ask  Kari")
        await pictureIfAsked("labels-naming")
        press("\r"); await pause(0.2)
        check("two get names: \(library.labelNames)", library.labelNames == [1: "To the client", 2: "Ask Kari"] && !library.isNamingLabels)
        library.mark(.label(.red)); await settle()
        library.filter.labels = [1, 3]; library.openFilter = .attribute; await settle()
        let words = library.filter.parts { library.words(for: Photo.Label(rawValue: $0)!) }.map(\.words)
        check("the filters use them: \(words)", words == ["To the client (red)", "Green label"])
        let menu = NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "Photo" }
        menu?.update()
        check("and the menu", menu?.items.contains { $0.title == "To the client (red)" } ?? false)
        await pictureIfAsked("labels-named")
        library.filter = Filter(); library.openLocation = .town; library.openFilter = .location; await settle()
        await pictureIfAsked("places")
        library.openFilter = nil; library.openLocation = .folder; await settle()
        press("z", .command); await settle()
        library.setLabelNames([:])
    }

    private func showingOriginal() async {
        guard let edited = library.allShown.first(where: \.edited) else { return say("        no edited photo for Show original") }
        library.select(edited.id); library.show(.single)
        guard await wait(20, until: { pane(edited.id)?.isSharp ?? false }) else { return check("the edited photo is on screen", false) }
        let now = library.pictures[edited.id]?.small?.surface
        press("o")
        check("O shows the photo as the camera made it", await wait(10) { library.showsOriginal && library.visiblePictures[edited.id]?.small != nil } && library.visiblePictures[edited.id]?.small?.surface !== now)
        await pictureIfAsked("original")
        press("o"); await settle()
        check("and O again with the changes", !library.showsOriginal && library.visiblePictures[edited.id]?.small?.surface === now)
        press("o"); await settle(); arrow(NSRightArrowFunctionKey); await settle()
        check("the next photo has its changes", !library.showsOriginal)
        library.show(.grid); await settle()
    }

    /// Finds similar shots, and says how different neighbors are, to see whether the limit is right.
    func findingSimilar() async {
        library.filter = Filter()
        library.show(.grid)
        await go(.culling)
        let before = marks(), all = library.shown.count
        library.select(library.photo(at: 0).id)
        let begin = CACurrentMediaTime()
        library.startStacking()
        guard let finder = library.finder else { return check("similar shots are looked for", false) }
        _ = await wait(120) { !finder.isLooking }
        func result() -> String { "\(finder.found.count) stacks with \(finder.found.joined().reduce(0) { $0 + $1.photos.count }) photos" }
        say("        \(all) photos, 10 seconds apart: \(result()) after \(text((CACurrentMediaTime() - begin) * 1000)) ms")
        let grouped = finder.found.joined().flatMap(\.photos).map(\.id)
        check("the grid shows which photos would be stacked", Set(library.found.keys) == Set(grouped) && library.found.values.allSatisfy { $0.stack == 0 })
        await pictureIfAsked("similar")
        for (seconds, words) in StackFinder.pauses {
            finder.pause = seconds; _ = await wait(120) { !finder.isLooking }
            say("        \(words): \(result()), of \(finder.found.map(\.count).sorted(by: >).prefix(12).map(String.init).joined(separator: ", "))")
        }
        finder.mustLookAlike = false; _ = await wait(20) { !finder.isLooking }
        say("        5 minutes, whatever they look like: \(result())")
        finder.mustLookAlike = true; finder.pause = 10; _ = await wait(20) { !finder.isLooking }
        // neighbors, by how different they are
        let shots = Stacks.shots(of: library.allShown, in: library.photos), prints = shots.map { StackFinder.print(of: $0.photo) }
        var pairs: [(difference: Float, seconds: Double, place: Int)] = []
        for k in shots.indices.dropLast() {
            let seconds = shots[k + 1].taken.timeIntervalSince(shots[k].taken)
            if seconds <= 60, let d = StackFinder.difference(prints[k], prints[k + 1], limit: 9) { pairs.append((d, seconds, k)) }
        }
        pairs.sort { $0.difference < $1.difference }
        say("        neighbors within a minute, how different: " + pairs.map { String(format: "%.2f", $0.difference) }.joined(separator: " "))
        if options["--pictures"] != nil { sheet(pairs.map { (shots[$0.place].photo, shots[$0.place + 1].photo, String(format: "%.2f, %.0f s", $0.difference, $0.seconds)) }) }
        let stacks = finder.found.count, photos = finder.found.joined().reduce(0) { $0 + $1.photos.count }
        library.stackFound(); await settle()
        check("nothing is only proposed any more", library.found.isEmpty)
        if stacks > 0 {
            check("they are stacked, all closed", Set(library.stackPlaces.values.map(\.stack)).count == stacks && library.shown.count == all - photos + stacks && library.counts.inside == photos - stacks)
            await pictureIfAsked("similar-stacked")
            press("z", .command); await settle()
        }
        check("one undo takes all of them back", library.stackPlaces.isEmpty && marks() == before && library.shown.count == all)
        library.startStacking(); await settle(); press(esc); await settle()
        check("Esc closes the strip, and nothing has changed", library.finder == nil && marks() == before)
    }

    /// Pairs of photos side by side, small, to judge by eye.
    private func sheet(_ pairs: [(Photo, Photo, String)]) {
        let shown = pairs.count > 24 ? stride(from: 0, to: pairs.count, by: max(1, pairs.count / 24)).map { pairs[$0] } : pairs
        let columns = 4, w = 330, h = 182, rows = (shown.count + columns - 1) / columns
        guard rows > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: columns * w, pixelsHigh: rows * h, bitsPerSample: 8, samplesPerPixel: 4,
                                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.black.setFill()
        NSRect(x: 0, y: 0, width: columns * w, height: rows * h).fill()
        for (k, pair) in shown.enumerated() {
            let x = Double(k % columns * w), y = Double((rows - 1 - k / columns) * h)
            for (side, photo) in [pair.0, pair.1].enumerated() {
                guard case .image(let image) = Decoder.picture(of: photo, pixels: 160) else { continue }
                NSImage(cgImage: image, size: .zero).draw(in: NSRect(x: x + Double(side) * 162, y: y + 18, width: Double(image.width), height: Double(image.height)))
            }
            (pair.2 as NSString).draw(at: NSPoint(x: x + 2, y: y + 2), withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.white])
        }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.7])?.write(to: URL(fileURLWithPath: out + "/pairs.jpg"))
    }

    /// Import a folder with copies, and give them names while they arrive.
    func renamingImport(_ folder: String) async {
        func files() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        let before = files(), old = library.photos.count
        var outcome: Renamer.Outcome?
        library.onRenamed = { outcome = $0 }
        library.importFolder(folder)
        library.renameImport()
        guard let model = library.renaming else { return check("the window for names is there at once", false) }
        check("the window for names is there at once", model.isImport && !model.isComplete)
        _ = await wait(5) { window.attachedSheet != nil }
        model.pattern = .usual
        model.job = "Harbor"
        _ = await wait(20) { model.photos.count > 0 && model.isCurrent }
        await pictureIfAsked("import-names")
        check("names before the import is done: \(model.plan.rows.first?.new ?? "none")", model.plan.rows.first?.new.contains("Harbor") ?? false && files() == before)
        let wasRunning = !model.isComplete
        press("\r", .command)
        _ = await wait(2) { model.isAgreed || outcome != nil || library.isRenaming }
        if wasRunning { check("agreed: it waits for the rest", model.isAgreed || model.isComplete) }
        _ = await wait(120) { outcome != nil }
        library.onRenamed = { _ in }
        await settle()
        let new = library.photos.count - old, named = files().filter { $0.contains("Harbor") }.count
        check("\(new) photos were imported, and \(named) files have new names: \(outcome?.words ?? "")", outcome?.failure == nil && new > 0 && named >= new && library.renaming == nil)
        await pause(0.6)
        await pictureIfAsked("import-renamed")
        outcome = nil
        library.onRenamed = { outcome = $0 }
        press("z", .command); _ = await wait(60) { outcome != nil }
        library.onRenamed = { _ in }
        check("undo gives the old names back", files() == before)
        // once more, now that nothing is new
        library.importFolder(folder)
        library.renameImport()
        check("nothing new: the window closes by itself", await wait(60) { library.renaming == nil && library.importing?.finished ?? false })
        check("and no name has changed", files() == before)
    }
}
