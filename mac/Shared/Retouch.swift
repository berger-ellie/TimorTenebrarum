/*
    Metus Obscura: the engine for the Mac apps.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation
import TimorBridge

/// Something that gets its picture from another place in the photo, see tt_spot. Places
/// and sizes are as those of a Mask.
struct Spot: Equatable {
    enum Kind: Int32, CaseIterable { case heal = 1, clone }

    var kind: Kind
    /// From its middle to where it ends.
    var size: Float
    var feather: Float = 50, opacity: Float = 100
    /// What comes to the first of the points.
    var source: SIMD2<Float>
    /// One, or a line through more of them.
    var points: [SIMD2<Float>]

    /// How far away its picture comes from.
    var way: SIMD2<Float> { source - (points.first ?? .zero) }
}

/// Everything that is healed or cloned in a photo. Later ones see what those before them did.
struct Retouch: Equatable {
    var isOn = true
    var spots: [Spot] = []

    static let most = Int(TT_SPOTS)
}

extension Retouch {
    init(_ raw: tt_retouch) {
        isOn = raw.on || raw.count == 0
        spots = UnsafeBufferPointer(start: raw.spots, count: raw.spots == nil ? 0 : Int(raw.count)).map { spot in
            Spot(kind: Spot.Kind(rawValue: spot.kind) ?? .heal, size: spot.size, feather: spot.feather, opacity: spot.opacity,
                 source: SIMD2(spot.source.0, spot.source.1),
                 points: (0..<Int(spot.count)).map { SIMD2(spot.points[2 * $0], spot.points[2 * $0 + 1]) })
        }
    }
}

extension Engine {
    /// All of it, as set(_:of:) for the photo's own adjustments.
    @discardableResult
    func set(_ retouch: Retouch, of photo: Int32) -> UInt64 {
        guard let handle else { return 0 }
        // all points in one row, which stays where it is during the call
        let numbers = retouch.spots.flatMap { $0.points.flatMap { [$0.x, $0.y] } }
        return numbers.withUnsafeBufferPointer { numbers in
            var next = 0
            let spots = retouch.spots.map { spot in
                defer { next += 2 * spot.points.count }
                return tt_spot(kind: spot.kind.rawValue, size: spot.size, feather: spot.feather, opacity: spot.opacity,
                               source: (spot.source.x, spot.source.y), count: Int32(spot.points.count),
                               points: numbers.baseAddress.map { $0 + next })
            }
            return spots.withUnsafeBufferPointer { spots in
                var raw = tt_retouch(on: retouch.isOn, count: Int32(spots.count), spots: spots.baseAddress)
                return tt_set_retouch(handle, photo, &raw)
            }
        }
    }
}

extension Frame {
    /// How far from a spot there is a place that goes well with what is around it, or nil if
    /// there is none in this picture. Everything is in the picture's pixels.
    /// - Parameter avoid: places and their sizes
    func suggestSource(size: Float, points: [SIMD2<Float>], avoid: [(place: SIMD2<Float>, size: Float)]) -> SIMD2<Float>? {
        let numbers = points.flatMap { [$0.x, $0.y] }, others = avoid.flatMap { [$0.place.x, $0.place.y, $0.size] }
        var way: [Float] = [0, 0]
        let isFound = tt_suggest_source(raw, size, numbers, Int32(points.count), others, Int32(avoid.count), &way)
        return isFound ? SIMD2(way[0], way[1]) : nil
    }
}
