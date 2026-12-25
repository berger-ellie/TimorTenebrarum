/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation

// Checks the filters, and what belongs on a stack, without a window and without the engine.

var failures = 0
func check(_ what: String, _ ok: Bool) {
    if !ok { failures += 1 }
    print((ok ? "ok      " : "FAILED  ") + what)
}

let start = Date(timeIntervalSince1970: 1_760_000_000) // 9 October 2025, 08:53
let cameras = ["Canon EOS R6", "Nikon Z 7II", ""], lenses = ["RF 24-70mm F2.8", "Z 50mm f/1.8 S", ""]
let shutters = [1.0 / 250, 1.0 / 60, 2.5, 0], tags = [[], ["Family"], ["Family", "Café Øst"], ["portrait"]]

let towns = ["NO//Bergen", "CH//Biel/Bienne", "US/Ohio/Dayton", ""]

func photo(_ k: Int) -> Photo {
    let isJune = k < 120, folder = isJune ? "/photos/june" : "/photos/july", name = "IMG_\(k).cr3"
    let marks = Photo.Marks(stars: k % 6, label: Photo.Label(rawValue: k % 6)!, rejected: k % 12 == 11, removed: k == 239, tags: tags[k % 4])
    let taken: Date? = k % 60 == 59 ? nil : start.addingTimeInterval(Double(k / 80) * 86400)
    let aperture: Double = [1.8, 2.8, 0][k % 3], iso: Double = [100, 800, 6400][k % 3], length: Double = [50.2, 70, 0][k % 3]
    return Photo(id: Int32(k + 1), path: folder + "/" + name, name: name, folder: folder, isRaw: true, orientation: k % 5 == 0 ? 6 : 1,
                 width: 6000, height: k % 40 == 1 ? 6000 : 4000, taken: taken, exposure: shutters[k % 4], aperture: aperture, iso: iso,
                 focalLength: length, camera: cameras[k % 3], lens: lenses[k % 3], maker: "", original: "",
                 title: k == 7 ? "The old harbor" : "",
                 text: k == 8 ? "Boats at the harbor" : "", place: towns[k % 4], edited: k % 10 == 0, exported: k % 20 == 0,
                 imported: start.addingTimeInterval(isJune ? 0 : 5000), marks: marks)
}
let photos: [Photo] = (0..<240).map(photo)

/// Compares with a plain description of what should match.
func expect(_ what: String, _ change: (inout Filter) -> Void, _ rule: (Photo) -> Bool) {
    var filter = Filter()
    change(&filter)
    let matches = filter.matcher()
    let found = photos.filter(matches).map(\.id)
    let wanted = photos.filter { !$0.marks.removed && (filter.showsRejected || !$0.marks.rejected) && rule($0) }.map(\.id)
    check("\(what): \(found.count) photos", found == wanted && !found.isEmpty)
}

expect("nothing set hides rejected and removed ones", { _ in }) { _ in true }
expect("rejected ones shown", { $0.showsRejected = true }) { _ in true }
expect("at least 4 stars", { $0.stars = 4 }) { $0.marks.stars >= 4 }
expect("two color labels", { $0.labels = [1, 3] }) { [.red, .green].contains($0.marks.label) }
expect("no color label", { $0.labels = [0] }) { $0.marks.label == .none }
expect("edited", { $0.edited = true }) { $0.edited }
expect("not exported", { $0.exported = false }) { !$0.exported }
expect("a file name", { $0.text = "img_12"; $0.place = .name }) { $0.name.contains("IMG_12") }
expect("two words, without accents and capitals", { $0.text = "cafe FAMILY" }) { $0.marks.tags.contains("Café Øst") }
expect("a word everywhere", { $0.text = "harbor" }) { [8, 9].contains($0.id) }
expect("a word in the title only", { $0.text = "harbor"; $0.place = .title }) { $0.id == 8 }
expect("a word in the description only", { $0.text = "harbor"; $0.place = .text }) { $0.id == 9 }
expect("a word in the tags only", { $0.text = "port"; $0.place = .tags }) { $0.marks.tags.contains("portrait") }
expect("only spaces count as nothing", { $0.text = "  " }) { _ in true }
expect("one camera", { $0.toggle("Canon EOS R6", .camera) }) { $0.camera == "Canon EOS R6" }
expect("a camera or unknown", { $0.toggle("Canon EOS R6", .camera); $0.toggle(Filter.unknown, .camera) }) { $0.camera != "Nikon Z 7II" }
expect("one day", { $0.toggle("2025-10-10", .date) }) { $0.id > 80 && $0.id <= 160 && $0.taken != nil }
expect("a focal length, rounded", { $0.toggle("50 mm", .focalLength) }) { $0.focalLength == 50.2 }
expect("an aperture", { $0.toggle("f/2.8", .aperture) }) { $0.aperture == 2.8 }
expect("a shutter speed", { $0.toggle("1/250 s", .shutter) }) { $0.exposure == 1.0 / 250 }
expect("a long shutter speed", { $0.toggle("2.5 s", .shutter) }) { $0.exposure == 2.5 }
expect("an ISO", { $0.toggle("6400", .iso) }) { $0.iso == 6400 }
expect("portrait, also when the camera was turned", { $0.toggle("Portrait", .orientation) }) { $0.orientation == 6 && $0.height == 4000 }
expect("square", { $0.toggle("Square", .orientation) }) { $0.height == 6000 }
expect("a folder", { $0.toggle("/photos/july", .folder) }) { $0.id > 120 }
expect("a place", { $0.toggle("NO//Bergen", .town) }) { $0.place.hasSuffix("Bergen") }
expect("photos that don't know their place", { $0.toggle(Filter.unknown, .town) }) { $0.place.isEmpty }
expect("an import", { $0.toggle("1760000000", .imported) }) { $0.id <= 120 }
expect("everything at once", {
    $0.stars = 1; $0.edited = false; $0.text = "family"; $0.toggle("/photos/june", .folder); $0.toggle("800", .iso)
}) { $0.marks.stars >= 1 && !$0.edited && $0.marks.tags.contains("Family") && $0.id <= 120 && $0.iso == 800 }

// the lists of values
var filter = Filter()
for field in Filter.Field.allCases {
    let choices = filter.choices(field, photos)
    check("\(field.rawValue): \(choices.count) values, and the counts add up", choices.reduce(0) { $0 + $1.count } == photos.filter(filter.matcher()).count)
    check("  each count is what the filter shows", choices.allSatisfy { choice in
        var one = filter
        one.toggle(choice.value, field)
        return photos.filter(one.matcher()).count == choice.count
    })
}
check("shutter speeds from short to long, unknown last", filter.choices(.shutter, photos).map(\.value) == ["1/250 s", "1/60 s", "2.5 s", Filter.unknown])
check("ISO by number", filter.choices(.iso, photos).map(\.value) == ["100", "800", "6400"])
check("the newest day first", filter.choices(.date, photos).map(\.value).prefix(3) == ["2025-10-11", "2025-10-10", "2025-10-09"])
let shownTowns = filter.choices(.town, photos).map { Filter.Field.town.shown($0.value) }
check("places by name, with the country: \(shownTowns.joined(separator: "; "))",
      shownTowns == ["Bergen, Norway", "Biel/Bienne, Switzerland", "Dayton, Ohio, United States", Filter.unknown])
filter.toggle("Canon EOS R6", .camera)
check("a chosen camera leaves the other cameras in the list", filter.choices(.camera, photos).count == 3)
check("and narrows the lenses", filter.choices(.lens, photos).map(\.value) == ["RF 24-70mm F2.8"])
filter.stars = 5
filter.text = "nothing like this"
check("a chosen value stays in the list with a count of 0", filter.choices(.camera, photos).map(\.count) == [0])

// the labels to take back
filter.labels = [2, 5]
filter.showsRejected = true
filter.edited = false
filter.toggle("Nikon Z 7II", .camera)
let parts = filter.parts { ["No color label", "Red label", "To the client (yellow)", "Green label", "Blue label", "Purple label"][$0] }
check("eight labels: \(parts.map(\.words).joined(separator: ", "))", parts.count == 8 && Set(parts.map(\.id)).count == 8)
var rest = filter
while let part = rest.parts({ "\($0)" }).first {
    let count = rest.parts { "\($0)" }.count
    rest = part.without
    if rest.parts({ "\($0)" }).count != count - 1 { check("each label takes away one thing (\(part.words))", false); break }
}
check("taking them all back leaves an empty filter", rest.isEmpty)

// smart albums
let file = URL(fileURLWithPath: CommandLine.arguments[1])
var albums = SmartAlbums(file)
check("no albums at first", albums.names.isEmpty)
check("an album is stored", albums.set("Best of June", filter) && albums.set("a second one", Filter(stars: 3)))
albums = SmartAlbums(file)
check("it is there again, just as it was", albums["Best of June"] == filter && albums.names == ["a second one", "Best of June"])
check("an album is found by its filters", albums.name(of: filter) == "Best of June" && albums.name(of: Filter(stars: 2)) == nil)
_ = albums.set("Best of June", nil)
check("a deleted one stays away", SmartAlbums(file).names == ["a second one"])
try! Data("{ not an album".utf8).write(to: file)
check("a broken file gives no albums and no crash", SmartAlbums(file).names.isEmpty)

stacks()

// speed, with many more photos
let many = (0..<50_000).map { photos[$0 % photos.count] }
func time(_ what: String, _ work: () -> Void) {
    let begin = DispatchTime.now().uptimeNanoseconds
    work()
    print(String(format: "        %@: %.1f ms", what, Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6))
}
print("        for 50,000 photos:")
time("stars") { _ = many.filter(Filter(stars: 3).matcher()).count }
time("text") { _ = many.filter(Filter(text: "family 12").matcher()).count }
time("camera") { _ = many.filter(Filter(values: [.camera: ["Canon EOS R6"]]).matcher()).count }
time("date") { _ = many.filter(Filter(values: [.date: ["2025-10-10"]]).matcher()).count }
time("the list of days") { _ = Filter().choices(.date, many) }
time("the list of shutter speeds") { _ = Filter().choices(.shutter, many) }
time("no stacks") { _ = Stacks.arrange(Array(many.indices), of: many, open: []) }
var bursts = many
for k in bursts.indices { bursts[k] = numbered(bursts[k], k + 1); bursts[k].marks.stack = Int32(k / 5 * 5 + 1) }
time("10,000 stacks") { _ = Stacks.arrange(Array(bursts.indices), of: bursts, open: []) }
time("a stack more") { _ = Stacks.join([7, 20_000, 40_000], in: bursts) }
let single = bursts.map { var p = $0; p.marks.stack = 0; return p }
time("shots and series") { _ = Stacks.series(Stacks.shots(of: single, in: single), within: 10) }

print(failures == 0 ? "ALL TESTS PASSED" : "\(failures) TESTS FAILED")
exit(failures == 0 ? 0 : 1)
