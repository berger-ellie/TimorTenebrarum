/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation

/// Photos that belong together and take one place in the grid until their stack is opened. Each photo
/// knows its stack by the number of the one on top. A stack of which only one photo is left, or matches
/// the filters, looks like any other photo.
enum Stacks {
    /// Where a photo that is shown is in its stack, among those that match the filters.
    struct Place: Equatable {
        /// 0 if this only could be a stack.
        var stack: Int32, number: Int, count: Int
        var isTop: Bool, isOpen: Bool
    }

    struct Arrangement {
        /// The photos that are shown, as places in the list.
        var shown: [Int] = []
        /// For those that stand for a closed stack, or are in an open one.
        var places: [Int32: Place] = [:]
        /// The photos inside closed stacks, each with the one that is shown instead.
        var inside: [Int32: Int32] = [:]
    }

    /// A stack is where its first photo is, open or closed, so that nothing jumps.
    static func arrange(_ matching: [Int], of photos: [Photo], open: Set<Int32>) -> Arrangement {
        var members: [Int32: [Int]] = [:]
        for place in matching where photos[place].marks.stack != 0 { members[photos[place].marks.stack, default: []].append(place) }
        members = members.filter { $0.value.count > 1 }
        guard !members.isEmpty else { return Arrangement(shown: matching) }
        var result = Arrangement()
        for place in matching {
            let stack = photos[place].marks.stack
            guard let all = members[stack] else { result.shown.append(place); continue }
            guard place == all[0] else { continue } // it came along with the first one
            let top = all.first { photos[$0].id == stack } ?? all[0], isOpen = open.contains(stack)
            for (k, member) in all.enumerated() {
                if isOpen || member == top {
                    result.shown.append(member)
                    result.places[photos[member].id] = Place(stack: stack, number: k + 1, count: all.count, isTop: member == top, isOpen: isOpen)
                } else {
                    result.inside[photos[member].id] = photos[top].id
                }
            }
        }
        return result
    }

    // MARK: changes

    /// The stack that each photo goes to, for those that change. 0 is none.
    typealias Plan = [Int32: Int32]

    /// These on one stack. A photo that was on top of one is on top again, and takes the others there along,
    /// unless all are from the same stack: then they become a stack of their own.
    static func join(_ ids: Set<Int32>, in photos: [Photo]) -> Plan {
        let chosen = photos.filter { ids.contains($0.id) && !$0.marks.removed }
        guard chosen.count > 1 else { return [:] }
        let tops = chosen.filter { $0.marks.stack == $0.id && !$0.marks.rejected }
        let top = best(tops.isEmpty ? chosen : tops), stack = chosen[0].marks.stack
        var plan = Dictionary(uniqueKeysWithValues: chosen.map { ($0.id, top) })
        if stack != 0, chosen.allSatisfy({ $0.marks.stack == stack }) {
            let others = photos.filter { $0.marks.stack == stack && !$0.marks.removed && !ids.contains($0.id) }
            if others.isEmpty { return [:] } // it is one already
            for photo in others { plan[photo.id] = best(others) }
        }
        return settle(plan, in: photos)
    }

    static func takeOut(_ ids: Set<Int32>, in photos: [Photo]) -> Plan {
        settle(Dictionary(uniqueKeysWithValues: ids.map { ($0, 0) }), in: photos)
    }

    static func putOnTop(_ id: Int32, in photos: [Photo]) -> Plan {
        guard let stack = photos.first(where: { $0.id == id })?.marks.stack, stack != 0 else { return [:] }
        return settle(Dictionary(uniqueKeysWithValues: photos.filter { $0.marks.stack == stack && !$0.marks.removed }.map { ($0.id, id) }), in: photos)
    }

    /// No stacks any more.
    static func dissolve(_ stacks: Set<Int32>, in photos: [Photo]) -> Plan {
        settle(Dictionary(uniqueKeysWithValues: photos.filter { stacks.contains($0.marks.stack) && !$0.marks.removed }.map { ($0.id, 0) }), in: photos)
    }

    /// One plan for many new stacks.
    static func join(_ groups: [[Photo]], in photos: [Photo]) -> Plan {
        var plan: Plan = [:]
        for group in groups where group.count > 1 {
            let top = best(group)
            for photo in group { plan[photo.id] = top }
        }
        return settle(plan, in: photos)
    }

    /// The one with the most stars that is not rejected, a raw file rather than its JPEG, and the first of these.
    private static func best(_ photos: [Photo]) -> Int32 {
        func value(_ photo: Photo) -> Int { (photo.marks.rejected ? 0 : 100) + photo.marks.stars * 10 + (photo.isRaw ? 1 : 0) }
        var best = photos[0]
        for photo in photos where value(photo) > value(best) { best = photo }
        return best.id
    }

    /// What this means for the others on the same stacks: nobody stays alone, and somebody has to be on top.
    private static func settle(_ plan: Plan, in photos: [Photo]) -> Plan {
        var plan = plan
        var touched = Set(plan.values)
        for photo in photos where plan[photo.id] != nil { touched.insert(photo.marks.stack) }
        touched.remove(0)
        var members: [Int32: [Photo]] = [:]
        for photo in photos where !photo.marks.removed {
            let stack = plan[photo.id] ?? photo.marks.stack
            if touched.contains(stack) { members[stack, default: []].append(photo) }
        }
        for (stack, all) in members {
            if all.count == 1 { plan[all[0].id] = 0 }
            else if !all.contains(where: { $0.id == stack }) {
                let top = best(all)
                for photo in all { plan[photo.id] = top }
            }
        }
        let old = Dictionary(photos.lazy.filter { plan[$0.id] != nil }.map { ($0.id, $0.marks.stack) }, uniquingKeysWith: { a, _ in a })
        return plan.filter { old[$0.key] != nil && old[$0.key] != $0.value }
    }

    // MARK: similar shots

    /// One press of the shutter: a raw file, the JPEG that the camera wrote with it, and all versions of both.
    struct Shot {
        var photos: [Photo]
        let taken: Date
        /// The one to look at.
        var photo: Photo { photos.first(where: \.isRaw) ?? photos[0] }
    }

    /// In the order they were taken. Without photos that are on a stack already, or don't know when they were taken.
    static func shots(of photos: [Photo], in all: [Photo]) -> [Shot] {
        let known = Dictionary(grouping: all.filter { $0.marks.stack != 0 && !$0.marks.removed }, by: \.marks.stack).filter { $0.value.count > 1 }
        var shots: [Shot] = [], places: [String: Int] = [:]
        for photo in photos where !photo.marks.removed && known[photo.marks.stack] == nil {
            guard let taken = photo.taken else { continue }
            let key = (photo.path as NSString).deletingPathExtension.lowercased()
            if let place = places[key], shots[place].taken == taken { shots[place].photos.append(photo); continue }
            places[key] = shots.count
            shots.append(Shot(photos: [photo], taken: taken))
        }
        return shots.enumerated().sorted { a, b in
            a.element.taken != b.element.taken ? a.element.taken < b.element.taken : a.offset < b.offset
        }.map(\.element)
    }

    /// Shots of one camera without a longer pause between them than this. Those with nothing close by are left out.
    static func series(_ shots: [Shot], within seconds: Double) -> [[Shot]] {
        var series: [[Shot]] = []
        for camera in Dictionary(grouping: shots, by: \.photo.camera).values {
            var now: [Shot] = []
            for shot in camera {
                if let last = now.last, shot.taken.timeIntervalSince(last.taken) > seconds { series.append(now); now = [] }
                now.append(shot)
            }
            series.append(now)
        }
        return series.filter { $0.count > 1 }.sorted { $0[0].taken < $1[0].taken }
    }

    /// Which shots of a series belong together. Each goes to the group with a shot that looks most like it,
    /// among the last few and not too long ago, so that somebody who walks through the picture does not end a stack.
    /// `difference` is nil if two look too different, or one of them can't be read.
    static func alike(_ series: [Shot], within seconds: Double, _ difference: (Shot, Shot) -> Float?) -> [[Shot]] {
        var groups: [[Shot]] = []
        for shot in series {
            var best: (group: Int, difference: Float)?
            for (k, group) in groups.enumerated().suffix(8) where shot.taken.timeIntervalSince(group.last!.taken) <= seconds {
                for other in group.suffix(3) {
                    if let value = difference(other, shot), value < best?.difference ?? .infinity { best = (k, value) }
                }
            }
            if let best { groups[best.group].append(shot) } else { groups.append([shot]) }
        }
        return groups.filter { $0.count > 1 }
    }
}
