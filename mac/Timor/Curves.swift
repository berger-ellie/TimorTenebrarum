/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/


import AppKit
import TimorBridge

/// The curves by their names in the panels.
enum Curve: String, CaseIterable {
    case rgb = "RGB", red = "Red", green = "Green", blue = "Blue", chroma = "Chroma"
    case hueHue = "Hue vs Hue", hueSat = "Hue vs Sat", hueLum = "Hue vs Lum"
    case lumSat = "Lum vs Sat", satSat = "Sat vs Sat", satLum = "Sat vs Lum"

    typealias Point = SIMD2<Float>

    static let tones: [Curve] = [.rgb, .red, .green, .blue, .chroma]
    static let colors: [Curve] = [.hueHue, .hueSat, .hueLum, .lumSat, .satSat, .satLum]
    /// The others do nothing to a photo that has only grays.
    static let grays: Set<Curve> = [.rgb, .hueLum, .satLum]

    var raw: tt_curve {
        switch self {
        case .rgb: TT_CURVE_RGB
        case .red: TT_CURVE_RED
        case .green: TT_CURVE_GREEN
        case .blue: TT_CURVE_BLUE
        case .chroma: TT_CURVE_CHROMA
        case .hueHue: TT_HUE_HUE
        case .hueSat: TT_HUE_SAT
        case .hueLum: TT_HUE_LUM
        case .lumSat: TT_LUM_SAT
        case .satSat: TT_SAT_SAT
        case .satLum: TT_SAT_LUM
        }
    }

    init?(_ raw: tt_curve) {
        guard let curve = Self.allCases.first(where: { $0.raw == raw }) else { return nil }
        self = curve
    }

    /// Brightness to brightness: these go on above white in HDR.
    var isTone: Bool { raw.rawValue <= TT_CURVE_BLUE.rawValue }
    /// From something to the same thing: a diagonal changes nothing. For the others it is a level line.
    var isDiagonal: Bool { raw.rawValue <= TT_CURVE_CHROMA.rawValue }
    /// Goes by hue, so its ends meet.
    var isRing: Bool { self == .hueHue || self == .hueSat || self == .hueLum }

    var control: tt_control { isDiagonal ? TT_TONE_CURVES : TT_COLOR_CURVES }

    // MARK: points

    /// How close two points can be.
    static let apart: Float = 0.01

    /// What there is to grab.
    func shown(_ points: [Point]) -> [Point] { points.isEmpty && isDiagonal ? [Point(0, 0), Point(1, 1)] : points }

    /// A curve that changes nothing has no points, so that the photo counts as unchanged.
    func stored(_ points: [Point]) -> [Point] { isDiagonal && points == [Point(0, 0), Point(1, 1)] ? [] : points }

    func value(at x: Float, _ points: [Point], softness: Float) -> Float { values(points, softness: softness, from: x, to: x, count: 1)[0] }

    func values(_ points: [Point], softness: Float, from: Float, to: Float, count: Int) -> [Float] {
        var adjust = Adjust(), y = [Float](repeating: 0, count: count)
        adjust[raw] = points
        withUnsafeBytes(of: &adjust.raw.curves) { bytes in
            let shape = bytes.baseAddress!.assumingMemoryBound(to: tt_shape.self) + Int(raw.rawValue)
            tt_curve_values(raw, shape, softness, from, to, Int32(count), &y)
        }
        return y
    }

    /// The places that one point can have between its neighbors.
    func room(for k: Int, in points: [Point], top: Float) -> ClosedRange<Float> {
        var low: Float = k > 0 ? points[k - 1].x + Self.apart : 0
        var high = k + 1 < points.count ? points[k + 1].x - Self.apart : isTone ? top : 1
        if isRing, points.count > 1 { // the last point is next to the first
            if k == 0 { low = max(low, points[points.count - 1].x - 1 + Self.apart) }
            if k == points.count - 1 { high = min(high, points[0].x + 1 - Self.apart) }
        }
        return low...max(low, high)
    }

    /// With one more point, and its number; nil if there is no room for it. The first
    /// point of a level line gets neighbors that keep everything else as it is, and
    /// so does one that asks for them.
    func adding(_ point: Point, to old: [Point], withNeighbors: Bool, softness: Float) -> (points: [Point], added: Int)? {
        var points = shown(old)
        if let near = points.firstIndex(where: { abs($0.x - point.x) < Self.apart }) { return (points, near) }
        if isRing, let first = points.first, let last = points.last {
            if point.x > first.x + 1 - Self.apart { return (points, 0) }
            if point.x < last.x - 1 + Self.apart { return (points, points.count - 1) }
        }
        guard points.count < Adjust.mostPoints else { return nil }
        points.append(point)
        if !isDiagonal, withNeighbors || old.isEmpty {
            let reach: Float = isRing ? 30 / 360 : 0.15
            for side in [-reach, reach] {
                var x = point.x + side
                if isRing { x -= x.rounded(.down) } else if x < 0 || x > 1 { continue }
                func distance(_ other: Point) -> Float {
                    let d = (other.x - point.x) * (side < 0 ? -1 : 1)
                    return isRing && d < 0 ? d + 1 : d
                }
                // only where the next point is farther away
                let isFree = points.allSatisfy { let d = distance($0); return d <= 0 || d > reach + Self.apart }
                if isFree, points.count < Adjust.mostPoints { points.append(Point(x, value(at: x, old, softness: softness))) }
            }
        }
        points.sort { $0.x < $1.x }
        return (points, points.firstIndex { $0 == point } ?? 0)
    }

    // MARK: numbers for people

    /// What x and y are called, and how they are written.
    var units: (x: (name: String, format: NumberFormat, scale: Float), y: (name: String, format: NumberFormat, scale: Float)) {
        let part = NumberFormat.exact(unit: "", signed: false), change = NumberFormat.exact(unit: "", signed: true)
        let x: (String, NumberFormat, Float) = isRing ? ("Hue", .exact(unit: "°", signed: false), 360)
            : isDiagonal ? ("Before", part, 100) : self == .lumSat ? ("Brightness", part, 100) : ("Saturation", part, 100)
        let y: (String, NumberFormat, Float) = isDiagonal ? ("After", part, 100)
            : self == .hueHue ? ("Turned by", .exact(unit: "°", signed: true), 90)
            : self == .hueLum || self == .satLum ? ("Brightness", change, 100) : ("Saturation", change, 100)
        return (x, y)
    }

    var help: String {
        switch self {
        case .rgb: "How bright the dark, medium and bright areas become."
        case .red: "Only the red in every color. In grays it brings red or cyan."
        case .green: "Only the green in every color. In grays it brings green or magenta."
        case .blue: "Only the blue in every color. In grays it brings blue or yellow."
        case .chroma: "How strong pale and strong colors become. Their brightness stays."
        case .hueHue: "Shifts a color toward its neighbors, such as green toward yellow."
        case .hueSat: "How strong each color is, such as only the blues."
        case .hueLum: "How bright each color is, such as a darker blue sky."
        case .lumSat: "How strong colors are in dark and bright areas."
        case .satSat: "Makes pale colors stronger, or strong colors calmer."
        case .satLum: "How bright pale and strong colors are."
        }
    }
}

/// The axes of the tone curves. Up to white they are as in an sRGB file; in HDR they
/// have the scopes' scale, which has room for 16 times white.
struct ToneAxis: Equatable {
    var isHDR = false

    var top: Float { isHDR ? tt_curve_from_light(16) : 1 }

    private static let nits = 203.0 // of white, as in the scopes
    private static func pq(_ light: Double) -> Double {
        let y = pow(max(light, 0) * nits / 10000, 0.1593017578125)
        return pow((0.8359375 + 18.8515625 * y) / (1 + 18.6875 * y), 78.84375)
    }
    private static func light(_ pq: Double) -> Double {
        let p = pow(max(pq, 0), 1 / 78.84375)
        return pow(max(p - 0.8359375, 0) / (18.8515625 - 18.6875 * p), 1 / 0.1593017578125) * 10000 / nits
    }
    private static let black = pq(0), highest = pq(16)

    /// From a curve's value to a place from 0 to 1.
    func place(_ value: Float) -> Double {
        guard isHDR else { return Double(value) }
        return (Self.pq(Double(tt_curve_to_light(value))) - Self.black) / (Self.highest - Self.black)
    }

    func value(_ place: Double) -> Float {
        guard isHDR else { return Float(place) }
        return tt_curve_from_light(Float(Self.light(Self.black + place * (Self.highest - Self.black))))
    }
}
