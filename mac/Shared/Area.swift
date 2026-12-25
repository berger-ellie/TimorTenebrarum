/*
    Metus Obscura: the engine for the Mac apps.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import CoreGraphics
import Foundation
import TimorBridge

/// One of the things that an area is made of.
///
/// Places and sizes are in the picture as the camera recorded it: its longer side is
/// 1, and both start at 0 in its top left corner.
struct Mask: Equatable {
    enum Kind: Int32, CaseIterable { case object = 5, brush = 1, linear, radial, shape, color = 6, brightness }
    /// What it does with those before it. The first one always adds.
    enum Use: Int32, CaseIterable { case add, subtract, intersect }

    struct Stroke: Equatable {
        /// Takes away what was painted before.
        var erases = false
        var radius: Float, softness: Float, strength: Float
        var points: [SIMD2<Float>]
    }

    /// A click that an object was found with.
    struct Click: Equatable {
        /// What it says: not this, this, or that a box around it begins or ends here.
        enum Kind: Int32 { case out, on, corner }
        var at: SIMD2<Float>, kind = Kind.on
    }

    var kind: Kind, use = Use.add, isInverted = false
    /// As tt_mask has them for this kind.
    var values = SIMD8<Float>.zero
    var strokes: [Stroke] = []
    /// Of a shape.
    var corners: [SIMD2<Float>] = []
    /// The name of an object, and how it was found.
    var object = "", clicks: [Click] = []

    /// Found in the photo by its colors or brightness.
    var isRange: Bool { kind == .color || kind == .brightness }

    /// Two places: where all of it is selected and where nothing is any more.
    var from: SIMD2<Float> { get { values.lowHalf.lowHalf } set { values.lowHalf.lowHalf = newValue } }
    var to: SIMD2<Float> { get { values.lowHalf.highHalf } set { values.lowHalf.highHalf = newValue } }
    /// The middle of a radial gradient is from, and these are its two radii.
    var radii: SIMD2<Float> { get { to } set { to = newValue } }
    /// By how many degrees the first radius is turned to the right.
    var turn: Float { get { values[4] } set { values[4] = newValue } }
    /// How far a color range reaches, 0 to 100.
    var reach: Float { get { values[3] } set { values[3] = newValue } }
}

/// A part of the photo with adjustments of its own, see tt_area.
struct Area: Equatable, Identifiable {
    var id: Int32, isOn = true, name: String
    var feather: Float = 0, opacity: Float = 100, isInverted = false
    var masks: [Mask] = []
    var adjust: Adjust

    var hasRange: Bool { masks.contains(where: \.isRange) }

    static let most = Int(TT_AREAS), mostMasks = Int(TT_MASKS)
}

/// Where the photo as it is shown comes from.
struct PhotoPlaces {
    let photo: Int32
    /// Of the picture as the camera recorded it; the longer side is 1.
    let size: SIMD2<Float>
    private let at: [SIMD2<Float>]
    private static let steps = Int(TT_PLACES) - 1

    init(_ raw: tt_places) {
        photo = raw.photo
        size = SIMD2(raw.width, raw.height)
        at = withUnsafeBytes(of: raw.at) { bytes in
            let numbers = bytes.bindMemory(to: Float.self)
            return stride(from: 0, to: numbers.count, by: 2).map { SIMD2(numbers[$0], numbers[$0 + 1]) }
        }
    }

    /// The camera's place for one in the photo, which goes from 0 to 1. Beyond the edges it goes on evenly.
    func source(of place: SIMD2<Double>) -> SIMD2<Double> {
        let column = place.x * Double(Self.steps), row = place.y * Double(Self.steps)
        let x = min(max(Int(column.rounded(.down)), 0), Self.steps - 1), y = min(max(Int(row.rounded(.down)), 0), Self.steps - 1)
        let fx = column - Double(x), fy = row - Double(y)
        func known(_ x: Int, _ y: Int) -> SIMD2<Double> { SIMD2<Double>(at[y * (Self.steps + 1) + x]) }
        let above = known(x, y) * (1 - fx) + known(x + 1, y) * fx, below = known(x, y + 1) * (1 - fx) + known(x + 1, y + 1) * fx
        return above * (1 - fy) + below * fy
    }

    /// The other way round.
    func place(of source: SIMD2<Double>) -> SIMD2<Double> {
        var place = SIMD2(0.5, 0.5)
        for _ in 0..<12 {
            let miss = source - self.source(of: place), h = 0.01
            if abs(miss.x) + abs(miss.y) < 1e-7 { break }
            let right = (self.source(of: place + SIMD2(h, 0)) - self.source(of: place - SIMD2(h, 0))) / (2 * h)
            let down = (self.source(of: place + SIMD2(0, h)) - self.source(of: place - SIMD2(0, h))) / (2 * h)
            let area = right.x * down.y - down.x * right.y
            guard abs(area) > 1e-9 else { break }
            place += SIMD2(miss.x * down.y - miss.y * down.x, miss.y * right.x - miss.x * right.y) / area
            place = place.clamped(lowerBound: SIMD2(-20, -20), upperBound: SIMD2(20, 20))
        }
        return place
    }
}

/// An area's mask over the whole photo as it is shown.
struct MaskPicture {
    let photo: Int32, area: Int32
    /// For the list; else it goes over the photo.
    let isSmall: Bool
    let image: CGImage

    /// White on black for the list, and red where the area is over the photo.
    fileprivate init?(_ raw: tt_mask_picture) {
        guard let pixels = raw.pixels, raw.width > 0, raw.height > 0 else { return nil }
        (photo, area, isSmall) = (raw.photo, raw.area, raw.small)
        let count = Int(raw.width) * Int(raw.height)
        let colors: [UInt32] = (0...255).map { value in
            func bytes(_ red: Int, _ green: Int, _ blue: Int, _ alpha: Int) -> UInt32 {
                UInt32(red) | UInt32(green) << 8 | UInt32(blue) << 16 | UInt32(alpha) << 24
            }
            if raw.small { let gray = 0x0c + (0xec - 0x0c) * value / 255; return bytes(gray, gray, gray, 255) }
            let alpha = Double(value) * 0.55 / 255 // the color is multiplied by it
            return bytes(Int(255 * alpha), Int(0x4b * alpha), Int(0x35 * alpha), Int(255 * alpha))
        }
        let data = Data(unsafeUninitialized: count * 4) { bytes in
            let to = bytes.bindMemory(to: UInt32.self)
            for k in 0..<count { to[k] = colors[Int(pixels[k])] }
        }
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: Int(raw.width), height: Int(raw.height), bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: Int(raw.width) * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        self.image = image
    }
}

/// What there is where somebody clicked.
struct FoundObject {
    let photo: Int32
    /// What the engine was asked.
    let clicks: [Mask.Click]
    /// For a mask, or nil if there is nothing.
    let name: String?
    let problem: String?

    fileprivate init(_ raw: tt_object) {
        photo = raw.photo
        clicks = Mask.Click.list(Array(UnsafeBufferPointer(start: raw.clicks, count: raw.clicks == nil ? 0 : Int(raw.count))))
        name = raw.name.map { String(cString: $0) }
        problem = raw.problem.map { String(cString: $0) }
    }
}

private extension Data {
    init(unsafeUninitialized count: Int, _ fill: (UnsafeMutableRawBufferPointer) -> Void) {
        self.init(count: count)
        withUnsafeMutableBytes(fill)
    }
}

// MARK: from and to the engine

extension Mask.Click {
    fileprivate static func list(_ numbers: [Float]) -> [Mask.Click] {
        stride(from: 0, to: numbers.count - 2, by: 3).map { k in
            Mask.Click(at: SIMD2(numbers[k], numbers[k + 1]), kind: Kind(rawValue: Int32(numbers[k + 2])) ?? .on)
        }
    }

    fileprivate func add(to numbers: inout [Float]) { numbers += [at.x, at.y, Float(kind.rawValue)] }
}

extension Mask {
    fileprivate init?(_ raw: tt_mask) {
        guard let kind = Kind(rawValue: raw.kind) else { return nil }
        self.init(kind: kind, use: Use(rawValue: raw.use) ?? .add, isInverted: raw.inverted)
        values = withUnsafeBytes(of: raw.values) { $0.loadUnaligned(as: SIMD8<Float>.self) }
        object = text(raw.object)
        let numbers = Array(UnsafeBufferPointer(start: raw.numbers, count: raw.numbers == nil ? 0 : Int(raw.count)))
        func points(_ first: Int, _ count: Int) -> [SIMD2<Float>] {
            (0..<count).map { SIMD2(numbers[first + 2 * $0], numbers[first + 2 * $0 + 1]) }
        }
        if kind == .shape { corners = points(0, numbers.count / 2) }
        if kind == .object { clicks = Click.list(numbers) }
        let own = Int(TT_STROKE)
        var next = 0
        while kind == .brush, next + own <= numbers.count {
            let count = min(max(Int(numbers[next + 4]), 0), (numbers.count - next - own) / 2)
            strokes.append(Stroke(erases: numbers[next] != 0, radius: numbers[next + 1], softness: numbers[next + 2],
                                  strength: numbers[next + 3], points: points(next + own, count)))
            next += own + 2 * count
        }
    }

    fileprivate func add(to numbers: inout [Float]) {
        for stroke in strokes {
            numbers += [stroke.erases ? 1 : 0, stroke.radius, stroke.softness, stroke.strength, Float(stroke.points.count)]
            for point in stroke.points { numbers.append(point.x); numbers.append(point.y) }
        }
        for corner in corners { numbers.append(corner.x); numbers.append(corner.y) }
        for click in clicks { click.add(to: &numbers) }
    }
}

extension Area {
    init(_ raw: tt_area) {
        id = raw.id
        isOn = raw.on
        name = text(raw.name)
        (feather, opacity, isInverted) = (raw.feather, raw.opacity, raw.inverted)
        adjust = Adjust(raw: raw.adjust)
        masks = withUnsafeBytes(of: raw.masks) { bytes in
            bytes.bindMemory(to: tt_mask.self).prefix(Int(raw.mask_count)).compactMap(Mask.init)
        }
    }
}

extension Engine {
    /// All areas of the photo, as set(_:of:) for its own adjustments.
    @discardableResult
    func set(_ areas: [Area], of photo: Int32) -> UInt64 {
        guard let handle else { return 0 }
        var numbers: [Float] = [] // all strokes and shapes in one row, which stays where it is during the call
        var starts: [[Int]] = []
        var list = areas.map { area in
            var raw = tt_area()
            raw.id = area.id
            raw.on = area.isOn
            write(area.name, to: &raw.name)
            (raw.feather, raw.opacity, raw.inverted) = (area.feather, area.opacity, area.isInverted)
            raw.adjust = area.adjust.raw
            let masks = area.masks.prefix(Area.mostMasks)
            raw.mask_count = Int32(masks.count)
            starts.append([])
            withUnsafeMutableBytes(of: &raw.masks) { bytes in
                let to = bytes.bindMemory(to: tt_mask.self)
                for (k, mask) in masks.enumerated() {
                    let start = numbers.count
                    starts[starts.count - 1].append(start)
                    mask.add(to: &numbers)
                    to[k].kind = mask.kind.rawValue
                    to[k].use = mask.use.rawValue
                    to[k].inverted = mask.isInverted
                    to[k].count = Int32(numbers.count - start)
                    withUnsafeMutableBytes(of: &to[k].values) { $0.storeBytes(of: mask.values, as: SIMD8<Float>.self) }
                    write(mask.object, to: &to[k].object)
                }
            }
            return raw
        }
        return numbers.withUnsafeBufferPointer { numbers in
            for (a, starts) in starts.enumerated() {
                withUnsafeMutableBytes(of: &list[a].masks) { bytes in
                    let to = bytes.bindMemory(to: tt_mask.self)
                    for (k, start) in starts.enumerated() { to[k].numbers = to[k].count > 0 ? numbers.baseAddress.map { $0 + start } : nil }
                }
            }
            return tt_set_areas(handle, photo, list, Int32(list.count))
        }
    }

    /// What will probably move next in an area, or its mask if part is nil.
    func focus(_ area: Int32, _ part: Part?) { handle.map { tt_focus_area($0, area, part?.number ?? -1) } }
    /// Tell onMask about this area's mask, now and whenever it changes.
    func showMask(of area: Int32?) { handle.map { tt_show_mask($0, area ?? -1) } }
    /// The same for small pictures of all of them.
    func watchMasks(_ watch: Bool) { handle.map { tt_watch_masks($0, watch) } }
    /// Whether the model for that is there.
    var canFindObjects: Bool { handle.map { tt_can_find_objects($0) } ?? false }
    /// The answer comes to onObject. Without clicks it only looks at the photo already.
    func findObject(_ clicks: [Mask.Click]) {
        guard let handle else { return }
        var numbers: [Float] = []
        for click in clicks { click.add(to: &numbers) }
        tt_find_object(handle, numbers, Int32(numbers.count))
    }
    /// Whose curves watch() is about: an area's, or the photo's own.
    func watchCurves(of area: Int32?) { handle.map { tt_watch_area_curves($0, area ?? 0) } }

    static func listen(_ callbacks: inout tt_callbacks) {
        callbacks.places = { context, places in
            guard let places = places.map({ PhotoPlaces($0.pointee) }) else { return }
            Engine.main(context) { $0.onPlaces(places) }
        }
        callbacks.mask = { context, mask in
            guard let mask = mask.flatMap({ MaskPicture($0.pointee) }) else { return }
            Engine.main(context) { $0.onMask(mask) }
        }
        callbacks.object = { context, object in
            guard let object = object.map({ FoundObject($0.pointee) }) else { return }
            Engine.main(context) { $0.onObject(object) }
        }
    }
}
