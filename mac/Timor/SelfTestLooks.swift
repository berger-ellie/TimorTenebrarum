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

/// Copy look, Paste look and Reset all.
extension SelfTest {
    /// What was changed in every photo, by its number.
    func allLooks() -> [Int32: String] { Dictionary(uniqueKeysWithValues: library.photos.map { ($0.id, library.engine.copyLook(of: $0.id)) }) }

    func applied(_ act: () -> Void, _ seconds: Double = 60) async -> (news: Library.Applying, seconds: Double)? {
        var result: Library.Applying?
        library.onPasted = { result = $0 }
        let start = CACurrentMediaTime()
        act()
        _ = await wait(seconds) { result != nil }
        library.onPasted = { _ in }
        await pause(0.2)
        return result.map { ($0, CACurrentMediaTime() - start - 0.2) }
    }

    private func select(_ places: [Int]) {
        library.select(library.photo(at: places[0]).id)
        for place in places.dropFirst() { library.toggle(library.photo(at: place).id) }
    }

    func pastingLooks() async {
        library.filter = Filter()
        library.show(.grid)
        await go(.culling)
        guard library.shown.count >= 9 else { return check("enough photos", false) }
        let ids = library.shown.map { library.photos[$0].id }
        library.select(ids[0])
        await go(.adjust)
        guard await ready() else { return check("a photo is open", false) }
        let start = editor.opened!.start
        editor.change { $0 = start }; await settle()
        press("C", [.command, .shift]); await settle()
        check("a photo without changes: nothing to paste", library.look?.changed == 0 && !library.canPaste)

        // something in most panels
        editor.change { $0[TT_EXPOSURE] = 0.7; $0[TT_CONTRAST] = 20 }
        editor.use(Editor.lights[3])
        editor.change { $0[TT_VIBRANCE] = 40 }
        editor.use(.fixed(1, 1)); editor.setCropping(false)
        editor.change { $0[TT_STRAIGHTEN] = 4 }
        await settle(); _ = await ready()
        press("C", [.command, .shift]); await settle()
        let panels = Editor.Panel.allCases.filter { (library.look?.panels ?? 0) & $0.bit != 0 }
        check("copied from \(library.look?.name ?? "nothing"): \(panels.map(\.rawValue).joined(separator: ", ")), without Frame", panels == [.whiteBalance, .light, .color]
              && library.look!.changed & Editor.Panel.frame.bit != 0)
        await pictureIfAsked("looks-copied")

        // to some photos in Culling
        await go(.culling)
        select([3, 4, 6]); await pause(0.5)
        let before = allLooks(), small = library.thumbnails[ids[3]]
        guard let paste = await applied({ press("V", [.command, .shift]) }) else { return check("pasting ends", false) }
        check("pasted to \(paste.news.changed) of \(paste.news.total) photos in \(text(paste.seconds, 2)) s", paste.news.changed == 3 && paste.news.problems.isEmpty)
        var after = allLooks()
        check("they have its light, white and color, and not its frame", [3, 4, 6].allSatisfy { k in
            let look = after[ids[k]]!
            return look.contains("exposure=0.699") && look.contains("vibrance=40") && look.contains("temperature=2850") && !look.contains("straighten") && !look.contains("crop")
        })
        check("no other photo has changed", ids.filter { before[$0] != after[$0] }.count == 3)
        check("the grid knows that they are edited", [3, 4, 6].allSatisfy { library.photo(at: $0).edited })
        func image(_ entry: Thumbnails.Picture?) -> CGImage? { if case .image(let image)? = entry { image } else { nil } }
        check("the small pictures are new", await wait(20) { image(library.thumbnails[ids[3]]) !== image(small) })
        await pause(0.5)
        await pictureIfAsked("looks-pasted")
        _ = await applied { press("z", .command) }
        check("one undo takes it from all of them", allLooks() == before && [3, 4, 6].allSatisfy { !library.photo(at: $0).edited })
        _ = await applied { press("Z", [.command, .shift]) }
        check("and redo gives it back", allLooks() == after)

        // reset
        _ = await applied { press("R", [.command, .shift]) }
        check("Reset all: the selected photos are as they were at first", [3, 4, 6].allSatisfy { allLooks()[ids[$0]]!.isEmpty } && allLooks()[ids[0]] == after[ids[0]])
        await pictureIfAsked("looks-reset")
        _ = await applied { press("z", .command) }
        check("one undo brings all of it back", allLooks() == after)

        // in Adjust: more photos from the row, and the open one changes too
        library.select(ids[1])
        await go(.adjust); _ = await ready()
        func click(_ k: Int, _ keys: NSEvent.ModifierFlags = []) async {
            guard let box = library.strip.box(of: ids[k]) else { return check("photo \(k) is in the row", false) }
            let place = library.strip.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
            mouse(.leftMouseDown, place, keys); mouse(.leftMouseUp, place, keys); await settle()
        }
        await click(3, .shift)
        check("Shift and a click select up to there, and the photo stays open", library.selection == Set([ids[1], ids[2], ids[3]]) && editor.photo?.id == ids[1])
        await click(2, .command); await click(5, .command)
        check("Cmd and a click take one out and another one in", library.selection == Set([ids[1], ids[3], ids[5]]) && editor.photo?.id == ids[1])
        library.look?.panels |= Editor.Panel.frame.bit
        await pictureIfAsked("looks-selected")
        let old = editor.adjust, all = allLooks(), color = await brightnessOfColors()
        _ = await applied { press("V", [.command, .shift]) }
        _ = await ready()
        check("the open photo has it, with the frame", editor.adjust[TT_EXPOSURE] == 0.7 && editor.adjust[TT_STRAIGHTEN] == 4 && editor.shape == .fixed(1, 1) && !editor.isLocked)
        check("and one sees it", await brightnessOfColors() != color)
        check("so have the others", [3, 5].allSatisfy { allLooks()[ids[$0]]!.contains("straighten=4") })
        await pictureIfAsked("looks-in-adjust")
        // a step on top of it, and both back
        editor.set(TT_EXPOSURE, to: -1); await settle()
        press("z", .command); await settle(); _ = await ready()
        check("undo: first the slider", editor.adjust[TT_EXPOSURE] == 0.7)
        _ = await applied { press("z", .command) }
        _ = await ready()
        check("then the look", editor.adjust == old && allLooks() == all)
        after = allLooks()
        editor.set(TT_EXPOSURE, to: 1.5); await settle()
        _ = await applied { press("R", [.command, .shift]) }
        _ = await ready()
        check("Reset all with the photo open", editor.adjust == editor.opened!.start)
        _ = await applied { press("z", .command) }
        check("and back", editor.adjust[TT_EXPOSURE] == 1.5)
        press("z", .command); await settle()

        // without white balance, that of each photo stays
        library.select(ids[5]); await settle(); _ = await ready()
        editor.use(Editor.lights[1]); await settle()
        library.look?.panels &= ~(Editor.Panel.whiteBalance.bit | Editor.Panel.frame.bit)
        _ = await applied { library.pasteLook() }
        check("a panel that is left out stays as it was", editor.light == "Shade" && editor.adjust[TT_EXPOSURE] == 0.7)
        _ = await applied { library.pasteLook() }
        check("a second time there is nothing to do, and no step", library.applying?.changed == 0)
        press("z", .command); await pause(0.4)
        check("so undo is about the first time", editor.light == "Shade" && editor.adjust[TT_EXPOSURE] != 0.7)

        // away with everything
        library.selectAll(); await settle()
        _ = await applied { library.resetLooks() }
        check("everything is reset", allLooks().values.allSatisfy(\.isEmpty))
        await pause(1.5)
        await go(.culling)
    }

    /// Looks with a name.
    func savingLooks() async {
        library.filter = Filter()
        library.show(.grid)
        await go(.culling)
        guard library.shown.count >= 9 else { return check("enough photos", false) }
        let ids = library.shown.map { library.photos[$0].id }
        let file = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TIMOR_DATA_DIR"] ?? "/").appendingPathComponent("looks.json")
        for name in library.savedLooks.names { library.deleteLook(name) }
        let before = allLooks()

        library.select(ids[1])
        await go(.adjust)
        guard await ready() else { return check("a photo is open", false) }
        library.startSavingLook()
        check("a window opens", await wait(3) { popover != nil })
        await pictureIfAsked("saved-look-nothing", of: popover)
        check("a photo without changes has nothing to save", library.newLook?.changed == 0)
        library.openLooks = nil; await pause(0.5)

        editor.change { $0[TT_EXPOSURE] = 0.7; $0[TT_VIBRANCE] = 40; $0[TT_STRAIGHTEN] = 4 }
        await settle(); _ = await ready()
        library.startSavingLook()
        check("a window for the name, and one can type", await wait(3) { popover?.isKeyWindow ?? false })
        await type("Warm  evening ")
        await pictureIfAsked("saved-look", of: popover)
        press("\r")
        check("saved under its name: \(library.savedLooks.names)", await wait(2) { library.savedLooks.names == ["Warm evening"] } && library.openLooks == nil)
        check("with the panels that have changes, without Frame: \(library.savedLooks["Warm evening"]?.panels ?? [])", library.savedLooks["Warm evening"]?.panels == ["Light", "Color"])
        check("it is on the disk", SavedLooks(file)["Warm evening"] == library.savedLooks["Warm evening"])
        await pause(0.4)
        library.select(ids[2]); await settle(); _ = await ready()
        editor.setGray(true); await settle()
        library.startSavingLook(); check("a second one", library.saveLook("Gray"))
        await pause(0.4)

        await go(.culling)
        select([3, 4, 6]); await pause(0.3)
        library.openLooks = .list
        check("the list of looks", await wait(3) { popover != nil })
        await pictureIfAsked("saved-looks", of: popover)
        guard let one = await applied({ library.applyLook("Warm evening") }) else { return check("applying ends", false) }
        var after = allLooks()
        check("applied to \(one.news.changed) photos in \(text(one.seconds, 2)) s, without the frame", one.news.changed == 3 && one.news.name == "Warm evening"
              && [3, 4, 6].allSatisfy { after[ids[$0]]!.contains("vibrance=40") && !after[ids[$0]]!.contains("straighten") })
        check("the list stays open", popover != nil && library.openLooks == .list)
        await pictureIfAsked("saved-looks-applied")
        // one after the other, faster than they are applied
        var ended: [String?] = []
        library.onPasted = { ended.append($0.name) }
        library.applyLook("Gray"); library.applyLook("Warm evening"); library.applyLook("Gray")
        _ = await wait(20) { ended.count == 2 }
        await pause(0.3)
        library.onPasted = { _ in }
        after = allLooks()
        check("three clicks at once: the last one counts (\(ended.map { $0 ?? "" }))", !library.isPasting && [3, 4, 6].allSatisfy { after[ids[$0]]!.contains("black-and-white") || after[ids[$0]]! == library.savedLooks["Gray"]!.text })

        // the list itself
        check("a name that another one has", library.renameLook("Gray", " Warm evening") != nil && library.savedLooks.names == ["Gray", "Warm evening"])
        check("another name", library.renameLook("Gray", "Plain gray") == nil && library.savedLooks.names == ["Plain gray", "Warm evening"] && SavedLooks(file).names == library.savedLooks.names)
        library.deleteLook("Warm evening"); await pause(0.2)
        check("deleted", library.savedLooks.names == ["Plain gray"])
        await pictureIfAsked("saved-looks-deleted", of: popover)
        library.bringLookBack()
        check("and back", library.savedLooks["Warm evening"]?.panels == ["Light", "Color"] && library.deletedLook == nil)
        library.openLooks = nil; await pause(0.5)

        // over an old one
        library.select(ids[2]); await settle()
        library.startSavingLook("Warm evening")
        check("the name is there already", await wait(3) { popover?.isKeyWindow ?? false } && library.newLookName == "Warm evening")
        await pictureIfAsked("saved-look-replace", of: popover)
        press("\r")
        check("replaced", await wait(2) { library.openLooks == nil } && library.savedLooks["Warm evening"]?.text == library.savedLooks["Plain gray"]?.text)
        await pause(0.4)

        var steps = 0
        while library.canUndo, steps < 40 { press("z", .command); await pause(0.4); _ = await wait(20) { !library.isPasting && !editor.isWaiting }; steps += 1 }
        await pause(1)
        check("after \(steps) undos every photo is as it was before", allLooks() == before)
        for name in library.savedLooks.names { library.deleteLook(name) }
        await go(.culling)
    }

    /// One look for many photos, stopping, and the way back.
    func pastingToMany(_ count: Int) async {
        library.filter = Filter()
        library.show(.grid)
        await go(.culling)
        guard library.shown.count >= count else { return check("\(count) photos", false) }
        library.select(library.photo(at: 0).id)
        await go(.adjust)
        guard await ready() else { return check("a photo is open", false) }
        editor.change { $0[TT_EXPOSURE] = 0.5; $0[TT_CONTRAST] = 15; $0[TT_VIBRANCE] = 25; $0[TT_CLARITY] = 20; $0[TT_NOISE] = 30 }
        await settle()
        library.copyLook()
        await go(.culling)
        let before = allLooks()
        library.select(library.photo(at: 0).id)
        library.extend(to: library.photo(at: count - 1).id); await settle()
        frames = []; recording = true; lastTime = 0
        guard let paste = await applied({ library.pasteLook() }, 1200) else { return check("pasting ends", false) }
        recording = false
        let after = allLooks()
        check("pasted to \(paste.news.changed) of \(paste.news.total) photos in \(text(paste.seconds, 1)) s, \(text(paste.seconds * 1000 / Double(count))) ms each",
              paste.news.changed == count - 1 && paste.news.problems.isEmpty)
        smoothness("window while pasting")
        check("all of them have it, and no other one", library.photos.allSatisfy { photo in
            (library.place(of: photo.id) ?? count) < count ? after[photo.id]!.contains("clarity=20") : after[photo.id] == before[photo.id]
        })
        await pictureIfAsked("looks-many")
        say("memory: \(memory())")
        if let undo = await applied({ press("z", .command) }, 120) { say("  undo: \(text(undo.seconds, 2)) s") }
        check("one undo: all \(count) photos are as they were", allLooks() == before)
        if let redo = await applied({ press("Z", [.command, .shift]) }, 120) { say("  redo: \(text(redo.seconds, 2)) s") }
        check("redo", allLooks() == after)
        if let reset = await applied({ library.resetLooks() }, 1200) { say("  reset: \(text(reset.seconds, 1)) s for \(reset.news.changed) photos") }
        check("reset", (0..<count).allSatisfy { !library.photo(at: $0).edited })
        _ = await applied({ press("z", .command) }, 120)
        check("and its undo", allLooks() == after)
        _ = await applied({ press("z", .command) }, 120) // the paste

        // stopping in the middle, with a photo open in Adjust
        await go(.adjust); _ = await ready()
        guard let stopped = await applied({
            library.pasteLook()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.library.stopPasting() }
        }, 120) else { return check("it stops", false) }
        check("stopped after \(stopped.news.done) of \(stopped.news.total) photos, \(text(stopped.seconds, 2)) s", stopped.news.done < count && stopped.news.done > 0 || count < 40)
        await pictureIfAsked("looks-stopped")
        let edited = library.photos.filter { $0.edited }.count
        say("  \(edited) photos are edited now")
        _ = await applied({ press("z", .command) }, 120)
        check("undo takes back those that had it", allLooks() == before)
        editor.reset(.light); editor.reset(.color); editor.reset(.presence); editor.reset(.finish)
        await pause(1)
        await go(.culling)
    }
}
