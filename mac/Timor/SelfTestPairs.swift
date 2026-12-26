/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit

/// Raw files and their JPEGs or HEIFs. The library has nothing but a folder with a few of these pairs, and
/// maybe photos that are alone.
extension SelfTest {
    private var partners: [Photo] { library.photos.filter { $0.isPaired && !$0.marks.removed } }
    private func stem(_ photo: Photo) -> String { RenameSource.stem(photo.path) }

    func pairing() async {
        library.filter = Filter()
        library.movesOn = false
        library.show(.grid)
        await go(.culling)
        let all = library.counts.all, pairs = partners.count, raws = Set(library.allShown.filter(\.isRaw).map(stem))
        guard pairs > 1, all > 2 else { return check("two pairs and one more photo at least", false) }
        if let news = library.importing { check("the import counts photos: \(news.added) from \(news.total) files", news.added == all && news.total == all + pairs) }
        check("\(all) photos are shown, and none of \(pairs) JPEGs and HEIFs that have a raw file", library.shown.count == all && library.allShown.allSatisfy { !$0.isPaired } && partners.allSatisfy { raws.contains(stem($0)) })
        let cameras = library.choices(.camera).reduce(0) { $0 + $1.count }
        check("the filters count photos: \(cameras)", cameras == all)
        let photo = library.allShown.first { !$0.pairedWith.isEmpty }!
        let its = partners.filter { stem($0) == stem(photo) }.count
        library.select(photo.id); await settle()
        check("the photo tells of its other file: \(library.current?.name ?? "") + \(library.current?.pairedWith ?? "")", library.current?.pairedWith.isEmpty == false)
        await pictureIfAsked("pairs-grid")

        press("\u{7f}"); await settle()
        check("Delete takes all out, and calls it one photo: \(library.removed)", library.removed == (1, 0) && library.counts.all == all - 1 && partners.count == pairs - its)
        await pictureIfAsked("pairs-removed")
        press("z", .command); await settle()
        check("one step brings them back", library.counts.all == all && partners.count == pairs && library.current?.id == photo.id)

        let made = await made { press("d", .command) }
        check("a version belongs to the same pair", made.first?.path == photo.path && library.counts.all == all + 1 && library.current?.pairedWith.isEmpty == false)
        press("\u{7f}"); await settle()
        check("without it the other file stays", library.removed == (0, 1) && partners.count == pairs)
        press("z", .command); press("z", .command); await settle()
        check("back to the beginning", library.counts.all == all && partners.count == pairs)

        library.selectAll(); await settle()
        library.startRenaming()
        guard let model = library.renaming else { return check("the window for new names opens", false) }
        model.pattern = .usual
        model.job = "Pairs"
        _ = await wait(10) { model.plan.canRename && model.plan.rows.contains { $0.new.contains("Pairs") } }
        check("Rename counts photos: \(model.plan.photos), \(model.plan.notes)", model.plan.photos == all && model.plan.rows.count >= all + pairs)
        await pause(0.4)
        await pictureIfAsked("pairs-rename")
        library.rename(model)
        _ = await wait(20) { library.renamed != nil }
        await settle()
        check("\(library.renamed?.words ?? "nothing")", library.renamed?.words == "Renamed \(all) photos.")
        let now = Set(library.allShown.map(stem))
        check("the files have the same names again, and the library knows them", partners.count == pairs && partners.allSatisfy { now.contains(stem($0)) && FileManager.default.fileExists(atPath: $0.path) }
              && Set(library.allShown.filter { !$0.pairedWith.isEmpty }.map(stem)) == Set(partners.map(stem)))
        library.undoRename()
        _ = await wait(20) { library.renamed?.words.contains("old name") ?? false }
        await settle()
        check("and the old ones: \(library.renamed?.words ?? "nothing")", library.photo(with: photo.id)?.path == photo.path && partners.count == pairs && partners.allSatisfy { raws.contains(stem($0)) })
    }
}
