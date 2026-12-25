/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import CryptoKit

/// Import from a memory card. A plain folder stands in for the card, so that macOS has
/// nothing to ask for.
extension SelfTest {
    private var target: String { Card.real(options["--copy-to"] ?? "") }

    /// Contents and dates of all files in a folder, by their paths in it.
    private func contents(_ folder: String) -> [String: String] {
        var all: [String: String] = [:]
        for name in (try? FileManager.default.subpathsOfDirectory(atPath: folder)) ?? [] where !name.hasSuffix(".DS_Store") {
            var info = stat()
            guard lstat(folder + "/" + name, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: folder + "/" + name), options: .alwaysMapped) else { continue }
            all[name] = SHA256.hash(data: data).description + " \(info.st_mtimespec.tv_sec)"
        }
        return all
    }

    private func opened(_ card: String) async -> CopyModel? {
        library.offerCopy([card])
        guard let model = library.choosing else { return nil }
        _ = await wait(5) { window.attachedSheet != nil }
        _ = await wait(120) { model.source != nil && model.isCurrent }
        return model
    }

    /// The whole way: the window, a copy that is stopped, one that goes on, and once more when everything is there.
    func importingCard(_ card: String) async {
        let before = contents(card), old = library.photos.count
        check("the folder is a card: \(Card.name(card))", Card.isCard(card) && !Card.isCard(target))
        let begin = CACurrentMediaTime()
        guard let model = await opened(card) else { return check("the window opens", false) }
        let photos = model.plan.photos
        say("looked at \(model.source?.groups.count ?? 0) photos in \(Int((CACurrentMediaTime() - begin) * 1000)) ms")
        check("the window shows \(photos) photos, \(Card.size(model.plan.bytes)): \(model.plan.notes)", photos > 0 && window.attachedSheet != nil)
        await pictureIfAsked("card-start")
        model.base = card; _ = await wait(5) { model.isCurrent }
        check("the card itself is no place for them: \(model.problem ?? "")", model.problem != nil && !model.canCopy)
        await pictureIfAsked("card-problem")
        model.base = target
        model.subfolder = .usualFolder
        model.names = nil
        model.job = ""; await settle()
        await type("Harbor"); _ = await wait(5) { model.isCurrent }
        check("typing goes into the job name: “\(model.job)”", model.job == "Harbor")
        check("the subfolder follows: \(model.plan.rows.first?.new ?? "none")", model.plan.rows.allSatisfy { $0.new.contains("_Harbor/\((($0.old as NSString).deletingPathExtension))") } && model.canCopy)
        model.names = .usual; _ = await wait(5) { model.isCurrent }
        check("new names: \(model.plan.rows.first?.new ?? "none")", model.plan.rows.first?.new.contains("_Harbor_001.") ?? false)
        await pictureIfAsked("card-names")
        model.editing = .names; await pause(0.4)
        await pictureIfAsked("card-blocks")
        model.editing = .subfolder; await pause(0.4)
        await pictureIfAsked("card-subfolder")
        model.editing = nil
        check("no photo is copied before one says so", library.photos.count == old && contents(target).isEmpty)

        press("\r", .command)
        _ = await wait(10) { library.isCopying }
        check("Cmd+Return begins, and the window closes", library.isCopying && library.choosing == nil)
        _ = await wait(60) { library.photos.count - old >= 3 }
        check("photos show while others are still being copied: \(library.photos.count - old)", library.isCopying && library.photos.count - old < photos)
        check("no renaming meanwhile", !library.canRename)
        await pictureIfAsked("card-copying")
        library.stopCopying()
        _ = await wait(30) { !library.isCopying }
        await settle()
        let half = library.photos.count - old
        check("stopped: \(library.copying?.result ?? "")", half > 0 && half < photos && library.copying?.result?.contains("Import the card again") ?? false)
        check("\(half) photos are there, and nothing else", contents(target).keys.allSatisfy { !$0.contains(".timor-") } && library.photos.filter { $0.path.hasPrefix(target) }.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        await pictureIfAsked("card-stopped")

        guard let rest = await opened(card) else { return check("the window opens again", false) }
        check("it leaves out what was copied: \(rest.plan.notes)", rest.plan.before == half && rest.plan.photos == photos - half && rest.names == .usual && rest.job == "Harbor")
        await pictureIfAsked("card-again")
        let start = CACurrentMediaTime(), bytes = rest.plan.bytes
        library.copy(rest)
        _ = await wait(10) { library.isCopying }
        _ = await wait(600) { !library.isCopying }
        let seconds = CACurrentMediaTime() - start
        say("copied \(Card.size(bytes)) in \(String(format: "%.1f", seconds)) s, \(Card.size(Int64(Double(bytes) / seconds))) a second")
        await settle(); await pause(0.6)
        check("all are there: \(library.copying?.result ?? "")", library.photos.count - old == photos && library.copying?.problems.isEmpty ?? false)
        await pictureIfAsked("card-copied")
        await checkCard(card, before)
        let times = Set(library.photos.map(\.imported))
        check("each copy is one import: \(times.count)", times.count == 2)

        guard let last = await opened(card) else { return check("the window opens a third time", false) }
        check("nothing is left to copy: \(last.plan.notes)", last.plan.before == photos && last.plan.isEmpty && !last.canCopy)
        await pictureIfAsked("card-nothing")
        press("\u{1b}"); await pause(0.5)
        check("Esc closes the window", library.choosing == nil && window.attachedSheet == nil)
    }

    /// Every photo is the same as on the card, its number is right, and the card is as it was.
    private func checkCard(_ card: String, _ before: [String: String]) async {
        let now = contents(target), names = now.keys.sorted()
        check("the card is as it was", contents(card) == before)
        check("every file on the card is there once, whole and with its date", now.values.sorted() == before.values.sorted())
        let numbers = Dictionary(grouping: names, by: { ($0 as NSString).deletingLastPathComponent }).values.map { Set($0.map { String((($0 as NSString).deletingPathExtension).suffix(3)) }).sorted() }
        check("the numbers have no gaps in \(numbers.count) folders", numbers.allSatisfy { all in all.enumerated().allSatisfy { Int($1) == $0 + 1 } })
        check("the photos know their first names", library.photos.filter { $0.path.hasPrefix(target) }.allSatisfy { before.keys.map { ($0 as NSString).lastPathComponent }.contains($0.original) })
    }

    /// Ends the app the hard way in the middle of a copy.
    func leaveCopying(_ card: String) async {
        guard let model = await opened(card) else { return check("the window opens", false) }
        model.base = target
        model.subfolder = .usualFolder
        model.names = .usual
        model.job = "Harbor"; _ = await wait(5) { model.isCurrent }
        library.copy(model)
        _ = await wait(60) { library.isCopying && library.photos.count >= 5 }
        say("\(library.photos.count) of \(model.plan.photos) photos are copied")
        try? log.write(toFile: out + "/report.txt", atomically: true, encoding: .utf8)
        kill(getpid(), SIGKILL)
    }

    func goOnCopying(_ card: String) async {
        let before = contents(card), there = library.photos.count
        check("it says what happened: \(library.copying?.result ?? "nothing")", library.copying?.result?.contains("Metus Obscura was closed") ?? false)
        check("\(there) photos are there, all with their files, and nothing else", there >= 5 && contents(target).count >= there
              && contents(target).keys.allSatisfy { !$0.contains(".timor-") } && library.photos.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        await pictureIfAsked("card-after-quit")
        guard let model = await opened(card) else { return check("the window opens", false) }
        check("it goes on after them: \(model.plan.notes)", model.plan.before == there && model.canCopy)
        library.copy(model)
        _ = await wait(10) { library.isCopying }
        _ = await wait(600) { !library.isCopying }
        await settle()
        check("the rest is copied: \(library.copying?.result ?? "")", library.photos.count == there + model.plan.photos)
        await checkCard(card, before)
    }
}
