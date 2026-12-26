/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation

/// The same photo with another number and name.
func numbered(_ p: Photo, _ id: Int, name: String? = nil, isRaw: Bool = true, camera: String? = nil, at seconds: Double? = nil, version: Int = 0) -> Photo {
    let name = name ?? "IMG_\(id).cr3", taken = seconds.map { start.addingTimeInterval($0) } ?? p.taken
    return Photo(id: Int32(id), path: p.folder + "/" + name, name: name, folder: p.folder, isRaw: isRaw, orientation: 1, width: 6000, height: 4000,
                 taken: taken, exposure: 0, aperture: 0, iso: 0, focalLength: 0, camera: camera ?? p.camera, lens: "", maker: "", original: "",
                 title: "", text: "", edited: false, exported: false, imported: p.imported, marks: Photo.Marks(), version: version)
}

func stacks() {
    var all = (1...10).map { numbered(photos[0], $0) }
    func at(_ id: Int) -> Int { all.firstIndex { $0.id == id }! }
    /// Does what the engine does with a plan.
    func take(_ plan: Stacks.Plan) { for (id, stack) in plan { all[at(Int(id))].marks.stack = stack } }
    func stack(_ ids: Int...) -> [Int] { ids.map { Int(all[at($0)].marks.stack) } }
    func arranged(_ open: Set<Int32> = [], _ filter: Filter = Filter()) -> Stacks.Arrangement {
        let matches = filter.matcher()
        return Stacks.arrange(all.indices.filter { matches(all[$0]) }, of: all, open: open)
    }
    func shown(_ open: Set<Int32> = [], _ filter: Filter = Filter()) -> [Int] { arranged(open, filter).shown.map { Int(all[$0].id) } }

    check("no stacks: every photo is shown", shown() == Array(1...10) && arranged().places.isEmpty)
    all[at(5)].marks.stars = 3
    take(Stacks.join([4, 5, 8], in: all))
    check("the one with the most stars gets on top", stack(4, 5, 8, 6) == [5, 5, 5, 0])
    check("a closed stack is where its first photo was, and shows the top one", shown() == [1, 2, 3, 5, 6, 7, 9, 10] && arranged().inside == [4: 5, 8: 5])
    check("and tells how many there are", arranged().places == [5: Stacks.Place(stack: 5, number: 2, count: 3, isTop: true, isOpen: false)])
    check("an open one has them side by side", shown([5]) == [1, 2, 3, 4, 5, 8, 6, 7, 9, 10] && arranged([5]).inside.isEmpty)
    check("each with its number", [4, 5, 8].map { arranged([5]).places[$0]?.number } == [1, 2, 3] && arranged([5]).places[8]?.isTop == false)
    var one = Filter()
    one.stars = 3
    check("one that is left by a filter is an ordinary photo", shown([], one) == [5] && arranged([], one).places.isEmpty)
    all[at(5)].marks.rejected = true
    check("if the top one is filtered out, the first one stands for the stack", shown() == [1, 2, 3, 4, 6, 7, 9, 10] && arranged().places[4] == Stacks.Place(stack: 5, number: 1, count: 2, isTop: true, isOpen: false))
    all[at(5)].marks.rejected = false

    take(Stacks.putOnTop(8, in: all))
    check("another one on top", stack(4, 5, 8) == [8, 8, 8] && shown() == [1, 2, 3, 8, 6, 7, 9, 10])
    check("the same again changes nothing", Stacks.putOnTop(8, in: all).isEmpty && Stacks.putOnTop(1, in: all).isEmpty)
    take(Stacks.join([1, 4, 5, 8], in: all))
    check("one more photo: the top stays", stack(1, 4, 5, 8) == [8, 8, 8, 8])
    take(Stacks.join([9, 10], in: all))
    take(Stacks.takeOut([8], in: all))
    check("the top one leaves: the best of the others takes its place", stack(1, 4, 5, 8) == [5, 5, 5, 0] && stack(9, 10) == [9, 9])
    take(Stacks.join([4, 9], in: all))
    check("one photo joins the one on top of another stack, and the others there", stack(1, 4, 5, 9, 10) == [5, 9, 5, 9, 9])
    take(Stacks.takeOut([1], in: all))
    check("of two only one is left: that is no stack", stack(1, 5) == [0, 0])
    take(Stacks.join([6, 7, 8, 10], in: all))
    check("four of them, one from another stack that stays", stack(6, 7, 8, 10) == [6, 6, 6, 6] && stack(4, 9) == [9, 9])
    check("they are one already", Stacks.join([6, 7, 8, 10], in: all).isEmpty)
    take(Stacks.join([6, 7], in: all))
    check("two of four become a stack of their own, also with the top one", stack(6, 7, 8, 10) == [6, 6, 8, 8])
    take(Stacks.dissolve([6, 8], in: all))
    take(Stacks.join([1, 2, 3], in: all))
    all[at(1)].marks.removed = true
    check("the top one was removed: the stack stays", shown() == [2, 9, 5, 6, 7, 8, 10] && arranged().inside == [3: 2, 4: 9])
    take(Stacks.join([2, 6], in: all))
    check("and a removed one is left as it is", stack(1, 2, 3, 6) == [1, 2, 0, 2])
    take(Stacks.dissolve([2, 9], in: all))
    check("no stacks any more", all.allSatisfy { $0.marks.stack == 0 || $0.marks.removed })
    check("one photo makes no stack, and a removed one is not asked", Stacks.join([3], in: all).isEmpty && Stacks.join([1, 3], in: all).isEmpty)

    // similar shots
    let p = photos[0]
    all = [numbered(p, 1, at: 0), numbered(p, 2, at: 1), numbered(p, 3, name: "IMG_2.jpg", isRaw: false, at: 1), numbered(p, 4, name: "IMG_2.cr3", at: 1, version: 1),
           numbered(p, 5, at: 3), numbered(p, 6, at: 30), numbered(p, 7, at: 31), numbered(p, 8, camera: "Other", at: 2), numbered(p, 9, at: 500),
           numbered(p, 10, at: 31), numbered(p, 11, at: 32), numbered(p, 12, at: 33)]
    let shots = Stacks.shots(of: all, in: all)
    check("a raw file, its JPEG and its versions are one shot", shots.count == 10 && shots.first { $0.photo.id == 2 }?.photos.map(\.id) == [2, 3, 4])
    func ids(_ groups: [[Stacks.Shot]]) -> [[Int32]] { groups.map { $0.flatMap(\.photos).map(\.id) } }
    let series = Stacks.series(shots, within: 10)
    check("series without a long pause, each of one camera: \(ids(series))", ids(series) == [[1, 2, 3, 4, 5], [6, 7, 10, 11, 12]])
    check("shorter pauses make more of them", ids(Stacks.series(shots, within: 1)) == [[1, 2, 3, 4], [6, 7, 10, 11, 12]])
    // what they show, as one number for each
    let looks: [Int32: Float] = [1: 0, 2: 0.1, 5: 5, 6: 1, 7: 1.1, 10: 9, 11: 1.2, 12: 8.9]
    func difference(_ a: Stacks.Shot, _ b: Stacks.Shot) -> Float? { let d = abs(looks[a.photo.id]! - looks[b.photo.id]!); return d < 0.5 ? d : nil }
    let groups = series.flatMap { Stacks.alike($0, within: 10, difference) }
    check("only those that look alike, also around one that doesn't: \(ids(groups))", ids(groups) == [[1, 2, 3, 4], [6, 7, 11], [10, 12]])
    take(Stacks.join(groups.map { $0.flatMap(\.photos) }, in: all))
    check("the raw file is on top", stack(1, 2, 3, 4, 5) == [1, 1, 1, 1, 0] && stack(6, 7, 11, 10, 12) == [6, 6, 6, 10, 10])
    check("what is on a stack is not looked at again", Stacks.shots(of: all, in: all).map(\.photo.id) == [8, 5, 9])

    // a raw file and its JPEG or HEIF
    all = [numbered(p, 1, at: 0), numbered(p, 2, name: "IMG_1.hif", isRaw: false, at: 0), numbered(p, 3, at: 1)]
    all[1].isPaired = true
    check("a HEIF is not shown next to its raw file", shown() == [1, 3])
    check("and is on no stack", Stacks.join([1, 2], in: all).isEmpty && Stacks.shots(of: all, in: all).map(\.photos.count) == [1, 1])
    all[0].marks.stack = 2
    all[1].marks.stack = 2
    check("an old stack of the two is one photo", shown() == [1, 3] && arranged().places.isEmpty)
}
