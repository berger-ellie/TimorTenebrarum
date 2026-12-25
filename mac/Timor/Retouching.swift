/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import SwiftUI

/// Healing and cloning in the Edit tab: which spot is chosen, and what the next one is like.
@MainActor
final class Retouching: ObservableObject {
    /// Whether the mouse retouches. Else it is for the areas.
    @Published private(set) var isOpen = false
    @Published private(set) var selected: Int?
    /// Where all the spots are.
    @Published private(set) var showsSpots = true
    /// What the next spot gets.
    @Published private(set) var brush = Brush() { didSet { tools?.draw() } }

    struct Brush: Equatable {
        var kind = Spot.Kind.heal
        var size: Float = 35, feather: Float = 50, opacity: Float = 100

        /// From a speck of dust to a sixth of the photo.
        static func radius(_ size: Float) -> Float { 0.0015 * pow(110, size / 100) }
        static func size(_ radius: Float) -> Float { min(max(log(radius / 0.0015) / log(110) * 100, 0), 100) }
    }

    unowned let editor: Editor
    private(set) var tools: SpotTools?

    init(editor: Editor) {
        self.editor = editor
        tools = editor.view.map { SpotTools(self, $0) }
    }

    var retouch: Retouch { editor.edits.retouch }
    var spots: [Spot] { retouch.spots }
    var spot: Spot? { selected.flatMap { spots.indices.contains($0) ? spots[$0] : nil } }
    var hasRoom: Bool { spots.count < Retouch.most }

    // MARK: which one

    func open() {
        guard !isOpen else { return }
        editor.areas.select(nil)
        isOpen = true
        showsSpots = true
        editor.areas.toolChanged()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        selected = nil
        editor.areas.toolChanged()
    }

    func select(_ k: Int?) {
        if selected != k { selected = k }
        if let spot { brush = Brush(kind: spot.kind, size: Brush.size(spot.size), feather: spot.feather, opacity: spot.opacity) }
        tools?.draw()
    }

    func toggleSpots() {
        showsSpots.toggle()
        tools?.draw()
    }

    /// Another photo is open, or none.
    func photoChanged() {
        selected = nil
        tools?.cancel()
    }

    /// The spots are others now, also by an undo.
    func changed(from old: Retouch) {
        if let selected, !spots.indices.contains(selected) { self.selected = nil }
        tools?.draw()
    }

    // MARK: changes

    /// While something of the chosen spot is dragged.
    func drag(_ work: (inout Spot) -> Void) {
        guard let selected else { return }
        editor.set(retouch: { if $0.spots.indices.contains(selected) { work(&$0.spots[selected]) } })
    }

    /// A slider: for the chosen spot, and for the next ones.
    func drag(_ value: WritableKeyPath<Brush, Float>, to new: Float) {
        brush[keyPath: value] = min(max(new, 0), 100)
        drag(put)
    }

    func choose(_ kind: Spot.Kind) {
        brush.kind = kind
        if spot != nil, let selected { editor.changeEdits { put(&$0.retouch.spots[selected]) } }
    }

    private func put(_ spot: inout Spot) {
        spot.kind = brush.kind
        spot.size = Brush.radius(brush.size)
        spot.feather = brush.feather
        spot.opacity = brush.opacity
    }

    func setOn(_ isOn: Bool) { editor.changeEdits { $0.retouch.isOn = isOn } }

    /// Something was painted over. It gets its picture from a place nearby.
    func add(_ points: [SIMD2<Float>]) {
        guard hasRoom, let first = points.first else { return }
        var new = Spot(kind: brush.kind, size: 0, source: first, points: points)
        put(&new)
        new.source = tools?.source(for: new, avoiding: spots.map { (points: $0.points, size: $0.size) }) ?? first + SIMD2(new.size * 3, 0)
        editor.changeEdits {
            $0.retouch.spots.append(new)
            $0.retouch.isOn = true
        }
        selected = spots.count - 1
        tools?.draw()
    }

    /// Another place for the chosen one, if the first was not good.
    func findAnother() {
        guard let selected, let spot, let tools else { return }
        // not where it is now, nor where it was just before
        var ways = [spot.way]
        if let tried, tried.spot == selected, tried.ways.last == spot.way { ways = tried.ways }
        var others = spots.enumerated().filter { $0.offset != selected }.map { (points: $0.element.points, size: $0.element.size) }
        others += ways.map { way in (points: spot.points.map { $0 + way }, size: spot.size) }
        guard let source = tools.source(for: spot, avoiding: others), let first = spot.points.first else { return }
        tried = (selected, Array((ways + [source - first]).suffix(8)))
        editor.changeEdits { $0.retouch.spots[selected].source = source }
    }
    private var tried: (spot: Int, ways: [SIMD2<Float>])?

    func remove() {
        guard let selected, spot != nil else { return }
        self.selected = nil
        editor.changeEdits { $0.retouch.spots.remove(at: selected) }
    }

    func removeAll() {
        selected = nil
        editor.changeEdits { $0.retouch = Retouch() }
    }

    // MARK: words and keys

    /// "2 spots healed, 1 cloned"
    var summary: String {
        let healed = spots.filter { $0.kind == .heal }.count, cloned = spots.count - healed
        func many(_ count: Int) -> String { count == 1 ? "1 spot" : "\(count) spots" }
        if spots.isEmpty { return "Nothing healed or cloned yet" }
        if cloned == 0 { return many(healed) + " healed" }
        return healed == 0 ? many(cloned) + " cloned" : many(healed) + " healed, \(cloned) cloned"
    }

    /// Where the spots are in the photo as it is shown, both from 0 to 1, and their sizes in its width.
    var dots: [(place: CGPoint, size: CGFloat)] {
        guard let places = tools?.places else { return [] }
        return spots.flatMap { spot in
            spot.points.map { point in
                let place = places.place(of: SIMD2<Double>(point)), edge = places.place(of: SIMD2<Double>(point + SIMD2(spot.size, 0)))
                return (place: CGPoint(x: place.x, y: place.y), size: hypot(edge.x - place.x, (edge.y - place.y) / shape))
            }
        }
    }

    /// The photo's width by its height.
    var shape: CGFloat {
        guard let info = editor.view?.picture?.info, info.whole_width > 0, info.whole_height > 0 else { return 1.5 }
        return CGFloat(info.whole_width / info.whole_height)
    }

    func keyDown(_ event: NSEvent) -> Bool {
        switch (event.specialKey, event.charactersIgnoringModifiers?.lowercased()) {
        case (.delete, _), (.deleteForward, _): if !event.isARepeat { remove() }
        case (_, "\u{1b}"): if selected != nil { select(nil) } else { close() }
        case (_, "m"): if !event.isARepeat { toggleSpots() }
        case (_, "["): step(-5)
        case (_, "]"): step(5)
        default: return false
        }
        return true
    }

    private func step(_ by: Float) {
        editor.end()
        drag(\.size, to: brush.size + by)
        editor.end()
    }
}

/// What is on top of the photo while it is retouched: the spots, where the chosen one gets its
/// picture from, and the brush.
@MainActor
final class SpotTools: PhotoTool {
    let layer = CALayer()
    private let paint = CAShapeLayer(), shade = CAShapeLayer(), others = CAShapeLayer(), lines = CAShapeLayer(), dashes = CAShapeLayer()
    private unowned let retouching: Retouching, view: PhotoView
    private var editor: Editor { retouching.editor }

    /// Where the photo that is shown comes from.
    var places: PhotoPlaces? { didSet { draw() } }

    private typealias Place = SIMD2<Double>
    private enum Grip { case spot(Int), source }
    private var mouse: CGPoint?, frame = CGRect.null
    /// What is dragged, how it was before, and where it was taken.
    private var held: (grip: Grip, spot: Spot, at: Place)?
    /// What is just being painted over.
    private var stroke: [SIMD2<Float>] = []

    init(_ retouching: Retouching, _ view: PhotoView) {
        self.retouching = retouching
        self.view = view
        layer.masksToBounds = true
        for (shape, width) in [(shade, 3.5), (others, 1), (lines, 1.5), (dashes, 1.5), (paint, 1)] as [(CAShapeLayer, CGFloat)] {
            shape.fillColor = nil
            shape.strokeColor = NSColor.white.cgColor
            shape.lineWidth = width
            shape.lineJoin = .round
            shape.lineCap = .round
        }
        shade.strokeColor = NSColor.black.withAlphaComponent(0.55).cgColor
        others.strokeColor = NSColor.white.withAlphaComponent(0.7).cgColor
        paint.strokeColor = NSColor.white.withAlphaComponent(0.45).cgColor
        dashes.lineDashPattern = [5, 4]
        for part in [paint, shade, others, lines, dashes] { layer.addSublayer(part) }
    }

    // MARK: places

    private func source(at point: CGPoint) -> Place? {
        guard let places, let place = view.anyPlace(at: point) else { return nil }
        return places.source(of: Place(place.x, place.y))
    }

    private func point(of source: SIMD2<Float>) -> CGPoint? {
        guard let places else { return nil }
        let place = places.place(of: Place(source))
        return view.point(of: CGPoint(x: place.x, y: place.y))
    }

    /// How large something is in the view, close to this place.
    private func length(_ size: Float, at place: SIMD2<Float>) -> CGFloat {
        guard let a = point(of: place), let b = point(of: place + SIMD2(size, 0)) else { return 0 }
        return hypot(b.x - a.x, b.y - a.y)
    }

    private func line(_ points: [SIMD2<Float>]) -> CGMutablePath {
        let path = CGMutablePath(), points = points.compactMap(point)
        guard let first = points.first else { return path }
        path.addLines(between: points.count > 1 ? points : [first, CGPoint(x: first.x + 0.01, y: first.y)])
        return path
    }

    /// Around all that a spot covers, moved by this much.
    private func outline(_ spot: Spot, moved way: SIMD2<Float> = .zero) -> CGPath {
        guard let first = spot.points.first else { return CGMutablePath() }
        let radius = max(length(spot.size, at: first + way), 1)
        if spot.points.count == 1 {
            return point(of: first + way).map { CGPath(ellipseIn: CGRect(x: $0.x - radius, y: $0.y - radius, width: 2 * radius, height: 2 * radius), transform: nil) }
                ?? CGMutablePath()
        }
        return line(spot.points.map { $0 + way }).copy(strokingWithWidth: 2 * radius, lineCap: .round, lineJoin: .round, miterLimit: 1)
            .normalized(using: .winding)
    }

    /// If this point of the view is on a spot, or close to a small one.
    private func isOn(_ spot: Spot, _ way: SIMD2<Float> = .zero, _ point: CGPoint) -> Bool {
        guard let first = spot.points.first else { return false }
        let width = 2 * max(length(spot.size, at: first + way), 8)
        return line(spot.points.map { $0 + way }).copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(point)
    }

    private func grip(at point: CGPoint) -> Grip? {
        guard isOnPhoto, retouching.showsSpots else { return nil }
        if let selected = retouching.selected, let spot = retouching.spot {
            if isOn(spot, .zero, point) { return .spot(selected) }
            if isOn(spot, spot.way, point) { return .source }
        }
        return retouching.spots.indices.reversed().first { isOn(retouching.spots[$0], .zero, point) }.map { .spot($0) }
    }

    /// A place that this spot could get its picture from: one that is on the screen now, if
    /// there is any.
    func source(for spot: Spot, avoiding others: [(points: [SIMD2<Float>], size: Float)]) -> SIMD2<Float>? {
        guard let places, let picture = view.picture, let first = spot.points.first else { return nil }
        let info = picture.info
        let whole = SIMD2<Double>(Double(info.whole_width), Double(info.whole_height)), corner = SIMD2<Double>(Double(info.left), Double(info.top))
        let scale = SIMD2<Double>(Double(info.width) / Double(info.shown_width), Double(info.height) / Double(info.shown_height))
        func pixel(_ source: SIMD2<Float>) -> SIMD2<Float> { SIMD2<Float>((places.place(of: Place(source)) * whole - corner) * scale) }
        func pixels(_ size: Float, _ at: SIMD2<Float>) -> Float {
            let way = pixel(at + SIMD2(size, 0)) - pixel(at)
            return (way * way).sum().squareRoot()
        }
        let start = pixel(first)
        let avoid = others.flatMap { other in other.points.map { (place: pixel($0), size: pixels(other.size, $0)) } }
        guard let way = picture.suggestSource(size: pixels(spot.size, first), points: spot.points.map(pixel), avoid: avoid) else { return nil }
        return SIMD2<Float>(places.source(of: (SIMD2<Double>(start + way) / scale + corner) / whole))
    }

    // MARK: drawing

    private var isOnPhoto: Bool { editor.opened != nil && !editor.showsOriginal && places != nil && view.photoFrame != nil }

    func photoMoved() {
        if (view.photoFrame ?? .null) != frame { draw() }
    }

    func draw() {
        frame = view.photoFrame ?? .null
        let other = CGMutablePath(), line = CGMutablePath(), dash = CGMutablePath()
        var painted: (path: CGPath, width: CGFloat)?
        if isOnPhoto {
            if retouching.showsSpots, retouching.retouch.isOn {
                for (k, spot) in retouching.spots.enumerated() where k != retouching.selected { other.addPath(outline(spot)) }
                if let spot = retouching.spot {
                    line.addPath(outline(spot))
                    dash.addPath(outline(spot, moved: spot.way))
                    connect(spot, line)
                }
            }
            if let first = stroke.first {
                painted = (self.line(stroke), 2 * max(length(Retouching.Brush.radius(retouching.brush.size), at: first), 1))
            } else if held == nil, let mouse, grip(at: mouse) == nil, let middle = source(at: mouse) {
                let brush = retouching.brush, spot = Spot(kind: brush.kind, size: Retouching.Brush.radius(brush.size), source: .zero, points: [SIMD2<Float>(middle)])
                line.addPath(outline(spot))
                if brush.feather > 5 {
                    var inner = spot
                    inner.size *= 1 - brush.feather / 100
                    dash.addPath(outline(inner))
                }
            }
        }
        let under = CGMutablePath()
        for part in [other, line, dash] { under.addPath(part) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for part in [paint, shade, others, lines, dashes] { part.frame = layer.bounds }
        (shade.path, others.path, lines.path, dashes.path) = (under, other, line, dash)
        paint.path = painted?.path
        paint.lineWidth = painted?.width ?? 1
        CATransaction.commit()
    }

    /// From the edge of the place that the picture comes from to the edge of the spot.
    private func connect(_ spot: Spot, _ line: CGMutablePath) {
        guard let first = spot.points.first, let to = point(of: first), let from = point(of: spot.source) else { return }
        let far = hypot(to.x - from.x, to.y - from.y), radius = length(spot.size, at: first)
        guard far > 2 * radius + 6 else { return }
        let x = (to.x - from.x) / far * radius, y = (to.y - from.y) / far * radius
        line.move(to: CGPoint(x: from.x + x, y: from.y + y))
        line.addLine(to: CGPoint(x: to.x - x, y: to.y - y))
    }

    // MARK: the mouse

    func hovered(at point: CGPoint?) {
        mouse = point
        draw()
    }

    func cursor(at point: CGPoint) -> NSCursor? { grip(at: point) == nil ? .crosshair : .pointingHand }

    func pressed(at point: CGPoint, _ event: NSEvent) -> Bool {
        mouse = point
        guard isOnPhoto, let source = source(at: point) else { return false }
        // Option paints over what is there already
        if !event.modifierFlags.contains(.option), let grip = grip(at: point) {
            if case .spot(let k) = grip { retouching.select(k) }
            if let spot = retouching.spot { held = (grip, spot, source) }
        } else if retouching.hasRoom {
            retouching.select(nil)
            stroke = [SIMD2<Float>(source)]
        }
        draw()
        return true
    }

    func dragged(to point: CGPoint, _ event: NSEvent) {
        mouse = point
        guard let source = source(at: point) else { return }
        if let held {
            let way = SIMD2<Float>(source - held.at)
            retouching.drag { spot in
                switch held.grip {
                case .spot: spot.points = held.spot.points.map { $0 + way }
                case .source: spot.source = held.spot.source + way
                }
            }
        } else if let last = stroke.last {
            let new = SIMD2<Float>(source), near = Retouching.Brush.radius(retouching.brush.size) * 0.15
            if ((new - last) * (new - last)).sum().squareRoot() > near { stroke.append(new) }
        }
        draw()
    }

    func released(at point: CGPoint, _ event: NSEvent) {
        mouse = point
        held = nil
        editor.end()
        let done = stroke
        stroke = []
        // a line needs no more points than one can see
        if !done.isEmpty { retouching.add(Areas.simple(done, Retouching.Brush.radius(retouching.brush.size) * 0.08)) }
        draw()
    }

    /// The drag is not about this any more.
    func cancel() {
        held = nil
        stroke = []
        draw()
    }
}
