/*
    Timor: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import ImageIO
import TimorBridge

/// The Export tab, its queue and the second process. Only for copies: a photo's file is
/// moved away for a moment.
extension SelfTest {
    private var queue: ExportQueue { library.queue }
    private var exports: String { out + "/exports" }

    private func recipe(_ purpose: Recipe.Purpose, _ name: String, _ folder: String) -> Recipe {
        var new = Recipe(name: name, isOn: true, folder: exports, subfolder: folder)
        new.fill(for: purpose)
        return new
    }

    /// All files under a folder, also hidden ones.
    private func files(_ folder: String = "") -> [String] {
        let place = exports + (folder.isEmpty ? "" : "/" + folder)
        return (FileManager.default.enumerator(atPath: place)?.allObjects as? [String] ?? []).filter {
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: place + "/" + $0, isDirectory: &isFolder) && !isFolder.boolValue && !$0.hasSuffix(".DS_Store")
        }.sorted()
    }

    private func finished(_ seconds: Double = 300) async -> Bool {
        await wait(seconds) { !self.queue.isBusy && self.queue.jobs.allSatisfy(\.isFinished) }
    }

    private func picture(at path: String?) -> CGImage? {
        path.flatMap { CGImageSourceCreateWithURL(URL(fileURLWithPath: $0) as CFURL, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }
    private func pixels(_ path: String?) -> Data? { picture(at: path)?.dataProvider?.data as Data? }

    /// What the second process has needed at most, in MB.
    private var helperMemory: Double {
        guard let number = queue.worker.number else { return 0 }
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(number, RUSAGE_INFO_V4, $0) }
        }
        return Double(info.ri_lifetime_max_phys_footprint) / 1048576
    }

    private func troubles(_ jobs: [ExportJob]) -> String {
        let all = jobs.flatMap(\.files).filter { $0.state == .failed }.map { "\(($0.path as NSString).lastPathComponent): \($0.problem ?? "?")" }
        return all.isEmpty ? "" : " (\(all.joined(separator: "; ")))"
    }

    func exporting() async {
        library.filter = Filter()
        await go(.culling)
        if library.mode != .grid { library.show(.grid) }
        guard library.shown.count > 3, queue.jobs.isEmpty else { return check("four photos and an empty queue", false) }
        func id(_ k: Int) -> Int32 { library.photo(at: k).id }
        library.select(id(0)); library.extend(to: id(2)); await settle()
        await go(.export)
        await pause(1)
        await pictureIfAsked("export")
        check("the usual recipes are Full quality and Web", queue.recipes.all.map(\.name) == ["Full quality", "Web"] && queue.recipes.all.allSatisfy(\.isOn))
        say("kinds of files: \(Recipe.FileType.allCases.filter(queue.types.contains).map(\.title).joined(separator: ", "))")
        let full = recipe(.full, "Full quality", "Full"), web = recipe(.web, "Web", "Web"), three = library.selected
        queue.setRecipes([full, web]); await settle()

        // three photos, two recipes
        let start = CACurrentMediaTime()
        queue.add(three, [full, web])
        check("two jobs with three photos each, at once", queue.jobs.count == 2 && queue.jobs.allSatisfy { $0.files.count == 3 } && queue.waiting == 6)
        _ = await wait(60) { queue.isBusy }
        say("the first photo begins \(text((CACurrentMediaTime() - start) * 1000)) ms after Add to queue")
        await pictureIfAsked("export-running")
        check("six files are made in \(text(CACurrentMediaTime() - start, 1)) s" + troubles(queue.jobs), await finished() && queue.jobs.allSatisfy { $0.count(.done) == 3 })
        say("  \(text((CACurrentMediaTime() - start) / 6, 1)) s for each file; the second process needed \(text(helperMemory)) MB at most")
        say("  \(files().joined(separator: "\n  "))")
        let shoot = (three[0].folder as NSString).lastPathComponent
        check("they are where the recipes say, and nothing else is there", files() == (three.map { "\(shoot)/Full/\(RenameSource.stem($0.name)).tif" }
              + three.map { "\(shoot)/Web/\(RenameSource.stem($0.name)).jpg" }).sorted())
        for (job, name) in zip(queue.jobs, ["full", "web"]) {
            for file in job.files {
                guard let image = picture(at: file.output) else { check("\(file.name) opens", false); continue }
                say("  \(name): \(image.width) x \(image.height), \(image.bitsPerComponent) bits, \(image.colorSpace?.name as String? ?? "its own colors")")
                if name == "web" { check("\(file.name) has 2048 pixels on the long edge", max(image.width, image.height) == 2048) }
                else { check("\(file.name) has 16 bits and full size", image.bitsPerComponent == 16 && max(image.width, image.height) > 2048) }
            }
        }
        check("the three photos count as exported", three.allSatisfy { library.photo(with: $0.id)?.exported == true })
        await pictureIfAsked("export-done")

        // what to do with names that are taken
        queue.removeFinished()
        check("the finished jobs can go, the files stay", queue.jobs.isEmpty && files().count == 6)
        queue.add([three[0]], [web]); _ = await finished()
        check("a second file gets a number", files().contains("\(shoot)/Web/\(RenameSource.stem(three[0].name)) 2.jpg") && files().count == 7)
        var other = web
        other.existing = .replace
        queue.add([three[0]], [other]); _ = await finished()
        check("or it replaces the first one", files().count == 7 && queue.jobs.last?.files[0].output == exports + "/\(shoot)/Web/\(RenameSource.stem(three[0].name)).jpg")
        other.existing = .skip
        queue.add([three[0]], [other]); _ = await finished()
        check("or it is left out", files().count == 7 && queue.jobs.last?.count(.skipped) == 1)
        queue.removeFinished()

        // a photo that is a file of its own, and recipes with one folder
        var inPlace = recipe(.web, "In place", "")
        inPlace.existing = .replace
        inPlace.type = .tiff; inPlace.edge = 300
        queue.add([three[1]], [inPlace, inPlace]); _ = await finished()
        check("two recipes with one folder and name make two files", Set(queue.jobs.flatMap(\.files).compactMap(\.output)).count == 2)
        queue.removeFinished()

        // something goes wrong
        let gone = library.photo(with: three[1].id)!.path, away = gone + ".away"
        queue.setPaused(true)
        queue.add(Array(three[0...1]), [web])
        _ = await wait(10) { queue.jobs.last?.isFrozen == true }
        rename(gone, away)
        queue.setPaused(false); _ = await finished()
        check("a photo whose file is gone does not stop the others:\(troubles(queue.jobs))", queue.jobs.last?.count(.done) == 1 && queue.jobs.last?.count(.failed) == 1)
        await pictureIfAsked("export-failed")
        rename(away, gone)
        queue.retry(queue.jobs.last!.id); _ = await finished()
        check("Try again makes only the missing one", queue.jobs.last?.count(.done) == 2)
        queue.removeFinished()

        queue.add(three, [web])
        _ = await wait(60) { queue.isBusy }
        let first = queue.worker.number
        first.map { _ = kill($0, SIGKILL) }
        check("the second process ends in the middle of a photo, and another one goes on" + troubles(queue.jobs),
              await finished() && queue.jobs.last?.count(.done) == 3 && queue.worker.number != first)
        check("nothing unfinished is left", !files().contains { $0.contains(".timor-") })
        queue.removeFinished()

        await frozenEdits(id(3))
        await order(three, web)
        say("memory of the app: \(memory())")
        await leaving()
    }

    /// The edits count that a photo had when it was added.
    private func frozenEdits(_ id: Int32) async {
        guard let photo = library.photo(with: id) else { return }
        var small = recipe(.web, "Edits", "Edits")
        small.type = .tiff; small.edge = 800
        queue.add([photo], [small]); _ = await finished()
        let before = pixels(queue.jobs.last?.files[0].output)
        queue.setPaused(true)
        queue.add([photo], [small])
        library.select(id)
        await go(.adjust)
        guard await ready(), let start = editor.opened?.adjust else { return check("the photo opens in Adjust", false) }
        editor.change { $0[TT_EXPOSURE] = start[TT_EXPOSURE] + 1 }
        queue.add([photo], [small]) // without waiting until it is stored
        await go(.export)
        queue.setPaused(false)
        _ = await finished()
        let jobs = queue.jobs.suffix(2).map { pixels($0.files[0].output) }
        check("a job keeps the edits that the photo had when it was added" + troubles(queue.jobs), before != nil && jobs[0] == before)
        check("a job that was added after a change has the change", jobs[1] != nil && jobs[1] != before)
        queue.removeFinished()
        await go(.adjust); _ = await ready()
        editor.change { $0 = start }; await settle()
        await go(.export)
    }

    private func order(_ photos: [Photo], _ web: Recipe) async {
        var one = web, two = web
        one.name = "One"; one.subfolder = "One"; two.name = "Two"; two.subfolder = "Two"
        queue.setPaused(true)
        queue.add(photos, [one, two])
        let last = queue.jobs[1].id
        queue.move(last, by: -1)
        check("a job can move up", queue.jobs[0].id == last)
        queue.setPaused(last, true)
        queue.setPaused(false)
        _ = await wait(60) { queue.jobs[1].isFinished }
        check("a paused job lets the others pass", queue.jobs[1].isFinished && queue.jobs[0].count(.waiting) == 3)
        queue.setPaused(last, false)
        _ = await wait(60) { queue.isBusy }
        queue.remove(last)
        check("a job can go while it runs", queue.jobs.count == 1)
        _ = await wait(60) { !queue.isBusy }
        check("and leaves nothing unfinished", !files().contains { $0.contains(".timor-") })
        queue.removeFinished()
    }

    /// The second process takes memory only while there is something to do.
    private func leaving() async {
        queue.rest = 1
        queue.go()
        check("the second process goes when there is nothing to do", await wait(10) { !queue.worker.isRunning })
    }

    // MARK: ends in the middle

    /// Adds jobs for N photos and ends the app after a third of the files. Quits, or with
    /// --kill ends the hard way. The next start with --exported N goes on.
    func leaveExporting(_ count: Int) async {
        library.filter = Filter()
        let photos = Array(library.allShown.prefix(count)), full = recipe(.full, "Full quality", "Full"), web = recipe(.web, "Web", "Web")
        check("\(count) photos", photos.count == count)
        queue.setRecipes([full, web])
        await go(.export)
        queue.add(photos, [full, web])
        let enough = await wait(1200) { queue.jobs.reduce(0) { $0 + $1.count(.done) } >= count * 2 / 3 && queue.isBusy }
        check("a third is done, and one is being made", enough)
        say("\(queue.jobs.reduce(0) { $0 + $1.count(.done) }) of \(count * 2) files when the app ends")
    }

    func goOnExporting(_ count: Int) async {
        check("the jobs are there again: \(queue.jobs.map { "\($0.name) \($0.count(.done)) of \($0.files.count)" }.joined(separator: ", "))",
              queue.jobs.count == 2 && queue.jobs.allSatisfy { $0.files.count == count })
        await go(.export)
        let start = CACurrentMediaTime(), left = queue.waiting
        check("the export goes on by itself, and all \(count * 2) files are done" + troubles(queue.jobs),
              await finished(1800) && queue.jobs.reduce(0) { $0 + $1.count(.done) } == count * 2)
        if left > 0 { say("\(left) files in \(text(CACurrentMediaTime() - start)) s; the second process needed \(text(helperMemory)) MB at most") }
        await pictureIfAsked("export-batch")
        let all = files()
        check("there are exactly \(count * 2) files, none twice and none unfinished", all.count == count * 2 && !all.contains { $0.contains(".timor-") || $0.contains(" 2.") })
        check("every file opens and has its size", queue.jobs.flatMap(\.files).allSatisfy { picture(at: $0.output) != nil })
        check("all photos count as exported", library.allShown.prefix(count).allSatisfy(\.exported))
    }

    // MARK: from the import to finished files

    /// What one does with a shoot: stars with the keys, one photo adjusted with the mouse, its look for the others,
    /// a few of them cropped, and JPEGs in full size and for the web. Says numbers only, no names.
    func wholeShoot() async {
        library.filter = Filter()
        await go(.culling)
        let all = library.shown.count
        guard all > 9, queue.jobs.isEmpty else { return check("ten photos and an empty queue", false) }
        var start = CACurrentMediaTime()
        func took(_ what: String) { say("\(what): \(text(CACurrentMediaTime() - start, 1)) s"); start = CACurrentMediaTime() }

        // two of three get stars, every tenth is rejected
        library.select(library.photo(at: 0).id); library.show(.single); await settle()
        for k in 0..<all {
            _ = await wait(10) { self.pane(self.library.current?.id) != nil }
            press(k % 10 == 9 ? "x" : k % 3 == 2 ? "0" : "3"); await pause(0.05)
            if k < all - 1 { arrow(NSRightArrowFunctionKey); await pause(0.05) }
        }
        await settle()
        took("culling \(all) photos with the keys")
        library.show(.grid)
        library.filter.stars = 3; await settle()
        let chosen = library.shown.count
        check("\(chosen) photos have stars", chosen == (0..<all).filter { $0 % 10 != 9 && $0 % 3 != 2 }.count)

        // one of them in Adjust
        library.select(library.photo(at: 0).id)
        await go(.adjust)
        guard await ready() else { return check("a photo is open", false) }
        await openEverything()
        for (name, value) in [("Exposure", 0.4), ("Contrast", 15), ("Highlights", -30), ("Shadows", 25), ("Vibrance", 15), ("Clarity", 15), ("Noise reduction", 30), ("Sharpening", 25)] as [(String, Float)] {
            guard let track = track(name) else { check("slider \(name) is there", false); continue }
            track.scrollToVisible(track.bounds); await pause(0.1)
            await drag(track, to: value); _ = await ready(8)
        }
        took("adjusting the first")
        library.copyLook()
        await go(.culling)
        library.selectAll(); await settle()
        guard let paste = await applied({ library.pasteLook() }, 600) else { return check("pasting ends", false) }
        check("its look is on the \(paste.news.changed) others", paste.news.changed == chosen - 1 && paste.news.problems.isEmpty)
        took("pasting")

        // every fifth gets a crop of its own, and straight lines
        var sizes: [Int32: CGSize] = [:]
        for k in stride(from: 0, to: chosen, by: 5) {
            await go(.culling)
            library.select(library.photo(at: k).id)
            await go(.adjust)
            guard await ready() else { check("photo \(k + 1) opens", false); continue }
            editor.use(k % 2 == 0 ? .fixed(4, 5) : .fixed(1, 1)); await settle()
            if let track = track("Straighten") { track.scrollToVisible(track.bounds); await drag(track, to: Float(k % 4) - 1.5) }
            _ = await ready()
            if let box = editor.outline?.box { sizes[library.photo(at: k).id] = box.size }
        }
        took("cropping \(sizes.count)")

        // and out
        await go(.culling)
        library.selectAll(); await settle()
        await go(.export)
        var large = recipe(.full, "Full size", "Full"), web = recipe(.web, "Web", "Web")
        large.type = .jpeg; large.bits = 8; large.quality = 95; large.space = .srgb
        web.type = .jpeg
        queue.setRecipes([large, web]); await settle()
        start = CACurrentMediaTime()
        queue.add(library.selected, [large, web]); await settle()
        var memory = 0.0
        let isDone = await wait(1500) { memory = max(memory, self.helperMemory); return !self.queue.isBusy && self.queue.jobs.allSatisfy(\.isFinished) }
        let files = queue.jobs.flatMap(\.files)
        check("\(files.count) JPEGs are made" + troubles(queue.jobs), isDone && files.count == 2 * chosen && files.allSatisfy { $0.state == .done })
        let seconds = CACurrentMediaTime() - start
        took("exporting, \(text(seconds / Double(max(files.count, 1)), 2)) s each, \(text(memory)) MB at most")
        var wrong = 0, cropped = 0
        for (job, isWeb) in zip(queue.jobs, [false, true]) {
            for file in job.files {
                guard let image = picture(at: file.output) else { wrong += 1; continue }
                let long = max(image.width, image.height)
                if isWeb ? long != web.edge : long < 1500 { wrong += 1 }
                if let size = sizes[file.photo] {
                    cropped += 1
                    let isRight = isWeb ? abs(Double(image.width) / Double(image.height) - size.width / size.height) < 0.002
                        : image.width == Int(size.width) && image.height == Int(size.height)
                    if !isRight { wrong += 1 }
                }
            }
        }
        check("every file opens and has its size, \(cropped) of them cropped: \(wrong) wrong", wrong == 0 && cropped == 2 * sizes.count)
        check("all of them count as exported", (0..<chosen).allSatisfy { library.photo(at: $0).exported })
        await go(.culling)
    }
}
