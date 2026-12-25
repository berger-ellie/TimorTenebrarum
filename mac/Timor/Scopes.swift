/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import simd
import SwiftUI
import TimorBridge

/// Histogram, waveform, parade and vectorscope of the open photo. The numbers
/// come from darktable's own functions; here they only become pictures.
@MainActor
final class Scopes: ObservableObject {
    enum Kind: String, CaseIterable, Codable {
        case histogram = "Histogram", waveform = "Waveform", parade = "Parade", vectorscope = "Vectorscope"

        var line: String {
            switch self {
            case .histogram: "How much of the photo is dark, medium and bright."
            case .waveform: "How bright the photo is, from its left side to its right."
            case .parade: "How bright red, green and blue are, each from left to right."
            case .vectorscope: "Which colors are in the photo. Farther out is stronger."
            }
        }
    }

    /// One or two, in the order they were chosen.
    @Published private(set) var shown: [Kind] = [.histogram]
    /// All of them are in a window of their own, and none in the sidebar.
    @Published private(set) var isApart = false
    /// Where that window was.
    var frame: NSRect? { didSet { if frame != oldValue { onSettings() } } }
    var onApart: (Bool) -> Void = { _ in }
    /// Where the screen's normal white lies on the way from 0 to 1, and how many
    /// times brighter than that 1 is.
    @Published private(set) var scale = (white: 1.0, top: 1.0)
    /// The strongest colors of sRGB around the vectorscope, and its circles.
    @Published private(set) var rim: (ring: [CGPoint], circles: [Double]) = ([], [])
    var onSettings: () -> Void = {}
    var onShown: ((UInt64) -> Void)? // for the measurements

    private let engine: Engine
    private var layers: [Kind: CALayer] = [:]
    private var photo: Int32?
    private let painter = Painter()

    init(engine: Engine) {
        self.engine = engine
        let painter = painter
        engine.onScopes = { [weak self] data in
            let pictures = painter.paint(data.pointee)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.show(pictures) } }
        }
    }

    private var visible: [Kind] { isApart ? Kind.allCases : shown }

    var kinds: Int {
        visible.reduce(0) { all, kind in
            all | Int((kind == .histogram ? TT_HISTOGRAM : kind == .vectorscope ? TT_VECTORSCOPE : TT_WAVEFORM).rawValue)
        }
    }

    func restore(_ kinds: [Kind]) { if (1...2).contains(kinds.count) { shown = kinds; tell() } }
    func restore(isApart: Bool, frame: NSRect?) { (self.frame, self.isApart) = (frame, isApart); tell() }

    func setApart(_ apart: Bool) {
        guard apart != isApart else { return }
        isApart = apart
        tell()
        onApart(apart)
        onSettings()
    }

    /// Turn one on or off. A third one takes the place of the oldest; the last one stays.
    func toggle(_ kind: Kind) {
        if let at = shown.firstIndex(of: kind) {
            if shown.count > 1 { shown.remove(at: at) }
        } else {
            shown = shown.suffix(1) + [kind]
        }
        tell()
        onSettings()
    }

    private func tell() {
        painter.kinds = Set(visible)
        engine.setScopes(kinds)
    }

    func layer(_ kind: Kind) -> CALayer {
        if let known = layers[kind] { return known }
        let new = CALayer()
        new.contentsGravity = .resize
        new.minificationFilter = .trilinear
        layers[kind] = new
        return new
    }

    func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in layers.values { layer.contents = nil }
        CATransaction.commit()
        latest = [:]
    }

    /// The last pictures, for the self-test.
    private(set) var latest: [Kind: CGImage] = [:]

    private func show(_ new: Painter.Pictures) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (kind, image) in new.images {
            layer(kind).contents = image
            latest[kind] = image
        }
        CATransaction.commit()
        if scale != (new.white, new.top) { scale = (new.white, new.top) }
        if rim.ring.isEmpty, !new.ring.isEmpty { rim = (new.ring, new.circles) }
        onShown?(new.change)
    }
}

/// Turns the numbers into pictures, on the thread where they come in.
private final class Painter: @unchecked Sendable {
    struct Pictures {
        var images: [Scopes.Kind: CGImage] = [:]
        var white = 1.0, top = 1.0, change: UInt64 = 0
        var ring: [CGPoint] = [], circles: [Double] = []
    }

    private let lock = NSLock()
    private var wanted: Set<Scopes.Kind> = [.histogram]
    var kinds: Set<Scopes.Kind> {
        get { lock.withLock { wanted } }
        set { lock.withLock { wanted = newValue } }
    }

    /// Red, green and blue as they look on dark gray; together they are nearly neutral.
    private static let colors: [SIMD3<Float>] = [SIMD3(255, 72, 60), SIMD3(56, 205, 78), SIMD3(58, 104, 255)]
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Makes a picture out of colors from 0 to 255. The first row is the upper one.
    private func picture(_ width: Int, _ height: Int, _ fill: (UnsafeMutablePointer<SIMD4<UInt8>>) -> Void) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: Self.space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let data = context.data else { return nil }
        fill(data.bindMemory(to: SIMD4<UInt8>.self, capacity: width * height))
        return context.makeImage()
    }

    private static let ground = SIMD3<Float>(repeating: 27) // the window's gray

    private static func pixel(_ color: SIMD3<Float>) -> SIMD4<UInt8> {
        let c = simd_min(ground + color, SIMD3(repeating: 255))
        return SIMD4(UInt8(c.x), UInt8(c.y), UInt8(c.z), 255)
    }

    func paint(_ data: tt_scopes) -> Pictures {
        let kinds = kinds
        var new = Pictures(white: Double(data.white), top: Double(data.top), change: data.change)
        if kinds.contains(.histogram), let numbers = data.histogram { new.images[.histogram] = histogram(numbers, data.histogram_highest) }
        if data.waveform.0 != nil {
            if kinds.contains(.waveform) { new.images[.waveform] = waveform(data) }
            if kinds.contains(.parade) { new.images[.parade] = parade(data) }
        }
        if kinds.contains(.vectorscope), let graph = data.vectorscope, let colors = data.vectorscope_colors {
            new.images[.vectorscope] = vectorscope(graph, colors, Int(data.vectorscope_size))
            new.ring = withUnsafeBytes(of: data.ring) { ring in
                (0..<Int(TT_RING)).map { CGPoint(x: Double(ring.load(fromByteOffset: $0 * 8, as: Float.self)),
                                                 y: Double(ring.load(fromByteOffset: $0 * 8 + 4, as: Float.self))) }
            }
            new.circles = [data.circles.0, data.circles.1, data.circles.2].map(Double.init).filter { $0 > 0 }
        }
        return new
    }

    /// Filled curves, as high as the logarithm of how many pixels there are, which
    /// is how darktable shows it at first. Without it a few common tones would hide the rest.
    private func histogram(_ numbers: UnsafePointer<UInt32>, _ highest: UInt32) -> CGImage? {
        let width = 512, height = 200, top = log(1 + Float(max(highest, 1)))
        return picture(width, height) { pixels in
            for x in 0..<width {
                let at = Float(x) / Float(width - 1) * 255, step = min(Int(at), 254), part = at - Float(step)
                var levels = SIMD3<Float>()
                for c in 0..<3 {
                    let a = log(1 + Float(numbers[4 * step + c])), b = log(1 + Float(numbers[4 * step + 4 + c]))
                    levels[c] = (a + (b - a) * part) / top * Float(height - 8)
                }
                for y in 0..<height {
                    let up = Float(height - y)
                    var color = SIMD3<Float>()
                    for c in 0..<3 { color += Self.colors[c] * (0.45 * min(max(levels[c] - up + 1, 0), 1)) }
                    pixels[y * width + x] = Self.pixel(color)
                }
            }
        }
    }

    private func planes(_ data: tt_scopes) -> [UnsafePointer<UInt8>] { [data.waveform.0!, data.waveform.1!, data.waveform.2!] }

    private func waveform(_ data: tt_scopes) -> CGImage? {
        let width = Int(data.waveform_width), height = Int(data.waveform_height), row = Int(data.waveform_bytes_per_row), planes = planes(data)
        return picture(width, height) { pixels in
            for y in 0..<height {
                let from = (height - 1 - y) * row
                for x in 0..<width {
                    var color = SIMD3<Float>()
                    for c in 0..<3 { color += Self.colors[c] * (Float(planes[c][from + x]) / 255) }
                    pixels[y * width + x] = Self.pixel(color)
                }
            }
        }
    }

    /// The same, one color next to the other.
    private func parade(_ data: tt_scopes) -> CGImage? {
        let width = Int(data.waveform_width), height = Int(data.waveform_height), row = Int(data.waveform_bytes_per_row), planes = planes(data)
        let each = width / 3
        guard each > 0 else { return nil }
        return picture(each * 3, height) { pixels in
            for y in 0..<height {
                let from = (height - 1 - y) * row
                for c in 0..<3 {
                    for x in 0..<each {
                        let p = planes[c] + from + 3 * x
                        let level = (Float(p[0]) + Float(p[1]) + Float(p[2])) / (3 * 255)
                        pixels[y * each * 3 + c * each + x] = Self.pixel(Self.colors[c] * level * 1.4)
                    }
                }
            }
        }
    }

    private func vectorscope(_ graph: UnsafePointer<UInt8>, _ colors: UnsafePointer<UInt8>, _ size: Int) -> CGImage? {
        picture(size, size) { pixels in
            for y in 0..<size {
                let from = (size - 1 - y) * size
                for x in 0..<size {
                    let p = colors + (from + x) * 4, level = Float(graph[from + x]) / 255
                    pixels[y * size + x] = Self.pixel(SIMD3(Float(p[2]), Float(p[1]), Float(p[0])) * level)
                }
            }
        }
    }
}

/// If photos show where they have lost all detail. One switch for all tabs.
@MainActor
final class Clipping: ObservableObject {
    @Published var isShown = false { didSet { if isShown != oldValue { onChange.forEach { $0(isShown) } } } }
    var onChange: [(Bool) -> Void] = []

    func toggle() { isShown.toggle() }
}

// MARK: on screen

/// The switch, and while it is on what the two colors mean.
struct ClippingSwitch: View {
    @ObservedObject var clipping: Clipping

    var body: some View {
        HStack(spacing: 10) {
            Button("Show clipping") { clipping.toggle() }.buttonStyle(SmallButton(isOn: clipping.isShown)).focusable(false).fixedSize()
                .help("Mark where the photo has no detail left, because it is too bright or too dark (J)")
            if clipping.isShown {
                name("Too bright", ClippingColor.tooBright)
                name("Too dark", ClippingColor.tooDark)
            }
        }
    }

    private func name(_ words: String, _ color: CGColor) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(Color(cgColor: color)).frame(width: 11, height: 11).accessibilityHidden(true)
            Text(words).font(.system(size: 12)).foregroundStyle(Color.primaryText).lineLimit(1).fixedSize()
        }
    }
}

/// The names to choose from, and below them the one or two that are on.
struct ScopesView: View {
    @ObservedObject var scopes: Scopes
    let clipping: Clipping
    /// Less on a small window, so that the panels have room.
    let height: Double

    var body: some View {
        VStack(spacing: 8) {
            if scopes.isApart {
                note("The scopes are in their own window.").frame(maxWidth: .infinity, alignment: .leading)
            } else { choice }
            // the names of the two colors need the room
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { ClippingSwitch(clipping: clipping); Spacer(minLength: 0); apart }
                VStack(alignment: .leading, spacing: 8) { ClippingSwitch(clipping: clipping); apart }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
    }

    private var apart: some View {
        Button(scopes.isApart ? "Bring scopes back" : "Scopes in a window") { scopes.setApart(!scopes.isApart) }
            .buttonStyle(SmallButton()).focusable(false).fixedSize()
            .help(scopes.isApart ? "Close the window and show the scopes here again" : "Show all four in a window of their own, for example on a second screen")
    }

    @ViewBuilder private var choice: some View {
        HStack(spacing: 0) {
            ForEach(Scopes.Kind.allCases, id: \.self) { kind in
                let isOn = scopes.shown.contains(kind)
                Button { scopes.toggle(kind) } label: {
                    Text(kind.rawValue).font(.system(size: 12)).lineLimit(1).fixedSize()
                        .foregroundStyle(isOn ? Color.window : .primaryText)
                        .padding(.horizontal, 7).frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 5).fill(isOn ? Color.secondaryText : .raised))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false)
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .help("Show the \(kind.rawValue.lowercased()). Two can be on at a time.")
                if kind != .vectorscope { Spacer(minLength: 2) }
            }
        }
        ForEach(Scopes.Kind.allCases.filter(scopes.shown.contains), id: \.self) { kind in
            ScopeView(scopes: scopes, kind: kind)
                .frame(height: kind == .vectorscope ? height * 1.5 : height)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .accessibilityElement(children: .ignore).accessibilityLabel(kind.rawValue)
            note(kind.line).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ScopeView: View {
    @ObservedObject var scopes: Scopes
    let kind: Scopes.Kind

    var body: some View {
        ZStack {
            Color.window
            if kind == .vectorscope {
                ZStack {
                    Holder(layer: scopes.layer(kind))
                    Canvas(rendersAsynchronously: false) { context, size in rim(context, size) }
                }
                .aspectRatio(1, contentMode: .fit)
            } else {
                Holder(layer: scopes.layer(kind))
                Canvas(rendersAsynchronously: false) { context, size in lines(context, size) }
            }
        }
    }

    private struct Holder: NSViewRepresentable {
        let layer: CALayer

        final class Room: NSView {
            var content: CALayer?
            override func layout() {
                super.layout()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if let content, content.superlayer === layer { content.frame = bounds } // it may be in the other window by now
                CATransaction.commit()
            }
        }

        func makeNSView(context: Context) -> Room {
            let room = Room()
            room.wantsLayer = true
            room.content = layer
            room.layer?.addSublayer(layer)
            return room
        }
        func updateNSView(_ room: Room, context: Context) {}
    }

    private static let line = Color.white.opacity(0.13), strong = Color.white.opacity(0.5)

    /// Quarters of the way to white; in HDR also each doubling above it.
    private var marks: [(at: Double, name: String?, isWhite: Bool)] {
        let (white, top) = scopes.scale
        if top <= 1 { return [0.25, 0.5, 0.75].map { ($0, nil, false) } + [(1, "White", true)] }
        // the scale has even steps for the eye there, which are not even in light
        let stops = (1...Int(log2(top).rounded())).map { k in (Scale.place(of: pow(2, Double(k)), top: top), "+\(k)", false) }
        return [(white, "White", true)] + stops
    }

    private func lines(_ context: GraphicsContext, _ size: CGSize) {
        for mark in marks {
            var path = Path()
            let isHistogram = kind == .histogram
            // the last one is the edge of a histogram, but not of the others
            let at = isHistogram ? mark.at * size.width : size.height * (1 - mark.at * 8 / 9)
            if isHistogram { path.addLines([CGPoint(x: at, y: 0), CGPoint(x: at, y: size.height)]) }
            else { path.addLines([CGPoint(x: 0, y: at), CGPoint(x: size.width, y: at)]) }
            if !(isHistogram && mark.at >= 0.999) { context.stroke(path, with: .color(mark.isWhite ? Self.strong : Self.line), lineWidth: 1) }
            guard let name = mark.name, !isHistogram || scopes.scale.top > 1 else { continue }
            let words = context.resolve(Text(name).font(.system(size: 10)).foregroundStyle(mark.isWhite ? Color.primaryText : .secondaryText))
            if isHistogram { context.draw(words, at: CGPoint(x: at - 3, y: 3), anchor: .topTrailing) }
            else { context.draw(words, at: CGPoint(x: size.width - 4, y: at + 1), anchor: .topTrailing) }
        }
        if kind == .parade {
            for k in 1...2 {
                var path = Path()
                path.addLines([CGPoint(x: size.width * Double(k) / 3, y: 0), CGPoint(x: size.width * Double(k) / 3, y: size.height)])
                context.stroke(path, with: .color(Self.line), lineWidth: 1)
            }
        }
    }

    /// The strongest colors that a normal screen shows, and circles for weaker ones.
    private func rim(_ context: GraphicsContext, _ size: CGSize) {
        let middle = CGPoint(x: size.width / 2, y: size.height / 2), radius = min(size.width, size.height) / 2
        for circle in scopes.rim.circles {
            let r = circle * radius
            context.stroke(Path(ellipseIn: CGRect(x: middle.x - r, y: middle.y - r, width: 2 * r, height: 2 * r)), with: .color(Self.line), lineWidth: 1)
        }
        var cross = Path()
        cross.addLines([CGPoint(x: middle.x - 5, y: middle.y), CGPoint(x: middle.x + 5, y: middle.y)])
        cross.move(to: CGPoint(x: middle.x, y: middle.y - 5))
        cross.addLine(to: CGPoint(x: middle.x, y: middle.y + 5))
        context.stroke(cross, with: .color(Self.strong), lineWidth: 1)
        guard !scopes.rim.ring.isEmpty else { return }
        let points = scopes.rim.ring.map { CGPoint(x: middle.x + $0.x * radius, y: middle.y - $0.y * radius) }
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        context.stroke(path, with: .color(Color.white.opacity(0.3)), lineWidth: 1)
        for (k, name) in ["Red", "Yellow", "Green", "Cyan", "Blue", "Magenta"].enumerated() {
            let place = points[k * points.count / 6]
            let words = context.resolve(Text(name).font(.system(size: 9)).foregroundStyle(Color.secondaryText))
            let isLeft = place.x < middle.x
            context.draw(words, at: CGPoint(x: min(max(place.x + (isLeft ? 4 : -4), 2), size.width - 2), y: place.y), anchor: isLeft ? .leading : .trailing)
        }
    }
}

/// The scale of the scopes in HDR, as in the bridge: the PQ curve with white at 203 nits.
enum Scale {
    private static func pq(_ timesWhite: Double) -> Double {
        let p = pow(timesWhite * 203 / 10000, 2610.0 / 16384)
        return pow((3424.0 / 4096 + 2413.0 / 128 * p) / (1 + 2392.0 / 128 * p), 2523.0 / 32)
    }
    static func place(of timesWhite: Double, top: Double) -> Double { pq(timesWhite) / pq(top) }
}
