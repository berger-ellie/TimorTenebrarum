/*
    Timor: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import TimorBridge

/// Several versions of one photo.
extension SelfTest {
    private func made(_ act: () -> Void) async -> [Photo] {
        var result: [Photo]?
        library.onMade = { result = $0 }
        act()
        _ = await wait(20) { result != nil }
        library.onMade = { _ in }
        await settle()
        return result ?? []
    }
    private func now(_ id: Int32) -> Photo { library.photo(with: id)! }
    private func words(_ id: Int32) -> String { now(id).versionWords ?? "no words" }

    func versioning() async {
        library.filter = Filter()
        library.movesOn = false
        library.show(.grid)
        await go(.culling)
        guard library.shown.count > 8 else { return check("enough photos", false) }
        func marksOnly() -> String? { marks().components(separatedBy: "last tags").first }
        let before = marksOnly(), all = library.counts.all, first = library.photo(at: 2)
        library.select(first.id); await settle()
        press("4"); await settle()
        library.tag("Portfolio", true); await settle()

        let start = CACurrentMediaTime()
        guard let second = await made({ press("d", .command) }).first else { return check("Cmd+D makes a version", false) }
        say("a new version is there after \(text((CACurrentMediaTime() - start) * 1000)) ms")
        check("Cmd+D: a new version of the same file, next to the photo", second.path == first.path && library.counts.all == all + 1
              && library.place(of: second.id) == 3 && library.place(of: first.id) == 2)
        check("it is selected", library.selection == [second.id] && library.current?.id == second.id)
        check("it has the stars and the tag, and a picture at once", second.marks.stars == 4 && second.marks.tags == now(first.id).marks.tags && library.thumbnails[second.id] != nil)
        check("both say which they are: \(words(first.id)), \(words(second.id))", words(first.id) == "Version 1" && words(second.id) == "Version 2" && library.current?.versionWords == "Version 2")
        check("also in the grid: \(grid.cellForTest?.accessibilityLabel() ?? "")", grid.cellForTest?.accessibilityLabel()?.contains("Version 2") ?? false)
        await pictureIfAsked("versions-grid")
        press("1"); await settle()
        check("a star for one leaves the other alone", now(second.id).marks.stars == 1 && now(first.id).marks.stars == 4)
        press("z", .command); press("z", .command); await settle()
        check("undo: first the star, then the version, and the photo it was made of is selected", library.counts.all == all && library.place(of: second.id) == nil && library.current?.id == first.id)
        check("and there is nothing to tell apart", now(first.id).versionWords == nil && library.current?.versionWords == nil)
        press("Z", [.command, .shift]); await settle()
        check("redo brings it back", library.current?.id == second.id && words(second.id) == "Version 2" && now(second.id).marks.stars == 4)

        // names
        check("a name", library.nameVersion("  Black and  white ", of: second.id) == nil && words(second.id) == "Black and white" && words(first.id) == "Version 1")
        let refused = library.nameVersion("version 1", of: second.id)
        check("not the one that another version has: \(refused ?? "")", refused != nil && words(second.id) == "Black and white")
        library.filter.text = "black and"; await settle()
        check("one can search for it", library.shown.count == 1 && library.photo(at: 0).id == second.id)
        library.filter = Filter(); await settle()
        press("z", .command); await settle()
        check("undo takes the name", words(second.id) == "Version 2" && library.current?.id == second.id)
        press("Z", [.command, .shift]); await settle()
        library.isNamingVersion = true
        check("a window for the name", await wait(3) { popover != nil && popover!.isKeyWindow })
        await pictureIfAsked("versions-name", of: popover)
        press("a", .command); await settle()
        await type("Gray"); press("\r")
        check("typed into it: \(words(second.id))", await wait(2) { !library.isNamingVersion } && words(second.id) == "Gray")
        await pause(0.4)

        // in Adjust
        await go(.adjust)
        guard await ready() else { return check("the version is open", false) }
        check("the version is open in Adjust", editor.photo?.id == second.id)
        editor.setGray(true); await settle(); _ = await ready()
        guard let third = await made({ press("d", .command) }).first else { return check("a version in Adjust", false) }
        _ = await wait(20) { editor.opened?.id == third.id }
        _ = await ready()
        check("Cmd+D in Adjust: the new one is open, and begins as the other one is", library.tab == .adjust && editor.photo?.id == third.id && editor.isGray && words(third.id) == "Version 3")
        check("it is in the row of photos", library.stripPhotos.firstIndex(of: third.id) == library.stripPhotos.firstIndex(of: second.id).map { $0 + 1 })
        await pictureIfAsked("versions-adjust")
        editor.set(TT_EXPOSURE, to: 1); await settle()
        library.showVersion(first.id)
        _ = await wait(20) { editor.opened?.id == first.id }
        _ = await ready()
        check("the first version is as it was", editor.photo?.id == first.id && !editor.isGray && editor.adjust == editor.opened!.start)
        press("z", .command); _ = await wait(20) { editor.opened?.id == third.id }
        check("undo: back to the third one and its slider", editor.photo?.id == third.id && editor.adjust[TT_EXPOSURE] == 0)
        press("z", .command); _ = await wait(20) { editor.opened?.id == second.id }
        check("then that one goes, and the one it was made of is open, still in Adjust", library.tab == .adjust && editor.photo?.id == second.id && editor.isGray && library.place(of: third.id) == nil)
        press("Z", [.command, .shift]); press("Z", [.command, .shift]); _ = await wait(20) { editor.opened?.id == third.id && editor.adjust[TT_EXPOSURE] == 1 }
        check("redo, both", editor.photo?.id == third.id && editor.isGray && editor.adjust[TT_EXPOSURE] == 1)
        library.remove([third.id]); _ = await wait(20) { editor.opened?.id == second.id }
        check("removed in Adjust: the one before it opens", library.tab == .adjust && editor.photo?.id == second.id && library.removed == (0, 1))
        await pictureIfAsked("versions-removed")
        press("z", .command); _ = await wait(20) { editor.opened?.id == third.id }
        check("and it comes back with its changes", library.tab == .adjust && editor.photo?.id == third.id && editor.adjust[TT_EXPOSURE] == 1)
        await pause(0.8)

        // names of exported files
        var taken: Set<String> = []
        let stem = RenameSource.stem(first.name), names = Recipe.usual[0].names(for: library.versions(of: first), taken: &taken)
        check("exported files: \(names.map { $0.dropFirst(stem.count) })", names == [stem, stem + " Gray", stem + " version 3"])

        // which ones go
        await go(.culling)
        library.select(second.id); await settle()
        press("\u{7f}"); await settle()
        check("Delete removes only this version, and another one is selected", library.counts.all == all + 1 && library.removed == (0, 1) && library.current?.id == first.id)
        await pictureIfAsked("versions-delete")
        press("z", .command); await settle()
        library.removeSelected(allVersions: true); await settle()
        check("all versions at once: the photo is gone, the file is not", library.counts.all == all - 1 && library.removed == (1, 0) && FileManager.default.fileExists(atPath: first.path))
        press("z", .command); await settle()
        check("and one undo brings all three back", library.counts.all == all + 2 && library.selection.count == 3)

        // several at once, and photos that are only shown together
        let some = [5, 6, 8].map { library.photo(at: $0) }
        library.select(some[0].id); library.toggle(some[1].id); library.toggle(some[2].id)
        let more = await made { press("d", .command) }
        check("three photos: three new versions, and they are selected", more.map(\.path) == some.map(\.path) && library.selection == Set(more.map(\.id)) && library.counts.all == all + 5)
        press("z", .command); await settle()
        check("one undo, and the three photos are selected again", library.counts.all == all + 2 && library.selection == Set(some.map(\.id)))
        library.show(.single); await settle()
        let inside = await made { press("d", .command) }
        check("in Single with three selected photos: a fourth one, next to its photo", inside.count == 1 && library.scope?.count == 4 && library.current?.id == inside.first?.id
              && library.scope?.firstIndex(of: inside[0].id) == library.scope?.firstIndex { now($0).path == inside[0].path }.map { $0 + 1 })
        await pictureIfAsked("versions-single")
        library.show(.grid); await settle()

        var steps = 0
        while library.canUndo, steps < 60 { press("z", .command); await pause(0.25); _ = await wait(20) { !editor.isWaiting }; steps += 1 }
        await go(.culling)
        check("after \(steps) undos every photo is as it was before", marksOnly() == before)

        // for the next start
        library.select(first.id); await settle()
        if let kept = await made({ library.newVersion() }).first { check("one that stays", library.nameVersion("Kept", of: kept.id) == nil) }
        library.movesOn = true
        await pause(0.5)
    }
}
