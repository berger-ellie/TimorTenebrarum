/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation

// Checks copying from a memory card on made-up files, without a window and without the
// engine. Plain folders stand in for the card. copy-test.sh runs it.
//   plans FOLDER               what goes where, and under which name
//   copies FOLDER              copies, with cards and disks that fail
//   run FOLDER NAMES [POINT]   one copy that goes on where the last one ended; stops itself at a point
//   recover FOLDER [POINT]     what the app does at its start
//   look FOLDER                what is there

setvbuf(stdout, nil, _IOLBF, 0)
var failures = 0
func check(_ what: String, _ ok: Bool) {
    if !ok { failures += 1 }
    print((ok ? "ok      " : "FAILED  ") + what)
}
func same<T: Equatable>(_ what: String, _ got: T, _ expected: T) {
    if got == expected { print("ok      \(what): \(got)") } else { failures += 1; print("FAILED  \(what): \(got), expected \(expected)") }
}

typealias Block = NamePattern.Block
let files = FileManager.default
let numbered = NamePattern([Block(.job), Block(.sequence)], ["", "_", ""])

func photo(_ id: Int, _ path: String, original: String = "", removed: Bool = false, taken: Date? = nil) -> Photo {
    let name = (path as NSString).lastPathComponent
    return Photo(id: Int32(id), path: path, name: name, folder: (path as NSString).deletingLastPathComponent, isRaw: !["jpg", "hif"].contains((name as NSString).pathExtension.lowercased()),
                 orientation: 1, width: 6000, height: 4000, taken: taken, exposure: 0.01, aperture: 2.8, iso: 100, focalLength: 50,
                 camera: "Fujifilm X-Pro3", lens: "XF35mmF1.4 R", maker: "Fujifilm", original: original, title: "", text: "", edited: false,
                 exported: false, imported: Date(), marks: Photo.Marks(removed: removed))
}

/// A made-up file, different for every name and as long as `size`.
func put(_ path: String, size: Int = 200_000, _ seed: String = "") {
    try? files.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    var state = ((path as NSString).lastPathComponent + seed).utf8.reduce(UInt64(5381)) { $0 &* 33 &+ UInt64($1) }
    let data = Data((0..<size).map { _ in state = state &* 6364136223846793005 &+ 1442695040888963407; return UInt8(truncatingIfNeeded: state >> 33) })
    _ = files.createFile(atPath: path, contents: data)
}
func list(_ folder: String) -> [String] { ((try? files.subpathsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasSuffix(".DS_Store") }.sorted() }
func contents(_ path: String) -> Data? { files.contents(atPath: path) }

/// Taken on 23 December 2026 at 14:05:09, or on the next day if the name has a 9 in it.
func facts(_ path: String) -> Photo? {
    let isLate = (path as NSString).lastPathComponent.contains("9")
    return photo(0, path, taken: Date(timeIntervalSince1970: 1_798_034_709 + (isLate ? 86400 : 0)))
}

/// The card: photos in two folders with files that belong to them, and things that are not photos.
func makeCard(_ card: String) {
    for name in ["IMG_0001.RAF", "IMG_0001.JPG", "IMG_0002.RAF", "IMG_0002.WAV", "IMG_0003.JPG", "IMG_0009.RAF", "IMG_0009.xmp", "MVI_0005.MOV", "._IMG_0001.RAF"] {
        put("\(card)/DCIM/100_FUJI/\(name)")
    }
    put("\(card)/DCIM/101_FUJI/IMG_0001.RAF", "other")
    put("\(card)/MISC/INDEX.DAT", size: 10)
}
/// The first one is a raw file with a JPEG, which are one photo.
let onCard = 5

func source(_ card: String, known: [Photo] = []) -> (CardSource, Twins) {
    var source = CardSource([card])
    let twins = Twins()
    source.look(facts) { _ in true }
    source.compare(with: known, twins)
    return (source, twins)
}

// MARK: plans

func plans(_ work: String) {
    let card = work + "/card", to = work + "/to"
    makeCard(card)
    try? files.createDirectory(atPath: to, withIntermediateDirectories: true)
    func plan(_ subfolder: NamePattern = NamePattern([], []), _ names: NamePattern? = nil, job: String = "Harbor", known: [Photo] = []) -> CopyPlan {
        let (source, twins) = source(card, known: known)
        return CopyPlan(source, to: to, subfolder: subfolder, names: names, job: job, twins)
    }
    func names(_ plan: CopyPlan) -> String { plan.rows.map { "\($0.old)=\($0.new)" }.joined(separator: " ") }

    print("- what a card is")
    check("a folder with DCIM in it", Card.isCard(card) && Card.isCard(card + "/DCIM") && Card.isCard(card + "/DCIM/100_FUJI"))
    check("other folders are not", !Card.isCard(to) && !Card.isCard(work))
    same("its name", Card.name(card + "/DCIM/100_FUJI"), "card")
    check("nothing is copied onto the card", Card.problem(card, from: [card], bytes: 0)?.contains("on the card") ?? false)
    same("a good folder", Card.problem(to, from: [card], bytes: 0), nil)
    check("a folder that is gone", Card.problem(work + "/nowhere", from: [card], bytes: 0)?.contains("can’t be found") ?? false)
    check("a full disk", Card.problem(to, from: [card], bytes: 1 << 60)?.contains("not enough room") ?? false)

    print("- what is on it")
    let all = source(card).0
    same("photos with what belongs to them", all.groups.count, onCard)
    same("one of them", all.groups[0].files.map(\.name), ["IMG_0001.RAF", "IMG_0001.JPG"])
    same("with a spoken note", all.groups[1].files.map(\.name), ["IMG_0002.RAF", "IMG_0002.WAV"])
    same("movies", all.movies, 1)
    same("the same folder twice", CardSource([card, card + "/DCIM/100_FUJI"]).groups.count, onCard)

    print("- names")
    let kept = plan()
    same("the camera's names", names(kept), "IMG_0001.RAF=IMG_0001.RAF IMG_0001.JPG=IMG_0001.JPG IMG_0002.RAF=IMG_0002.RAF IMG_0002.WAV=IMG_0002.WAV "
         + "IMG_0003.JPG=IMG_0003.JPG IMG_0009.RAF=IMG_0009.RAF IMG_0009.xmp=IMG_0009.xmp IMG_0001.RAF=IMG_0001-2.RAF")
    same("photos and bytes", [kept.photos, Int(kept.bytes)], [onCard, 8 * 200_000])
    check("it says why: \(kept.notes)", kept.notes.contains { $0.contains("because another one has the name") } && kept.notes.contains { $0.contains("1 movie") } && kept.notes.contains { $0.hasPrefix("3 more files") })
    let sorted = plan(NamePattern([Block(.date), Block(.job)], ["", "_", ""]), numbered)
    same("new names in folders by date", names(sorted), "IMG_0001.RAF=2026-12-23_Harbor/Harbor_001.RAF IMG_0001.JPG=2026-12-23_Harbor/Harbor_001.JPG "
         + "IMG_0002.RAF=2026-12-23_Harbor/Harbor_002.RAF IMG_0002.WAV=2026-12-23_Harbor/Harbor_002.WAV IMG_0003.JPG=2026-12-23_Harbor/Harbor_003.JPG "
         + "IMG_0009.RAF=2026-12-24_Harbor/Harbor_001.RAF IMG_0009.xmp=2026-12-24_Harbor/Harbor_001.xmp IMG_0001.RAF=2026-12-23_Harbor/Harbor_004.RAF")
    same("folders", sorted.folders.map { ($0 as NSString).lastPathComponent }, ["2026-12-23_Harbor", "2026-12-24_Harbor"])
    let alike = plan(NamePattern([], []), NamePattern([Block(.job)], []))
    same("names that are all the same", alike.rows.map(\.new).filter { $0.hasSuffix("RAF") || $0.hasSuffix("003.JPG") }, ["Harbor.RAF", "Harbor-2.RAF", "Harbor-4.RAF", "Harbor-5.RAF"])
    check("without a job: \(plan(NamePattern([Block(.job)], []), nil, job: " ").notes.last ?? "")", plan(NamePattern([Block(.job)], []), nil, job: "").rows[0].new == "IMG_0001.RAF")
    check("no name at all: \(plan(NamePattern([], []), NamePattern([], [])).problem ?? "")", plan(NamePattern([], []), NamePattern([], [])).problem != nil)
    check("too long: \(plan(NamePattern([], []), numbered, job: String(repeating: "x", count: 250)).problem ?? "")",
          plan(NamePattern([], []), numbered, job: String(repeating: "x", count: 250)).problem?.contains("too long") ?? false)

    print("- raw files with a HEIF")
    let pairs = work + "/pairs/card"
    for name in ["IMG_0001.RAF", "IMG_0001.HIF", "IMG_0002.RAF", "IMG_0002.HIF", "IMG_0003.HIF"] { put("\(pairs)/DCIM/100_FUJI/\(name)") }
    func planPairs(known: [Photo] = []) -> CopyPlan {
        let (source, twins) = source(pairs, known: known)
        return CopyPlan(source, to: work + "/pairs/to", subfolder: NamePattern([], []), names: nil, job: "", twins)
    }
    let five = planPairs()
    check("are one photo: \(five.photos), \(five.notes)", five.photos == 3 && five.rows.count == 5 && five.notes.contains { $0.hasPrefix("2 more files") })
    for name in ["IMG_0001.RAF", "IMG_0001.HIF"] { try? files.createDirectory(atPath: work + "/pairs/to", withIntermediateDirectories: true); try? files.copyItem(atPath: "\(pairs)/DCIM/100_FUJI/\(name)", toPath: "\(work)/pairs/to/\(name)") }
    check("also when they are there already", planPairs().photos == 2 && planPairs().notes.contains { $0.hasPrefix("1 photo is on this Mac") })
    let known = planPairs(known: ["RAF", "HIF"].enumerated().map { photo($0 + 1, "\(work)/pairs/to/IMG_0001.\($1)") })
    check("and when they were copied before", known.photos == 2 && known.before == 1)

    print("- numbers go on")
    for name in ["Harbor_007.RAF", "harbor_012.jpg", "Harbor_99.txt", "Harbor_013-2.RAF", "Other_044.RAF"] { put("\(to)/\(name)", size: 10) }
    let more = plan(NamePattern([], []), numbered)
    same("after the last one", more.rows.first?.new, "Harbor_013.RAF")
    check("and it says so", more.notes.contains { $0.contains("go on from 13") })
    var late = numbered
    late[.sequence]?.start = 500
    same("unless they start later", plan(NamePattern([], []), late).rows.first?.new, "Harbor_500.RAF")
    let words = NamePattern([Block(.camera, .model), Block(.sequence, .digits4), Block(.date, .words)], ["", " ", ", ", ""])
    same("in a longer pattern", words.highest(in: ["X-Pro3 0041, 23 Dec 2026", "X-Pro3 0044, 24 Dec 2026", "Z 7II 0050, 23 Dec 2026", "IMG_0077"], like: [NameFacts(facts("a.RAF")!)], job: ""), 44)
    same("signs", NamePattern([Block(.job), Block(.sequence)], ["(", "+", ")"]).highest(in: ["(A-B+09)", "(AxB+10)"], like: [NameFacts()], job: "A/B"), 9)

    print("- photos that were copied before")
    let harbor = work + "/before/Harbor_001"
    try? files.createDirectory(atPath: work + "/before", withIntermediateDirectories: true)
    for ending in [".RAF", ".JPG"] { try? files.copyItem(atPath: "\(card)/DCIM/100_FUJI/IMG_0001\(ending)", toPath: harbor + ending) }
    let both = [photo(1, harbor + ".RAF", original: "IMG_0001.RAF"), photo(2, harbor + ".JPG", original: "IMG_0001.JPG")]
    let later = plan(known: both)
    check("are left out", later.before == 1 && later.photos == onCard - 1 && later.notes.contains { $0.contains("1 photo was copied before") })
    same("the other photo with that name is not", later.rows.last?.new, "IMG_0001.RAF")
    try? files.removeItem(atPath: harbor + ".JPG")
    same("one that is gone since comes back to the other", plan(known: both).rows.first?.new.hasSuffix("before/Harbor_001.JPG"), true)
    try? files.removeItem(atPath: harbor + ".RAF")
    check("if both are gone they are copied again", plan(known: both).photos == onCard)
    try? files.copyItem(atPath: "\(card)/DCIM/100_FUJI/IMG_0001.RAF", toPath: harbor + ".RAF")
    let removed = plan(known: [photo(1, harbor + ".RAF", original: "IMG_0001.RAF", removed: true)])
    check("one that was taken out of the library is only added again", removed.there.map(\.to) == [harbor + ".RAF"] && removed.before == 0)
    if let file = FileHandle(forWritingAtPath: harbor + ".RAF") { _ = try? file.seek(toOffset: 199_990); file.write(Data([1, 2, 3])); try? file.close() }
    check("one with another end is not the same", plan(known: both).before == 0)
    for name in ["IMG_0003.JPG", "IMG_0002.RAF"] { try? files.copyItem(atPath: "\(card)/DCIM/100_FUJI/\(name)", toPath: "\(to)/\(name)") }
    let byHand = plan()
    same("copied by hand into the same folder", byHand.there.map { ($0.to as NSString).lastPathComponent }, ["IMG_0002.RAF", "IMG_0003.JPG"])
    check("the note that belongs to one follows", byHand.rows.contains { $0.new == "IMG_0002.WAV" })
    put(to + "/IMG_0009.RAF", "somebody else's")
    same("another file with that name", plan().rows.first { $0.old == "IMG_0009.RAF" }?.new, "IMG_0009-2.RAF")
    same("goes with its other files", plan().rows.first { $0.old == "IMG_0009.xmp" }?.new, "IMG_0009-2.xmp")
}

// MARK: copies

func copies(_ work: String) {
    var number = 0
    func attempt(_ what: String, card changed: ((String) -> Void)? = nil, _ prepare: (Copier, String, CopyPlan) -> Void) -> (outcome: Copier.Outcome, place: String, placed: [[CopyPlan.File]]) {
        number += 1
        let place = "\(work)/copy-\(number)", card = place + "/card", to = place + "/to"
        makeCard(card)
        changed?(card)
        try? files.createDirectory(atPath: to, withIntermediateDirectories: true)
        let (source, twins) = source(card)
        let plan = CopyPlan(source, to: to, subfolder: NamePattern([Block(.date)], []), names: numbered, job: "Harbor", twins)
        let copier = Copier(URL(fileURLWithPath: place + "/copies"))
        var placed: [[CopyPlan.File]] = []
        prepare(copier, place, plan)
        let then = copier.placed, before = state(card)
        copier.placed = { placed.append($0); then($0) }
        let outcome = copier.copy(plan.groups, card: "card", to: to, imported: Date())
        // or somebody has moved the card or the folder
        let isWhole = placed.joined().allSatisfy { file in contents(file.from).map { $0 == contents(file.to) } ?? (contents(file.to) != nil) || !files.fileExists(atPath: to) }
        check("\(what): \(outcome.words("to"))", isWhole && CopyPlan.count(placed.joined()) == outcome.photos)
        check("  no hidden files are left", !list(to).contains { $0.contains(".timor-") })
        if files.fileExists(atPath: card) { check("  the card is as it was", state(card) == before) }
        return (outcome, place, placed)
    }

    print("- a copy")
    var steps = 0
    let good = attempt("all of it") { copier, _, _ in copier.goesOn = { _, _ in steps += 1 } }
    check("  every photo is told as soon as it is there", good.placed.count == onCard && good.outcome.photos == onCard && good.outcome.end == .done && steps > onCard)
    same("  names", list(good.place + "/to"), ["2026-12-23", "2026-12-23/Harbor_001.JPG", "2026-12-23/Harbor_001.RAF", "2026-12-23/Harbor_002.RAF", "2026-12-23/Harbor_002.WAV",
                                               "2026-12-23/Harbor_003.JPG", "2026-12-23/Harbor_004.RAF", "2026-12-24", "2026-12-24/Harbor_001.RAF", "2026-12-24/Harbor_001.xmp"])
    let old = (try? files.attributesOfItem(atPath: good.place + "/card/DCIM/100_FUJI/IMG_0001.RAF"))?[.modificationDate] as? Date
    let new = (try? files.attributesOfItem(atPath: good.place + "/to/2026-12-23/Harbor_001.RAF"))?[.modificationDate] as? Date
    check("  and the dates of the files", old != nil && abs(old!.timeIntervalSince(new ?? .distantPast)) < 1)
    let simple = attempt("on a disk that can't refuse to replace files") { copier, _, _ in copier.isSimpleDisk = true }
    check("  works too", simple.outcome.photos == onCard)
    let empty = attempt("an empty file", card: { put($0 + "/DCIM/100_FUJI/IMG_0002.RAF", size: 0) }) { _, _, _ in }
    check("  is copied like the others", empty.outcome.photos == onCard)

    print("- a card that fails")
    let gone = attempt("pulled in the middle") { copier, place, _ in
        copier.cannotRead = { path, at in
            guard path.hasSuffix("IMG_0003.JPG") else { return 0 }
            try? files.moveItem(atPath: place + "/card", toPath: place + "/pulled")
            return EIO
        }
    }
    check("  what was copied stays", gone.outcome.end == .cardGone && gone.outcome.photos == 2 && gone.outcome.problems.isEmpty && list(gone.place + "/to").count == 5)
    let device = attempt("the card says that it is gone") { copier, _, _ in copier.cannotRead = { path, _ in path.hasSuffix("0001.JPG") ? ENXIO : 0 } }
    check("  before the first photo was complete", device.outcome.end == .cardGone && device.outcome.photos == 0 && list(device.place + "/to").isEmpty)
    let damaged = attempt("a damaged file") { copier, _, _ in copier.cannotRead = { path, _ in path.hasSuffix("0002.RAF") ? EIO : 0 } }
    check("  the others are copied, also the one that belongs to it", damaged.outcome.end == .done && damaged.outcome.photos == onCard - 1 && damaged.outcome.problems.count == 1
          && files.fileExists(atPath: damaged.place + "/to/2026-12-23/Harbor_002.WAV"))
    let changed = attempt("a file that has changed meanwhile", card: nil) { _, place, _ in
        put(place + "/card/DCIM/100_FUJI/IMG_0003.JPG", size: 5)
    }
    check("  is left out", changed.outcome.problems.count == 1 && changed.outcome.photos == onCard - 1)

    print("- a disk that fails")
    let full = attempt("it is full") { copier, _, _ in copier.cannotWrite = { path, _ in path.hasSuffix("003.JPG") ? ENOSPC : 0 } }
    check("  stops", full.outcome.end == .full && full.outcome.photos == 2)
    let away = attempt("the folder is gone") { copier, place, _ in
        copier.cannotWrite = { path, _ in
            guard path.hasSuffix("003.JPG") else { return 0 }
            try? files.moveItem(atPath: place + "/to", toPath: place + "/away")
            return EIO
        }
    }
    check("  stops", away.outcome.end == .folderGone && away.outcome.photos == 2)
    let bad = attempt("a copy that is not the same") { copier, place, _ in
        copier.reached = { point in
            let part = place + "/to/2026-12-23/.Harbor_003.JPG.timor-part"
            if point == "written", let file = FileHandle(forWritingAtPath: part) { file.write(Data([0, 1, 2])); try? file.close() }
        }
    }
    check("  is found and left out", bad.outcome.problems.count == 1 && bad.outcome.photos == onCard - 1 && !files.fileExists(atPath: bad.place + "/to/2026-12-23/Harbor_003.JPG"))
    let taken = attempt("somebody takes a name meanwhile") { copier, place, _ in
        copier.reached = { if $0 == "complete" { _ = files.createFile(atPath: place + "/to/2026-12-23/Harbor_001.RAF", contents: Data("mine".utf8)) } }
    }
    check("  that file stays, and the photo with its JPEG is left out", contents(taken.place + "/to/2026-12-23/Harbor_001.RAF") == Data("mine".utf8)
          && !files.fileExists(atPath: taken.place + "/to/2026-12-23/Harbor_001.JPG") && taken.outcome.problems.count == 1 && taken.outcome.photos == onCard - 1)

    print("- stopping")
    let stopped = attempt("after the first photo") { copier, _, _ in copier.placed = { [copier] _ in copier.isStopped = true } }
    check("  what is there stays", stopped.outcome.end == .stopped && list(stopped.place + "/to") == ["2026-12-23", "2026-12-23/Harbor_001.JPG", "2026-12-23/Harbor_001.RAF"])
    let early = attempt("in the middle of a file") { copier, _, _ in copier.reached = { [copier] in if $0 == "piece" { copier.isStopped = true } } }
    check("  nothing is left", early.outcome.end == .stopped && list(early.place + "/to").isEmpty)
    check("  the list stays until the library has the photos", Copier(URL(fileURLWithPath: early.place + "/copies")).records.count == 1)
}

/// Names, sizes, dates and contents of everything in a folder.
func state(_ folder: String) -> [String] {
    list(folder).map { name in
        let facts = try? files.attributesOfItem(atPath: folder + "/" + name)
        return "\(name) \(facts?[.size] ?? 0) \((facts?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) \(contents(folder + "/" + name)?.hashValue ?? 0)"
    }
}

// MARK: one copy after another, with forced quits

/// What the library would know, as lines with a path and a first name.
func library(_ place: String) -> [Photo] {
    let lines = (try? String(contentsOfFile: place + "/library", encoding: .utf8))?.split(separator: "\n") ?? []
    return lines.enumerated().map { k, line in
        let parts = line.split(separator: "|").map(String.init)
        return photo(k + 1, parts[0], original: parts[1])
    }
}
func remember(_ place: String, _ photos: [CopyPlan.File]) {
    let known = Set(library(place).map(\.path)), new = photos.filter { !known.contains($0.to) }
    let text = ((try? String(contentsOfFile: place + "/library", encoding: .utf8)) ?? "") + new.map { "\($0.to)|\($0.original)\n" }.joined()
    try? text.write(toFile: place + "/library", atomically: true, encoding: .utf8)
}
/// "file:3" is the third time that a file is complete.
func stopAt(_ copier: Copier, _ point: String?) {
    guard let point else { return }
    let parts = point.split(separator: ":"), name = String(parts[0])
    var left = parts.count > 1 ? Int(parts[1])! : 1
    copier.reached = { if $0 == name { left -= 1; if left == 0 { kill(getpid(), SIGKILL) } } }
}

func run(_ place: String, _ kind: String, _ point: String?) {
    let card = place + "/card", to = place + "/to", (source, twins) = source(card, known: library(place))
    let plan = CopyPlan(source, to: to, subfolder: NamePattern([Block(.date)], []), names: kind == "new" ? numbered : nil, job: "Harbor", twins)
    let copier = Copier(URL(fileURLWithPath: place + "/copies"))
    stopAt(copier, point)
    copier.placed = { files in remember(place, files.filter(\.isPhoto)); copier.reached("placed") }
    remember(place, plan.there)
    let outcome = copier.copy(plan.groups, card: "card", to: to, imported: Date())
    copier.forget(outcome.record)
    print(outcome.words("to", before: plan.before))
}

func recover(_ place: String, _ point: String?) {
    let copier = Copier(URL(fileURLWithPath: place + "/copies"))
    stopAt(copier, point)
    let all = copier.recover()
    for (outcome, _, photos) in all {
        remember(place, photos)
        copier.reached("known")
        if outcome.waitsFor == nil { copier.forget(outcome.record) }
        print(outcome.words("to"))
    }
    if all.isEmpty { print("nothing to finish") }
}

let arguments = CommandLine.arguments
switch arguments.count > 2 ? arguments[1] : "" {
case "plans": plans(arguments[2])
case "copies": copies(arguments[2])
case "card": makeCard(arguments[2] + "/card"); try? files.createDirectory(atPath: arguments[2] + "/to", withIntermediateDirectories: true)
case "run": run(arguments[2], arguments[3], arguments.count > 4 ? arguments[4] : nil)
case "recover": recover(arguments[2], arguments.count > 3 ? arguments[3] : nil)
case "look":
    let place = arguments[2], to = place + "/to", known = library(place)
    let photos = list(to).filter { ["RAF", "JPG"].contains(($0 as NSString).pathExtension) }
    print(photos.map { path in "\((known.first { $0.path == to + "/" + path }?.original) ?? "?")=\(path)" }.joined(separator: " "))
    print(Set(known.map(\.path)) == Set(photos.map { to + "/" + $0 }) && known.count == photos.count ? "library agrees" : "library is wrong: \(known.map(\.path))")
    print("other files: " + list(to).filter { !photos.contains($0) && ($0 as NSString).pathExtension != "" }.joined(separator: " "))
    // every file with what was on the card
    let onCard = Set(list(place + "/card").compactMap { contents(place + "/card/" + $0)?.hashValue })
    let isWhole = list(to).filter { ($0 as NSString).pathExtension != "" }.allSatisfy { onCard.contains(contents(to + "/" + $0)?.hashValue ?? 0) }
    print(isWhole ? "all are whole" : "some are damaged")
    print("lists: \(list(place + "/copies").count)")
default: print("usage: copy_test plans|copies|card|run|recover|look FOLDER ..."); exit(2)
}
if failures > 0 { print("\(failures) checks failed") }
exit(failures == 0 ? 0 : 1)
