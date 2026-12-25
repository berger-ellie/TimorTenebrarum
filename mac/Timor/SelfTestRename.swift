/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit

/// The window for new names, and the whole way of a shoot through Culling.
extension SelfTest {
    /// Names of the files in all folders of the library, with what a rename must
    /// not change: contents (only a part of each), number on the disk, size, time.
    private func files() -> (names: Set<String>, states: [String]) {
        var names: Set<String> = [], states: [String] = []
        for folder in Set(library.photos.map(\.folder)) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
                let path = folder + "/" + name
                var info = stat()
                guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
                names.insert(path)
                let file = FileHandle(forReadingAtPath: path)
                let start = (try? file?.read(upToCount: 65536)) ?? Data()
                try? file?.close()
                states.append("\(info.st_ino) \(info.st_size) \(info.st_mtimespec.tv_sec) \(info.st_mtimespec.tv_nsec) \(start.hashValue)")
            }
        }
        return (names, states.sorted())
    }

    /// Marks and tags by the library's number, which stays.
    private func marksByNumber() -> [Int32: Photo.Marks] { Dictionary(uniqueKeysWithValues: library.photos.map { ($0.id, $0.marks) }) }

    private func ready() async -> Bool { await wait(10) { library.renaming?.isCurrent == true } }
    private func done(_ act: () -> Void) async -> (outcome: Renamer.Outcome, milliseconds: Double)? {
        var outcome: Renamer.Outcome?, at = 0.0
        library.onRenamed = { outcome = $0; at = CACurrentMediaTime() }
        let begin = CACurrentMediaTime()
        act()
        _ = await wait(60) { outcome != nil }
        library.onRenamed = { _ in }
        await settle()
        return outcome.map { ($0, (at - begin) * 1000) }
    }

    func renaming() async {
        await prepare()
        guard library.shown.count > 12 else { return check("enough photos to rename", false) }
        let before = files(), names = library.photos.map(\.name).sorted(), marks = marksByNumber(), all = library.shown.count
        func id(_ k: Int) -> Int32 { library.photo(at: k).id }

        // what it is about
        library.select(id(0)); await settle()
        press("r", .command); await pause(0.4)
        check("Cmd+R with one photo selected is about all \(all) that are shown", library.renaming?.photos.count == all && window.attachedSheet != nil)
        press("\u{1b}"); await pause(0.5)
        check("Esc closes the window, and nothing has changed", library.renaming == nil && window.attachedSheet == nil && files().names == before.names)
        library.extend(to: id(5)); await settle()
        library.startRenaming(); await pause(0.4)
        guard let model = library.renaming, await ready() else { return check("the window opens", false) }
        check("with six selected it is about these, in their order", model.photos.map(\.id) == (0..<6).map(id))
        check("it begins with date, job name and number", model.pattern == .usual)
        await pictureIfAsked("rename-start")

        // the keys belong to the window
        model.job = ""; await settle()
        await type("Harbor 5x"); _ = await ready()
        check("typing goes into the job name: “\(model.job)”, and marks nothing", model.job == "Harbor 5x" && marksByNumber() == marks)
        check("the names follow: \(model.plan.rows.first?.new ?? "none")", model.plan.rows.allSatisfy { $0.new.contains("_Harbor 5x_00") } && model.canRename)
        await pictureIfAsked("rename-typed")
        model.job = "Pier 4/5: old?"; _ = await ready()
        check("characters that names can’t have become dashes, and it says so", model.plan.rows[0].new.contains("Pier 4-5- old-") && model.plan.notes.contains { $0.contains("dash") })
        for kind in NamePattern.Kind.allCases { model.pattern.add(kind) }
        _ = await ready(); await pictureIfAsked("rename-all-blocks")
        check("all eight blocks fit: \(model.plan.rows[0].new)", model.pattern.blocks.count == 8 && model.canRename)

        // blocks: click and drag
        if let sheet = window.attachedSheet, let view = sheet.contentView {
            // where a block is in the window; the row begins at the same place for all
            func at(_ kind: NamePattern.Kind) -> NSPoint? {
                guard let frame = model.frames[kind] else { return nil }
                return view.convert(NSPoint(x: 20 + 9 + frame.midX - model.frames.values.map(\.minX).min()! + 21, y: view.isFlipped ? 98 + frame.midY : view.bounds.height - 98 - frame.midY), to: nil)
            }
            func mouse(_ type: NSEvent.EventType, _ point: NSPoint) async {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
                                   context: nil, eventNumber: 1, clickCount: 1, pressure: 1).map { NSApp.postEvent($0, atStart: false) }
                await pause(0.03)
            }
            model.pattern = .usual; await pause(0.3)
            // if another program came to the front meanwhile, macOS would use the first click only to bring this window back
            if !sheet.isKeyWindow { NSApp.activate(ignoringOtherApps: true); sheet.makeKeyAndOrderFront(nil) }
            check("the window is in front", await wait(5) { sheet.isKeyWindow })
            if let from = at(.sequence), let to = at(.date) {
                await mouse(.leftMouseDown, from)
                for k in 1...8 { let t = Double(k) / 8; await mouse(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)) }
                await pictureIfAsked("rename-drag")
                await mouse(.leftMouseUp, to); _ = await wait(3) { model.pattern.blocks.first?.kind == .sequence }
                check("a block can be dragged to another place: \(model.pattern.blocks.map(\.kind.title))", model.pattern.blocks.map(\.kind) == [.sequence, .date, .job])
            }
            if let place = at(.date) {
                await mouse(.leftMouseDown, place); await mouse(.leftMouseUp, place); _ = await wait(3) { model.pattern.blocks.count == 2 }
                check("a click takes a block out", model.pattern.blocks.map(\.kind) == [.sequence, .job])
            }
        }

        // clashes
        model.pattern = NamePattern([.init(.job)], []); model.job = "Harbor"; _ = await ready()
        check("one name for all is a clash, and Rename is off", model.plan.problems >= 6 && !model.canRename)
        await pictureIfAsked("rename-clash")
        press("\r", .command); await pause(0.4)
        check("the key for Rename does nothing then", library.renaming != nil && files().names == before.names)

        // saved patterns
        let own = NamePattern([.init(.job), .init(.original, .number), .init(.stars, .spoken)], ["", "-", " (", ")"])
        model.pattern = own; _ = await ready()
        model.isNaming = true; await pause(0.3); await type("Mine")
        await pictureIfAsked("rename-own")
        press("\r"); await pause(0.2)
        check("a pattern can be saved", library.patterns["Mine"] == own && library.patterns.name(of: own) == "Mine")
        library.setPattern("Mine", nil)
        check("and deleted", library.patterns.names.isEmpty)

        // rename, undo, redo
        model.pattern = .usual; model.job = "Harbor"; _ = await ready()
        let wanted = Dictionary(uniqueKeysWithValues: model.plan.rows.compactMap { row in row.file.photo.map { ($0, row.new) } })
        await pause(0.2) // the button is on once it is drawn
        guard let first = await done({ press("\r", .command) }) else { return check("Rename", false) }
        await pause(0.5)
        check("Rename: \(first.outcome.words)", first.outcome.failure == nil && window.attachedSheet == nil && wanted.allSatisfy { id, name in library.photos.first { $0.id == id }?.name == name })
        _ = await wait(5) { filled }
        check("the grid shows them too", grid.namesOnScreen.allSatisfy { shown in library.photos.contains { $0.name == shown } } && !grid.namesOnScreen.isDisjoint(with: wanted.values))
        check("the files have these names", library.photos.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } && files().names != before.names)
        check("nothing else about the files has changed", files().states == before.states)
        check("marks and tags are where they were", marksByNumber() == marks)
        check("the selection stays, and the keys belong to the photos", library.selection.isSuperset(of: Set(model.photos.map(\.id))) && window.firstResponder === grid)
        await pictureIfAsked("renamed")
        library.show(.single); _ = await wait(15) { self.panes.first?.isSharp == true }
        check("a renamed photo opens in Single", panes.first?.isSharp == true)
        library.show(.grid); await settle()
        press("4"); await settle()
        check("a mark after it", library.canUndo)
        press("z", .command); await settle()
        check("Cmd+Z takes back the mark first", marksByNumber() == marks && files().names != before.names)
        if let undone = await done({ press("z", .command) }) {
            check("Cmd+Z then: \(undone.outcome.words)", files().names == before.names && library.photos.map(\.name).sorted() == names)
        } else { check("Cmd+Z takes back the rename", false) }
        if let again = await done({ press("Z", [.command, .shift]) }) {
            check("Shift+Cmd+Z: \(again.outcome.words)", files().names != before.names && library.renamed?.canUndo == true)
        } else { check("Shift+Cmd+Z renames again", false) }
        if let undone = await done({ library.undoRename() }) {
            check("Undo in the notice: \(undone.outcome.words)", files().names == before.names && files().states == before.states && marksByNumber() == marks)
        } else { check("Undo in the notice", false) }
        check("nothing is left to undo", library.lastRename == nil)
        library.closeNotice()

        // two versions of one photo
        library.select(id(0)); await settle()
        let photo = library.current!
        var new: Photo?
        library.onMade = { new = $0.first }
        library.newVersion()
        _ = await wait(10) { new != nil }
        library.onMade = { _ in }
        await settle()
        library.select(photo.id); library.toggle(new?.id ?? 0); await settle()
        press("r", .command); _ = await wait(5) { library.renaming != nil }
        guard let both = library.renaming, await ready() else { return check("the Rename window for two versions", false) }
        both.pattern = NamePattern([.init(.job), .init(.sequence)], ["", "_", ""]); both.job = "Both"; _ = await ready()
        await pause(0.2)
        check("two versions of a photo get one name, and there is no clash: \(both.plan.rows.map(\.new).joined(separator: ", "))", both.canRename && both.asked == 1)
        guard let one = await done({ press("\r", .command) }) else { return check("Rename with versions", false) }
        await pause(0.5)
        let now = library.photos.filter { $0.id == photo.id || $0.id == new?.id }
        check("both have it: \(one.outcome.words)", now.count == 2 && now.allSatisfy { $0.name.hasPrefix("Both_") && FileManager.default.fileExists(atPath: $0.path) } && now[0].path == now[1].path)
        check("and both are selected", library.selection == Set(now.map(\.id)))
        if let undone = await done({ press("z", .command) }) {
            check("Cmd+Z: \(undone.outcome.words)", files().names == before.names && library.photos.filter { $0.path == photo.path }.count == 2)
        } else { check("Cmd+Z takes back the rename of versions", false) }
        library.closeNotice()
        press("z", .command); await settle()
        check("and then the version", library.counts.all == all && library.photo(with: photo.id)?.versionWords == nil)
    }

    /// The whole stage, as one shoot. The photos were just imported.
    func stage() async {
        await prepare()
        let count = library.counts.all, before = files()
        say("- culling and tagging \(count) photos")
        for k in stride(from: 0, to: count, by: 50) { // each with a key of its own
            library.movesOn = false
            library.select(library.photo(at: k).id); library.extend(to: library.photo(at: min(k + 49, count - 1)).id)
            press(["3", "1", "5", "2", "4"][(k / 50) % 5]); await settle()
            library.tag(["harbor", "family", "to print"][(k / 50) % 3], true); await settle()
        }
        library.movesOn = true
        library.select(library.photo(at: 0).id)
        for _ in 0..<40 { press("x"); await pause(0.05); arrow(NSRightArrowFunctionKey); await pause(0.05) }
        await settle()
        let marks = marksByNumber(), rejected = library.counts.all - library.photos.filter { !$0.marks.rejected && !$0.marks.removed }.count
        check("every photo has stars and a tag, and \(rejected) are rejected", marks.values.allSatisfy { $0.stars > 0 && $0.tags.count == 1 } && rejected == 40)
        library.filter.stars = 3; library.filter.text = "harbor"; library.filter.place = .tags; await pause(0.3)
        let some = library.counts.shown
        check("a filter for three stars and a tag shows \(some)", some > 0 && some < count && library.shown.allSatisfy { library.photos[$0].marks.stars >= 3 && library.photos[$0].marks.tags == ["harbor"] })
        library.saveAlbum("Harbor, 3 stars")
        await prepare()

        say("- renaming all of them")
        library.select(library.photo(at: 0).id)
        library.startRenaming(); await pause(1)
        frames = []; lastTime = 0; recording = true
        library.closeRenaming(); await pause(1); recording = false
        smoothness("closing the Rename window without renaming, which is macOS's own animation")
        let opened = CACurrentMediaTime()
        press("r", .command)
        _ = await wait(10) { library.renaming != nil }
        guard let model = library.renaming, await ready() else { return check("the Rename window opens", false) }
        say("the window shows all \(model.plan.rows.count) names \(text((CACurrentMediaTime() - opened) * 1000)) ms after the key")
        await pause(0.4)
        model.job = ""; await settle()
        var typed: [Double] = []
        for letter in "Harbor" {
            let begin = CACurrentMediaTime(), old = model.job
            press(String(letter))
            _ = await wait(3) { model.job != old && model.isCurrent }
            typed.append((CACurrentMediaTime() - begin) * 1000)
        }
        say("from a letter to all new names: \(spread(typed))")
        await pictureIfAsked("stage-rename")
        await pause(0.2) // the button is on once it is drawn
        frames = []; lastTime = 0; recording = true
        guard let renamed = await done({ press("\r", .command) }) else { return check("the rename", false) }
        await pause(0.5); recording = false
        check("\(renamed.outcome.words) It took \(text(renamed.milliseconds)) ms", renamed.outcome.failure == nil && renamed.outcome.photos == count)
        smoothness("window during the rename")
        let after = files()
        check("every file has its new name", after.names.isDisjoint(with: before.names) && library.photos.allSatisfy { after.names.contains($0.path) && $0.name.contains("_Harbor_") })
        check("contents, sizes and times are the same", after.states == before.states)
        check("stars, colors, rejects and tags stay with their photos", marksByNumber() == marks)
        library.openAlbum("Harbor, 3 stars"); await pause(0.2)
        check("the smart album still shows \(some)", library.counts.shown == some)
        await prepare(); _ = await wait(10) { filled }
        await pictureIfAsked("stage-renamed")
        await scrolling()
        await pause(0.5); frames = []; lastTime = 0; recording = true
        guard let undone = await done({ press("z", .command) }) else { return check("undo", false) }
        await pause(0.5); recording = false
        smoothness("window during the undo")
        check("Cmd+Z: \(undone.outcome.words) It took \(text(undone.milliseconds)) ms", files().names == before.names && files().states == before.states && marksByNumber() == marks)
        guard let again = await done({ press("Z", [.command, .shift]) }) else { return check("redo", false) }
        check("renamed once more, for the undo after a restart: \(again.outcome.words)", files().names == after.names)
    }

    /// In a new start of the app: the last rename can still be undone.
    func undoAfterRestart() async {
        await prepare()
        let before = files(), marks = marksByNumber()
        guard let last = library.lastRename else { return check("the last rename is still known", false) }
        check("the last rename is still known, with \(last.photos) photos; Cmd+Z alone is for this start of the app", !library.canUndo)
        guard let undone = await done({ library.undoRename() }) else { return check("undo after a restart", false) }
        let after = files()
        check("\(undone.outcome.words) It took \(text(undone.milliseconds)) ms", undone.outcome.failure == nil && undone.outcome.left.isEmpty)
        check("every photo has its first name", library.photos.allSatisfy { $0.name == $0.original || $0.original.isEmpty } && after.names != before.names && library.photos.allSatisfy { after.names.contains($0.path) })
        check("contents, sizes, times, marks and tags are the same", after.states == before.states && marksByNumber() == marks)
    }
}
