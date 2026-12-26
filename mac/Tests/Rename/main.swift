/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation

// Checks new names, and renaming on made-up files, without a window and without
// the engine. rename-test.sh runs it.
//   names                      patterns only, nothing on the disk
//   files FOLDER               plans and renames in a new folder
//   run FOLDER new|old POINT   one rename, or going back; stops itself at a point
//   recover FOLDER [POINT]     what the app does at its start
//   shoot ENGINE DATA FOLDER WHAT...
//                              the same with real photos and the real library

setvbuf(stdout, nil, _IOLBF, 0)
var failures = 0
func check(_ what: String, _ ok: Bool) {
    if !ok { failures += 1 }
    print((ok ? "ok      " : "FAILED  ") + what)
}
func same<T: Equatable>(_ what: String, _ got: T, _ expected: T) {
    if got == expected { print("ok      \(what): \(got)") } else { failures += 1; print("FAILED  \(what): \(got), expected \(expected)") }
}
func milliseconds(_ work: () -> Void) -> Double {
    let begin = DispatchTime.now().uptimeNanoseconds
    work()
    return Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6
}

func photo(_ id: Int, _ path: String, taken: Date? = Date(timeIntervalSince1970: 1_798_034_709), maker: String = "Nikon", camera: String = "Nikon Z 7II",
           lens: String = "Z 50mm f/1.8 S", original: String = "", stars: Int = 0, isRaw: Bool = true) -> Photo {
    let name = (path as NSString).lastPathComponent
    return Photo(id: Int32(id), path: path, name: name, folder: (path as NSString).deletingLastPathComponent, isRaw: isRaw, orientation: 1,
                 width: 6000, height: 4000, taken: taken, exposure: 0.01, aperture: 2.8, iso: 100, focalLength: 50, camera: camera, lens: lens,
                 maker: maker, original: original, title: "", text: "", edited: false, exported: false, imported: Date(),
                 marks: Photo.Marks(stars: stars, label: .none, rejected: false, removed: false, tags: []))
}

typealias Block = NamePattern.Block

// MARK: names

func names() {
    let facts = NameFacts(taken: Date(timeIntervalSince1970: 1_798_034_709), maker: "Nikon", camera: "Nikon Z 7II", lens: "Z 50mm f/1.8 S",
                          original: "IMG_0042.NEF", stars: 4)
    func stem(_ pattern: NamePattern, _ facts: NameFacts, job: String = "Harbor", index: Int = 0, count: Int = 12) -> String {
        pattern.name(facts, job: job, index: index, count: count).stem
    }
    print("- every block in every format")
    let expected: [NamePattern.Kind: [String]] = [
        .date: ["2026-12-23", "23 Dec 2026", "20261223", "261223", "2026-12", "2026"], .time: ["14-05-09", "140509", "14-05"],
        .camera: ["Nikon Z 7II", "Z 7II", "Nikon-Z-7II"], .lens: ["Z 50mm f-1.8 S", "Z-50mm-f-1.8-S"], .original: ["IMG_0042", "0042"],
        .sequence: ["007", "7", "07", "0007", "00007", "000007"], .job: ["Old Harbor", "Old-Harbor"], .stars: ["4", "4 stars"]]
    for kind in NamePattern.Kind.allCases {
        for (format, name) in zip(kind.formats, expected[kind]!) {
            same("\(kind.title), \(kind.words(format))", stem(NamePattern([Block(kind, format)], []), facts, job: " Old  Harbor ", index: 6, count: 9), name)
        }
        check("\(kind.title): all \(kind.formats.count) formats were tried, each with words of its own",
              kind.formats.count == expected[kind]!.count && Set(kind.formats.map(kind.words)).count == kind.formats.count)
    }
    print("- the usual pattern")
    same("first", stem(.usual, facts), "2026-12-23_Harbor_001")
    same("last of 12", stem(.usual, facts, index: 11), "2026-12-23_Harbor_012")
    same("last of 1,200", stem(.usual, facts, index: 1199, count: 1200), "2026-12-23_Harbor_1200")
    same("first of 1,200", stem(.usual, facts, count: 1200), "2026-12-23_Harbor_0001")
    same("starting at 990", stem(NamePattern([Block(.sequence, start: 990)], []), facts, index: 0, count: 20), "0990")
    print("- missing values")
    let nothing = NameFacts(original: "a.jpg")
    let all = NamePattern([Block(.date), Block(.time), Block(.camera), Block(.lens), Block(.stars), Block(.sequence)], ["", "_", "_", "_", "_", "_", ""])
    same("no date, camera and lens", stem(all, nothing), "No date_No time_Unknown camera_No lens_0_001")
    same("which are missing", all.name(nothing, job: "", index: 0, count: 1).missing, [.date, .time, .camera, .lens])
    same("no job name in the middle", stem(.usual, facts, job: "  "), "2026-12-23_001")
    same("no job name in front", stem(NamePattern([Block(.job), Block(.sequence)], ["", "_", ""]), facts, job: ""), "001")
    same("no job name at the end", stem(NamePattern([Block(.date), Block(.job)], ["", "_", ""]), facts, job: ""), "2026-12-23")
    same("no job name and nothing else", stem(NamePattern([Block(.job)], []), facts, job: ""), "")
    same("a camera whose maker is unknown", stem(NamePattern([Block(.camera, .model)], []), NameFacts(camera: "iPhone XS")), "iPhone XS")
    same("a name without a number", stem(NamePattern([Block(.original, .number)], []), NameFacts(original: "harbor.jpg")), "harbor")
    same("a name with two numbers", stem(NamePattern([Block(.original, .number)], []), NameFacts(original: "B12_0345.x.jpg")), "0345")
    print("- characters")
    func allowed(_ text: String) -> String { NamePattern.allowed(text).0 }
    same("all that are not allowed", allowed("a/b\\c:d*e?f\"g<h>i|j#k%l\nm"), "a-b-c-d-e-f-g-h-i-j-k-l-m")
    same("which they were", NamePattern.allowed("a/b:c/").1, ["/", ":"])
    same("dots and spaces at the ends", allowed(" ..a. b. . "), "a. b")
    same("letters of other languages", allowed("Tromsø Æ ñ 港 🌊"), "Tromsø Æ ñ 港 🌊")
    same("an accent of its own is joined to its letter", allowed("e\u{301}").unicodeScalars.count, 1)
    same("names Windows keeps", ["con", "LPT1", "nul.a", "console", "COM0"].map(allowed), ["_con", "_LPT1", "_nul.a", "console", "COM0"])
    same("a job name with a slash", stem(.usual, facts, job: "Harbor/Pier 4"), "2026-12-23_Harbor-Pier 4_001")
    print("- changing a pattern")
    var pattern = NamePattern.usual
    pattern.remove(.job)
    same("without the job name", pattern, NamePattern([Block(.date), Block(.sequence)], ["", "_", ""]))
    pattern.add(.stars)
    same("with stars at the end", stem(pattern, facts), "2026-12-23_001_4")
    pattern.move(.stars, to: 0)
    same("with stars in front", stem(pattern, facts), "4_2026-12-23_001")
    pattern.setText("Shoot ", at: 0)
    pattern.setText(" by me", at: 3)
    same("with text around it", stem(pattern, facts), "Shoot 4_2026-12-23_001 by me")
    for kind in [NamePattern.Kind.stars, .date, .sequence] { pattern.remove(kind) }
    check("empty again, and one text is left", pattern.blocks.isEmpty && pattern.texts.count == 1)
    pattern.add(.date); pattern.add(.date)
    same("each block only once", pattern.blocks.count, 1)
    pattern.move(.job, to: 5); pattern.move(.date, to: 99); pattern.setText("x", at: 40)
    same("places that don't exist do no harm", pattern.blocks.count, 1)
    check("a pattern with too few or too many texts is mended", NamePattern([Block(.date)], []).texts.count == 2 && NamePattern([], ["a", "b"]).texts == ["a"])
}

// MARK: files

/// A folder with made-up files. What is in a file tells its first name.
struct Place {
    let path: String
    var ids: [String: Int] = [:]

    init(there path: String) { self.path = path }

    init(_ path: String, _ names: [String]) {
        self.path = path
        try! FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        for (k, name) in names.enumerated() {
            try! Data("this was \(name)".utf8).write(to: URL(fileURLWithPath: path + "/" + name))
            var times = [timeval(tv_sec: 1_700_000_000 + k, tv_usec: 5), timeval(tv_sec: 1_600_000_000 + k, tv_usec: Int32(k % 1000))]
            utimes(path + "/" + name, &times)
            ids[name] = k + 1
        }
    }

    var list: [String] { (try! FileManager.default.contentsOfDirectory(atPath: path)).sorted() }
    /// Everything but the names: number on the disk, contents, size, times of writing and making.
    var contents: [String] { list.map(state).sorted() }
    func state(_ name: String) -> String {
        var info = stat()
        lstat(path + "/" + name, &info)
        let text = (try? String(contentsOfFile: path + "/" + name, encoding: .utf8)) ?? "?"
        return "\(text)|\(info.st_ino)|\(info.st_size)|\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)|\(info.st_birthtimespec.tv_sec)|\(info.st_mode)"
    }
    /// First name: name now.
    var became: [String: String] {
        Dictionary(uniqueKeysWithValues: list.compactMap { name in
            (try? String(contentsOfFile: path + "/" + name, encoding: .utf8)).map { (String($0.dropFirst(9)), name) } })
    }
    func photos(_ names: [String]) -> [Photo] { names.map { photo(ids[$0]!, path + "/" + $0) } }
    /// The library knows all photos in the folder. JPEGs are photos of their own, unless `isPaired`.
    func source(_ names: [String], isPaired: Bool = false) -> RenameSource {
        RenameSource(photos(names), known: Dictionary(uniqueKeysWithValues: ids.compactMap { name, id in
            let ending = RenameSource.ending(name).lowercased()
            return ["cr3", "jpg", "hif"].contains(ending) ? (path + "/" + name, .init(id: Int32(id), isPaired: ending == "hif" || ending == "jpg" && isPaired)) : nil
        }))
    }
}

let numbered = NamePattern([Block(.sequence)], ["x_", ""])
func fixed(_ text: String) -> NamePattern { NamePattern([], [text]) }

/// Names that no pattern makes, for swaps and chains.
func rows(_ place: Place, _ names: [(String, String)]) -> [RenamePlan.Row] {
    names.enumerated().map { k, name in
        RenamePlan.Row(id: k, file: RenameSource.File(folder: place.path, name: name.0, tail: "", kind: .photo, photo: place.ids[name.0].map(Int32.init)), new: name.1)
    }
}

/// Stands in for the library.
final class Names {
    var all: [Int32: String] = [:], isFull = false
    func store(_ names: [(id: Int32, name: String)]) -> Bool {
        if isFull { return false }
        for (id, name) in names { all[id] = name }
        return true
    }
}

func files(_ work: String) {
    var number = 0
    var p = Place(work + "/files-0", [])
    func place(_ names: [String]) -> Place { number += 1; return Place(work + "/files-\(number)", names) }
    func renamer(_ names: Names = Names()) -> Renamer {
        let renamer = Renamer(URL(fileURLWithPath: work + "/lists-\(number)")), folder = work + "/files-\(number)"
        // the library knows all photos that were there at first
        func learn() { renamer.known = p.ids.reduce(into: [:]) { all, photo in all[Int32(photo.value)] = folder + "/" + (names.all[Int32(photo.value)] ?? photo.key) } }
        learn()
        renamer.store = { let isStored = names.store($0); learn(); return isStored }
        return renamer
    }
    func plan(_ place: Place, _ names: [String], _ pattern: NamePattern) -> [String: String] {
        Dictionary(uniqueKeysWithValues: RenamePlan(place.source(names), pattern, job: "").rows.map { ($0.file.name, $0.new) })
    }

    print("- files that belong together")
    p = place(["IMG_1.CR3", "IMG_1.JPG", "IMG_1.CR3.xmp", "IMG_1_01.CR3.xmp", "IMG_1_12.CR3.xmp", "IMG_1.CR3.dtdata", "IMG_1_01.CR3.dtdata",
                   "IMG_1.JPG.xmp", "IMG_1.WAV", "IMG_1.CR3.pp3", "IMG_2.CR3", "IMG_2.xmp", "IMG_10.CR3", "IMG_10.CR3.xmp", "IMG_1.txt", "notes.txt"])
    same("a raw file with all that belongs to it", plan(p, ["IMG_1.CR3", "IMG_2.CR3"], numbered),
         ["IMG_1.CR3": "x_001.CR3", "IMG_1.JPG": "x_001.JPG", "IMG_1.CR3.xmp": "x_001.CR3.xmp", "IMG_1_01.CR3.xmp": "x_001_01.CR3.xmp",
          "IMG_1_12.CR3.xmp": "x_001_12.CR3.xmp", "IMG_1.CR3.dtdata": "x_001.CR3.dtdata", "IMG_1_01.CR3.dtdata": "x_001_01.CR3.dtdata",
          "IMG_1.JPG.xmp": "x_001.JPG.xmp", "IMG_1.WAV": "x_001.WAV", "IMG_1.CR3.pp3": "x_001.CR3.pp3", "IMG_2.CR3": "x_002.CR3", "IMG_2.xmp": "x_002.xmp"])
    let bothVersions = p.source(["IMG_2.CR3", "IMG_2.CR3", "IMG_10.CR3"])
    same("two versions of one photo have one file, and one number", RenamePlan(bothVersions, numbered, job: "").rows.map(\.new), ["x_001.CR3", "x_001.xmp", "x_002.CR3", "x_002.CR3.xmp"])
    same("and count once", [bothVersions.asked, RenamePlan(bothVersions, numbered, job: "").photos], [2, 2])
    var made = RenamePlan(p.source(["IMG_1.CR3", "IMG_2.CR3"]), numbered, job: "")
    check("the window tells what goes along: \(made.notes)", made.notes.count == 3 && made.photos == 3)
    same("both halves chosen count once", RenamePlan(p.source(["IMG_1.CR3", "IMG_1.JPG", "IMG_2.CR3"]), numbered, job: "").rows.map(\.new).filter { $0.hasSuffix("CR3") },
         ["x_001.CR3", "x_002.CR3"])
    let before = p.contents
    let names = Names()
    var r = renamer(names)
    var outcome = r.rename(made.rows)
    same("renamed", p.list, ["IMG_1.txt", "IMG_10.CR3", "IMG_10.CR3.xmp", "notes.txt", "x_001.CR3", "x_001.CR3.dtdata", "x_001.CR3.pp3", "x_001.CR3.xmp", "x_001.JPG", "x_001.JPG.xmp",
                             "x_001.WAV", "x_001_01.CR3.dtdata", "x_001_01.CR3.xmp", "x_001_12.CR3.xmp", "x_002.CR3", "x_002.xmp"])
    same("contents and times", p.contents, before)
    same("in words", outcome.words, "Renamed 4 photos.")
    r = renamer(names) // as after a restart
    outcome = r.turn(r.last!.id, to: .old)
    same("undone after a restart", p.list, p.ids.keys.sorted())
    same("contents and times", p.contents, before)
    same("in words", outcome.words, "4 photos have their old names again.")
    check("nothing is left to undo", r.last == nil)
    outcome = r.turn(outcome.record, to: .new)
    check("and once more", p.list.contains("x_001_01.CR3.xmp") && r.last?.id == outcome.record && p.contents == before)

    p = place(["IMG_1.CR3", "IMG_1.HIF", "IMG_2.CR3", "IMG_2.HIF", "IMG_3.HIF"])
    made = RenamePlan(p.source(["IMG_1.CR3", "IMG_2.CR3", "IMG_3.HIF"]), numbered, job: "")
    same("a raw file and its HEIF are one photo", [made.photos, made.rows.count], [3, 5])
    check("the window says that the HEIFs go along: \(made.notes)", made.notes == ["2 more files have the same names as photos and go along."])
    let withHEIFs = Names()
    r = renamer(withHEIFs)
    outcome = r.rename(made.rows)
    same("  and so do the words afterwards", outcome.words, "Renamed 3 photos.")
    same("  all have their names", p.list, ["x_001.CR3", "x_001.HIF", "x_002.CR3", "x_002.HIF", "x_003.HIF"])
    same("  the library knows those of the HEIFs too", withHEIFs.all.count, 5)
    same("  and back", r.turn(outcome.record, to: .old).words, "3 photos have their old names again.")
    p = place(["IMG_1.CR3", "IMG_1.HIF", "IMG_1.JPG", "IMG_2.CR3", "IMG_2.JPG"])
    made = RenamePlan(p.source(["IMG_1.CR3", "IMG_2.CR3"], isPaired: true), numbered, job: "")
    check("so are one with its JPEG, and one with both: \(made.notes)", made.photos == 2 && made.rows.count == 5 && made.notes == ["3 more files have the same names as photos and go along."])
    made = RenamePlan(p.source(["IMG_1.CR3", "IMG_2.CR3"]), numbered, job: "")
    check("a JPEG that is shown is a photo: \(made.notes)", made.photos == 4 && made.notes.contains { $0.hasPrefix("2 photos that aren’t selected go along") })

    print("- a second version or another photo")
    p = place(["IMG_1.CR3", "IMG_1_01.CR3", "IMG_1_01.CR3.xmp", "IMG_1.CR3.xmp"])
    same("IMG_1_01.CR3.xmp belongs to IMG_1_01.CR3 if that is there", plan(p, ["IMG_1.CR3"], numbered), ["IMG_1.CR3": "x_001.CR3", "IMG_1.CR3.xmp": "x_001.CR3.xmp"])
    same("and goes with it", plan(p, ["IMG_1_01.CR3"], numbered), ["IMG_1_01.CR3": "x_001.CR3", "IMG_1_01.CR3.xmp": "x_001.CR3.xmp"])

    print("- clashes")
    func problems(_ place: Place, _ names: [String], _ pattern: NamePattern) -> [String] {
        RenamePlan(place.source(names), pattern, job: "").rows.compactMap { $0.problem?.words }
    }
    p = place(["a.CR3", "b.CR3", "B2.CR3", "Harbor.cr3", "Pier.JPG", "old.CR3.xmp", "old2.xmp", "é.CR3", "same.NEF"])
    same("two photos with one name", problems(p, ["a.CR3", "b.CR3"], fixed("n")), ["b.CR3 would get the same name", "a.CR3 would get the same name"])
    same("a name in the folder, in other letters", problems(p, ["a.CR3"], fixed("HARBOR")), ["Harbor.cr3 is in the folder already"])
    same("the other half of another photo", problems(p, ["a.CR3"], fixed("pier")), ["Pier.JPG is in the folder already"])
    same("the owner of old edits", problems(p, ["a.CR3"], fixed("old")), ["old.CR3.xmp is in the folder already"])
    same("the owner of old edits, Lightroom", problems(p, ["a.CR3"], fixed("old2")), ["old2.xmp is in the folder already"])
    same("an accent written in another way", problems(p, ["a.CR3"], fixed("e\u{301}")), ["é.CR3 is in the folder already"])
    same("too long", problems(p, ["a.CR3"], fixed(String(repeating: "n", count: 237))), ["This name is too long"])
    same("just short enough", problems(p, ["a.CR3"], fixed(String(repeating: "n", count: 236))), [])
    same("empty", problems(p, ["a.CR3"], fixed("..")), ["This name is empty"])
    same("its own name in other letters", problems(p, ["Harbor.cr3"], fixed("HARBOR")), [])
    made = RenamePlan(p.source(["same.NEF"]), fixed("same"), job: "")
    check("the same name changes nothing, and Rename is off", made.changes == 0 && !made.canRename && made.problems == 0)
    check("with clashes, Rename is off", !RenamePlan(p.source(["a.CR3", "b.CR3"]), fixed("n"), job: "").canRename)
    p = place(["one.CR3", "one_01.CR3.xmp", "two.CR3"])
    let versions = RenamePlan(p.source(["one.CR3", "two.CR3"]), NamePattern([Block(.original)], []), job: "")
    check("names that stay are no clash", versions.problems == 0)
    p = place(["a.CR3", "a_01.CR3.xmp", "b.CR3", "n_01.CR3"])
    same("a second version with the name of another photo", problems(p, ["a.CR3"], fixed("n")), ["n_01.CR3 is in the folder already"])

    p = place(["IMG_1.CR3", "IMG_1_01.CR3", "IMG_1_01.CR3.xmp"])
    same("a photo that keeps its name beside the edits of another one", problems(p, ["IMG_1.CR3"], NamePattern([Block(.original)], [])), [])
    p = place(["a.CR3", "a_01.CR3.xmp", "b.CR3"])
    same("two in one go", RenamePlan(p.source(["a.CR3", "b.CR3"]), NamePattern([Block(.sequence, .digits2, start: 0)], ["a_", ""]), job: "").rows.map { "\($0.new) \($0.problem?.words ?? "fine")" },
         ["a_00.CR3 fine", "a_00_01.CR3.xmp fine", "a_01.CR3 fine"])
    p = place(["a.CR3", "a_01.CR3.xmp", "n_01.CR3", "b_01.JPG"])
    let twice = RenamePlan(RenameSource([photo(1, p.path + "/a.CR3", original: "n.CR3"), photo(3, p.path + "/n_01.CR3")], known: [:]), NamePattern([Block(.original)], []), job: "")
    same("a second version and another photo, both new", twice.rows.compactMap { $0.problem?.words }, ["n_01.CR3.xmp would get the same name"])

    print("- changing places")
    p = place(["A.CR3", "B.CR3", "C.CR3", "D.CR3", "E.CR3", "F.CR3", "g.CR3", "H.CR3"])
    let still = p.contents
    r = renamer()
    outcome = r.rename(rows(p, [("A.CR3", "B.CR3"), ("B.CR3", "A.CR3"), ("C.CR3", "D.CR3"), ("D.CR3", "E.CR3"), ("E.CR3", "Z.CR3"), ("g.CR3", "G.CR3"), ("F.CR3", "f2.CR3")]))
    same("a swap, a chain, and other letters", p.became, ["A.CR3": "B.CR3", "B.CR3": "A.CR3", "C.CR3": "D.CR3", "D.CR3": "E.CR3", "E.CR3": "Z.CR3", "g.CR3": "G.CR3", "F.CR3": "f2.CR3", "H.CR3": "H.CR3"])
    same("contents and times", p.contents, still)
    outcome = r.turn(outcome.record, to: .old)
    check("and back", p.became.allSatisfy { $0 == $1 } && p.contents == still)
    outcome = r.rename(rows(p, [("A.CR3", "b.CR3"), ("B.CR3", "c.CR3"), ("C.CR3", "a.CR3")]))
    check("a circle of three in other letters", p.became["A.CR3"] == "b.CR3" && p.became["B.CR3"] == "c.CR3" && p.became["C.CR3"] == "a.CR3" && p.contents == still)
    p = place((1...20).map { "x_\(NamePattern.number($0, digits: 3)).CR3" })
    r = renamer()
    let shifted = RenamePlan(p.source(p.list), NamePattern([Block(.sequence, start: 2)], ["x_", ""]), job: "")
    check("every number one higher is no clash", shifted.canRename)
    outcome = r.rename(shifted.rows)
    check("and works", p.became["x_001.CR3"] == "x_002.CR3" && p.became["x_020.CR3"] == "x_021.CR3")

    print("- a disk that can't refuse a name that is taken, as some servers")
    p = place(["A.CR3", "B.CR3", "c.CR3", "D.CR3"])
    let simple = p.contents
    r = renamer()
    r.isSimpleDisk = true
    outcome = r.rename(rows(p, [("A.CR3", "B.CR3"), ("B.CR3", "A.CR3"), ("c.CR3", "C.CR3")]))
    check("a swap and other letters", p.became == ["A.CR3": "B.CR3", "B.CR3": "A.CR3", "c.CR3": "C.CR3", "D.CR3": "D.CR3"] && p.contents == simple)
    r.reached = { // somebody is faster
        if $0 == "list" { try! Data("someone's".utf8).write(to: URL(fileURLWithPath: p.path + "/e.CR3")) }
    }
    outcome = r.rename(rows(p, [("D.CR3", "E.CR3")]))
    check("a name taken in the last moment is not replaced: \(outcome.words)", outcome.failure != nil && p.list.contains("D.CR3")
          && (try! String(contentsOfFile: p.path + "/e.CR3", encoding: .utf8)) == "someone's")

    print("- files that can't be renamed")
    p = place(["a.CR3", "b.CR3", "b.JPG", "c.CR3", "d.CR3"])
    chflags(p.path + "/b.JPG", UInt32(UF_IMMUTABLE))
    try! FileManager.default.removeItem(atPath: p.path + "/c.CR3")
    let some = p.source(["a.CR3", "b.CR3", "c.CR3"])
    same("a locked JPEG keeps its raw file, and one is gone", some.leftOut.map { "\($0.name) \($0.reason)" }, ["b.CR3 locked", "c.CR3 missing"])
    same("two versions of it are still one photo", p.source(["b.CR3", "b.CR3"]).leftOut.count, 1)
    same("the others go on, without gaps in the numbers", RenamePlan(some, numbered, job: "").rows.map(\.new), ["x_001.CR3"])
    print("        " + RenameSource.Reason.allCases.map { $0.words(2) }.joined(separator: " "))
    chflags(p.path + "/b.JPG", 0)
    chmod(p.path, 0o555)
    same("a folder that can only be read", p.source(["a.CR3"]).leftOut.map(\.reason), [.folder])
    r = renamer()
    outcome = r.rename(rows(p, [("a.CR3", "n.CR3")]))
    check("if it was closed at the last moment: \(outcome.words)", outcome.failure != nil && !outcome.isStuck && r.records.isEmpty)
    chmod(p.path, 0o755)
    same("nothing changed", p.list, ["a.CR3", "b.CR3", "b.JPG", "d.CR3"])
    outcome = r.rename(rows(p, [("a.CR3", "n.CR3"), ("b.CR3", "D.cr3")]))
    check("a name taken at the last moment: \(outcome.words)", outcome.failure != nil && p.list == ["a.CR3", "b.CR3", "b.JPG", "d.CR3"])

    print("- something goes wrong in the middle")
    p = place(["A.CR3", "B.CR3", "C.CR3", "D.CR3"])
    let whole = p.contents
    let library = Names()
    r = renamer(library)
    let swap = rows(p, [("A.CR3", "B.CR3"), ("B.CR3", "A.CR3"), ("C.CR3", "c1.CR3"), ("D.CR3", "d1.CR3")])
    r.canMove = { $0 == "D.CR3" ? EIO : 0 }
    outcome = r.rename(swap)
    check("one file fails, all go back: \(outcome.words)", p.became.allSatisfy { $0 == $1 } && p.contents == whole && r.records.isEmpty && library.all.isEmpty)
    r.canMove = { _ in 0 }
    library.isFull = true
    outcome = r.rename(swap)
    check("the library fails, all go back: \(outcome.words)", p.became.allSatisfy { $0 == $1 } && p.contents == whole && r.records.isEmpty)
    library.isFull = false
    var moved = 0
    r.canMove = { _ in moved += 1; return moved > 3 ? EIO : 0 } // the disk is gone in the middle
    outcome = r.rename(swap)
    check("the disk goes away: \(outcome.words)", outcome.isStuck && r.records.count == 1)
    r = renamer(library)
    outcome = r.recover()[0]
    check("the next start: \(outcome.words)", p.became["A.CR3"] == "B.CR3" && p.became["D.CR3"] == "d1.CR3" && p.contents == whole && r.last != nil)
    chmod(work + "/lists-\(number)", 0o555)
    p.ids["c1.CR3"] = 3
    outcome = r.rename(rows(p, [("c1.CR3", "c2.CR3")]))
    chmod(work + "/lists-\(number)", 0o755)
    check("no list, no rename: \(outcome.words)", p.list.contains("c1.CR3"))

    print("- undo after others were there")
    p = place(["a.CR3", "b.CR3", "c.CR3", "d.CR3", "e.CR3"])
    r = renamer()
    outcome = r.rename(rows(p, ["a", "b", "c", "d", "e"].map { ("\($0).CR3", "n\($0).CR3") }))
    try! FileManager.default.removeItem(atPath: p.path + "/na.CR3")
    try! Data("changed".utf8).write(to: URL(fileURLWithPath: p.path + "/nb.CR3"))
    try! Data("new".utf8).write(to: URL(fileURLWithPath: p.path + "/c.CR3"))
    rename(p.path + "/nd.CR3", p.path + "/elsewhere.CR3")
    outcome = r.turn(outcome.record, to: .old)
    same("in words", outcome.words, "2 photos have their old names again. 3 files keep their names: na.CR3, because it was moved or deleted; nc.CR3, because c.CR3 is in the folder already; "
         + "nd.CR3, because it was moved or deleted. 1 file was changed by another program since the rename (nb.CR3). The changes are kept.")
    same("the files", p.list, ["b.CR3", "c.CR3", "e.CR3", "elsewhere.CR3", "nc.CR3"])
    same("nobody's file was replaced", try! String(contentsOfFile: p.path + "/c.CR3", encoding: .utf8), "new")
    try! FileManager.default.moveItem(atPath: p.path, toPath: p.path + "-away")
    r = renamer()
    _ = r.records
    print("- an old list and a new library")
    p = place(["a.CR3", "b.CR3", "c.CR3"])
    let fresh = Names()
    r = renamer(fresh)
    outcome = r.rename(rows(p, [("a.CR3", "n1.CR3"), ("b.CR3", "n2.CR3")]))
    let other = Renamer(URL(fileURLWithPath: work + "/lists-\(number)")), now = Names()
    other.known = [1: "/somewhere/else.CR3", 2: p.path + "/n1.CR3", 7: p.path + "/c.CR3"] // number 1 is another photo, a.CR3 has number 2
    other.store = now.store
    outcome = other.turn(outcome.record, to: .old)
    same("only photos that the library knows get their names there", now.all, [2: "a.CR3"])
    same("and all files get theirs", p.list, ["a.CR3", "b.CR3", "c.CR3"])
    print("- old lists")
    p = place(["a.CR3"])
    r = renamer()
    for k in 0..<14 { _ = r.rename(rows(p, [(k == 0 ? "a.CR3" : "a\(k - 1).CR3", "a\(k).CR3")])) }
    same("the last ten renames are kept", Renamer(URL(fileURLWithPath: work + "/lists-\(number)")).records.map(\.id), Array(5...14))
    var steps = 0
    while let last = r.last { _ = r.turn(last.id, to: .old); steps += 1 }
    same("and can all be undone", [p.list, ["\(steps)"]], [["a3.CR3"], ["10"]])

    print("- 1,000 photos, each with a JPEG and an .xmp file")
    p = place((1...1000).flatMap { ["IMG_\($0).CR3", "IMG_\($0).JPG", "IMG_\($0).CR3.xmp"] })
    let chosen = (1...1000).map { "IMG_\($0).CR3" }, many = p.contents
    var source = RenameSource()
    print(String(format: "        looking at the files: %.0f ms", milliseconds { source = p.source(chosen) }))
    print(String(format: "        all names and checks, for every letter typed: %.0f ms", milliseconds { made = RenamePlan(source, .usual, job: "Harbor") }))
    r = renamer()
    print(String(format: "        renaming 3,000 files: %.0f ms", milliseconds { outcome = r.rename(made.rows) }))
    check("all have their names: \(outcome.words)", p.became["IMG_1000.CR3.xmp"] == "2026-12-23_Harbor_1000.CR3.xmp" && p.became["IMG_7.JPG"] == "2026-12-23_Harbor_0007.JPG" && p.contents == many)
    print(String(format: "        undo: %.0f ms", milliseconds { outcome = r.turn(outcome.record, to: .old) }))
    check("and back", p.became.allSatisfy { $0 == $1 } && p.contents == many)
}

// MARK: forced quits

/// Five files, with a swap, a chain and an .xmp file.
func small(_ work: String, isNew: Bool = true) -> Place {
    let names = ["A.CR3", "A.CR3.xmp", "B.CR3", "C.CR3", "D.CR3"]
    if !isNew || FileManager.default.fileExists(atPath: work + "/photos") {
        var place = Place(there: work + "/photos")
        for (k, name) in names.enumerated() { place.ids[name] = k + 1 }
        return place
    }
    return Place(work + "/photos", names)
}

func stopping(_ renamer: Renamer, at point: String?) {
    guard let point else { return }
    let parts = point.split(separator: ":"), wanted = Int(parts.last!) ?? 1
    var seen = 0
    renamer.reached = {
        if $0 == parts[0] { seen += 1; if seen == wanted { kill(getpid(), SIGKILL) } }
    }
}

func names(_ work: String) -> [Int32: String] {
    (try? JSONDecoder().decode([Int32: String].self, from: Data(contentsOf: URL(fileURLWithPath: work + "/names.json")))) ?? [:]
}

func renamer(_ work: String, _ place: Place) -> Renamer {
    let renamer = Renamer(URL(fileURLWithPath: work + "/lists")), stored = names(work)
    renamer.known = place.ids.reduce(into: [:]) { $0[Int32($1.value)] = work + "/photos/" + (stored[Int32($1.value)] ?? $1.key) }
    renamer.store = library(work)
    return renamer
}

func library(_ work: String) -> ([(id: Int32, name: String)]) -> Bool {
    { new in
        let file = URL(fileURLWithPath: work + "/names.json")
        var all = names(work)
        for (id, name) in new { all[id] = name }
        return (try? JSONEncoder().encode(all).write(to: file, options: .atomic)) != nil
    }
}

// MARK: the real library

func shoot(_ engineFolder: String, _ data: String, _ folder: String, _ what: [String]) {
    let engine = Engine()
    func wait(_ isDone: () -> Bool) { while !isDone() { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) } }
    /// Inside between(), as in the app.
    func between<T>(_ work: @escaping () -> T) -> T {
        var result: T?
        engine.between { let value = work(); DispatchQueue.main.async { result = value } }
        wait { result != nil }
        return result!
    }
    var isStarted = false
    engine.onStarted = { error in if let error { print("FAILED  \(error)"); exit(1) }; isStarted = true }
    guard engine.start(Engine.Folders(engine: engineFolder, data: data, library: data + "/library.db")) else { print("FAILED  no engine"); exit(1) }
    wait { isStarted }
    let renamer = Renamer(URL(fileURLWithPath: data + "/renames"))
    renamer.store = { engine.setNames($0) }
    func learn() { renamer.known = Dictionary(uniqueKeysWithValues: engine.library().map { ($0.id, $0.path) }) }
    learn()
    let text = between { renamer.recover().map(\.words).joined(separator: " ") }
    if !text.isEmpty { print("        at the start: \(text)") }
    var photos = engine.library()
    func known() -> [String: RenameSource.Known] { Dictionary(uniqueKeysWithValues: photos.map { ($0.path, .init(id: $0.id, isPaired: $0.isPaired)) }) }

    for step in what {
        let parts = step.split(separator: ":").map(String.init)
        switch parts[0] {
        case "import":
            var news: ImportNews?
            engine.onImport = { if $0.finished { news = $0 } }
            engine.importFolder(folder)
            wait { news != nil }
            photos = engine.library()
            print("        import: \(news!.added) new, \(news!.skipped) known, \(news!.problems.count) problems, \(photos.count) in all")
        case "mark":
            for (k, photo) in photos.enumerated() {
                _ = engine.setStars(k % 6, of: [photo.id])
                _ = engine.setLabel(Photo.Label(rawValue: k % 6)!, of: [photo.id])
                _ = engine.setRejected(k % 4 == 3, of: [photo.id])
                _ = engine.setTag(k % 2 == 0 ? "Harbor" : "Pier", true, of: [photo.id])
            }
            _ = between { 0 } // after this, the marks are stored
            photos = engine.library()
        case "rename": // rename:JOB[:POINT]
            if parts.count > 2 { stopping(renamer, at: parts[2...].joined(separator: ":")) }
            let map = known(), chosen = photos
            learn()
            let begin = Date()
            let outcome = between { () -> Renamer.Outcome in
                let plan = RenamePlan(RenameSource(chosen, known: map), .usual, job: parts[1])
                return plan.canRename ? renamer.rename(plan.rows) : Renamer.Outcome(failure: "\(plan.problems) problems, \(plan.changes) changes")
            }
            print(String(format: "        %@ (%.0f ms)", outcome.words, -begin.timeIntervalSinceNow * 1000))
            photos = engine.library()
        case "undo":
            if parts.count > 1 { stopping(renamer, at: parts[1...].joined(separator: ":")) }
            guard let last = renamer.last else { print("FAILED  nothing to undo"); exit(1) }
            learn()
            let begin = Date()
            let outcome = between { renamer.turn(last.id, to: .old) }
            print(String(format: "        %@ (%.0f ms)", outcome.words, -begin.timeIntervalSinceNow * 1000))
            photos = engine.library()
        case "small": // a new picture from each file, under the name it has now
            var got = 0, bad = 0
            engine.onThumbnail = { _, image in if image == nil { bad += 1 } else { got += 1 } }
            for photo in photos.prefix(6) { engine.renderThumbnail(photo.id, atLeast: 200) }
            wait { got + bad == min(6, photos.count) }
            print("\(bad == 0 ? "ok    " : "FAILED")  the engine makes \(got) new small pictures")
        case "list": // id, name, first name, marks
            for photo in photos.sorted(by: { $0.id < $1.id }) {
                let marks = photo.marks, isThere = FileManager.default.fileExists(atPath: photo.path)
                print("\(photo.id)|\(photo.name)|\(photo.original)|\(marks.stars) \(marks.label.rawValue) \(marks.rejected) \(marks.tags.joined(separator: ","))|\(isThere ? "there" : "GONE")")
            }
        default: print("FAILED  what is \(step)?"); exit(2)
        }
    }
    engine.stop()
}

let words = CommandLine.arguments
switch words.dropFirst().first {
case "names": names()
case "files": files(words[2])
case "run":
    let place = small(words[2]), renamer = renamer(words[2], place)
    stopping(renamer, at: words.count > 4 ? words[4] : nil)
    if words[3] == "new" { print(renamer.rename(rows(place, [("A.CR3", "B.CR3"), ("A.CR3.xmp", "B.CR3.xmp"), ("B.CR3", "A.CR3"), ("C.CR3", "D.CR3"), ("D.CR3", "E.CR3")])).words) }
    else { print(renamer.turn(renamer.last!.id, to: .old).words) }
    exit(0)
case "recover":
    let renamer = renamer(words[2], small(words[2], isNew: false))
    stopping(renamer, at: words.count > 3 ? words[3] : nil)
    print(renamer.recover().map(\.words).joined(separator: " "))
    exit(0)
case "look": // first names with the names now, and what the library knows
    let place = small(words[2]), became = place.became
    let known = names(words[2])
    print(became.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
    let isSame = known.isEmpty ? became.allSatisfy { $0 == $1 } : known.allSatisfy { id, name in place.ids.contains { Int32($0.value) == id && became[$0.key] == name } }
    print("library \(isSame ? "agrees" : "DIFFERS")")
    print(place.contents.joined(separator: "\n"))
    exit(0)
case "shoot": shoot(words[2], words[3], words[4], Array(words[5...])); exit(0)
default: print("names, files, run, recover or shoot?"); exit(2)
}
print(failures == 0 ? "ALL TESTS PASSED" : "\(failures) TESTS FAILED")
exit(failures == 0 ? 0 : 1)
