/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import QuartzCore

/// What is on top of the photo in the Edit tab: the red that shows where an area is, the
/// handles of its masks, and the brush.
@MainActor
final class MaskTools: PhotoTool {
    let layer = CALayer()
    private let red = CALayer(), shade = CAShapeLayer(), lines = CAShapeLayer(), dashes = CAShapeLayer(), knobs = CAShapeLayer(), rings = CAShapeLayer()
    private unowned let areas: Areas, view: PhotoView
    private var editor: Editor { areas.editor }

    /// Where the photo that is shown comes from.
    var places: PhotoPlaces? { didSet { draw() } }
    /// The mask, over all of the photo.
    var picture: CGImage? { didSet { showPicture() } }

    /// What can be held.
    enum Grip: Equatable { case middle, from, to, radius(Int), turn, corner(Int) }

    private typealias Place = SIMD2<Double>
    private var mouse: CGPoint?
    private var grip: Grip?
    /// The mask as it was when it was taken, and where: from there everything is counted.
    private var held: (mask: Mask, at: Place, by: Place)?
    /// The button is down for a stroke, and nothing has ended it.
    private var isPainting = false
    private var pressedAt = CGPoint.zero, cornersBefore = 0
    /// The other corner of a box around an object.
    private var boxEnd: CGPoint?
    private var frame = CGRect.null

    init(_ areas: Areas, _ view: PhotoView) {
        self.areas = areas
        self.view = view
        layer.masksToBounds = true
        red.contentsGravity = .resize
        let white = NSColor.white.cgColor, dark = NSColor.black.withAlphaComponent(0.55).cgColor
        for (shape, width) in [(shade, 3.5), (lines, 1.5), (dashes, 1.5), (knobs, 1.5), (rings, 2)] as [(CAShapeLayer, CGFloat)] {
            shape.fillColor = nil
            shape.strokeColor = white
            shape.lineWidth = width
            shape.lineJoin = .round
        }
        shade.strokeColor = dark
        dashes.lineDashPattern = [5, 4]
        knobs.fillColor = white
        knobs.strokeColor = NSColor.black.withAlphaComponent(0.7).cgColor
        for part in [red, shade, lines, dashes, knobs, rings] { layer.addSublayer(part) }
    }

    // MARK: places

    /// Where in the camera's picture a point of the view is.
    private func source(at point: CGPoint) -> Place? {
        guard let places, let place = view.anyPlace(at: point) else { return nil }
        return places.source(of: Place(place.x, place.y))
    }

    private func point(of source: Place) -> CGPoint? {
        guard let places else { return nil }
        let place = places.place(of: source)
        return view.point(of: CGPoint(x: place.x, y: place.y))
    }

    /// A line through places in the camera's picture.
    private func path(_ source: [Place], closed: Bool = false) -> CGPath {
        let path = CGMutablePath(), points = source.compactMap(point)
        guard points.count == source.count, points.count > 1 else { return path }
        path.addLines(between: points)
        if closed { path.closeSubpath() }
        return path
    }

    /// The two directions of a radial gradient.
    private static func axes(_ mask: Mask) -> (Place, Place) {
        let angle = Double(mask.turn) * .pi / 180
        return (Place(cos(angle), sin(angle)), Place(-sin(angle), cos(angle)))
    }

    private static func ellipse(_ mask: Mask, _ part: Double) -> [Place] {
        let (a, b) = axes(mask), middle = Place(mask.from), radii = Place(mask.radii) * part
        return (0..<72).map { k in
            let angle = Double(k) / 72 * 2 * .pi
            return middle + a * (radii.x * cos(angle)) + b * (radii.y * sin(angle))
        }
    }

    /// Which of the four edges is on the right in an upright gradient: the photo may be turned.
    private var right: Int {
        guard let places else { return 0 }
        let way = places.source(of: Place(0.51, 0.5)) - places.source(of: Place(0.49, 0.5))
        return (Int((atan2(way.y, way.x) / (.pi / 2)).rounded()) + 4) % 4
    }

    /// Shapes that were drawn freely can have too many corners to show.
    private static let mostCorners = 60

    /// Where the handles are in the view.
    func grips(of mask: Mask) -> [(grip: Grip, point: CGPoint)] {
        func known(_ list: [(Grip, Place)]) -> [(grip: Grip, point: CGPoint)] { list.compactMap { grip, place in point(of: place).map { (grip, $0) } } }
        switch mask.kind {
        case .linear:
            let from = Place(mask.from), to = Place(mask.to), middle: Place = (from + to) / 2
            return known([(.from, from), (.to, to), (.middle, middle)])
        case .radial:
            let (a, b) = Self.axes(mask), middle = Place(mask.from)
            let along: Place = a * Double(mask.radii.x), across: Place = b * Double(mask.radii.y)
            let edges: [Place] = [middle + along, middle + across, middle - along, middle - across]
            var all = known(edges.enumerated().map { (.radius($0), $1) } + [(.middle, middle)])
            if all.count == 5 {
                let edge = all[right].point, from = all[4].point, length = max(hypot(edge.x - from.x, edge.y - from.y), 0.01)
                all.append((.turn, CGPoint(x: edge.x + (edge.x - from.x) / length * 26, y: edge.y + (edge.y - from.y) / length * 26)))
            }
            return all
        case .shape:
            guard !mask.corners.isEmpty else { return [] }
            let middle = mask.corners.reduce(.zero, +) / Float(mask.corners.count)
            return (mask.corners.count > Self.mostCorners ? [] : known(mask.corners.enumerated().map { (.corner($0), Place($1)) }))
                + known([(.middle, Place(middle))])
        case .brush, .object, .color, .brightness: return []
        }
    }

    private func grip(at point: CGPoint) -> Grip? {
        guard areas.task == .handles, isOnPhoto, let mask = areas.chosenMask else { return nil }
        return grips(of: mask).map { ($0.grip, hypot($0.point.x - point.x, $0.point.y - point.y)) }.filter { $0.1 < 11 }.min { $0.1 < $1.1 }?.0
    }

    // MARK: drawing

    /// Nothing is drawn on a photo that is not open, or without its changes.
    private var isOnPhoto: Bool { editor.opened != nil && !editor.showsOriginal && places != nil && view.photoFrame != nil }

    func photoMoved() {
        if (view.photoFrame ?? .null) != frame { draw() }
    }

    private func showPicture() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        red.contents = picture
        red.isHidden = picture == nil || !isOnPhoto
        CATransaction.commit()
    }

    func draw() {
        frame = view.photoFrame ?? .null
        let line = CGMutablePath(), dash = CGMutablePath(), knob = CGMutablePath(), ring = CGMutablePath()
        if isOnPhoto {
            switch areas.task {
            case .handles: areas.chosenMask.map { draw($0, line, dash, knob, ring) }
            case .make(.shape, _, _):
                let corners = areas.corners.map { Place($0) }
                line.addPath(path(corners))
                if let last = corners.last.flatMap(point), let mouse {
                    dash.move(to: last)
                    dash.addLine(to: mouse)
                }
                corners.first.flatMap(point).map { knob.addEllipse(in: Self.box($0, 5)) }
            case .make(.brush, _, _), .paint: drawBrush(line, dash)
            case .make(.object, _, _), .click: drawClicks(dash, knob, ring)
            case .make: break
            }
        }
        let under = CGMutablePath()
        under.addPath(line)
        under.addPath(dash)
        under.addPath(ring)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for part in [shade, lines, dashes, knobs, rings] { part.frame = layer.bounds }
        (shade.path, lines.path, dashes.path, knobs.path, rings.path) = (under, line, dash, knob, ring)
        if !frame.isNull { red.frame = frame }
        red.isHidden = picture == nil || !isOnPhoto
        CATransaction.commit()
    }

    private static func box(_ point: CGPoint, _ radius: CGFloat) -> CGRect {
        CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
    }

    private func draw(_ mask: Mask, _ line: CGMutablePath, _ dash: CGMutablePath, _ knob: CGMutablePath, _ ring: CGMutablePath) {
        switch mask.kind {
        case .linear:
            let from = Place(mask.from), to = Place(mask.to), along = to - from
            let length = (along * along).sum().squareRoot(), across = length > 0 ? Place(-along.y, along.x) / length : Place(0, 1)
            func level(_ place: Place) -> [Place] { (-16...16).map { place + across * (Double($0) / 8) } }
            line.addPath(path(level(from)))
            dash.addPath(path(level(to)))
            line.addPath(path([from, to]))
        case .radial:
            line.addPath(path(Self.ellipse(mask, 1), closed: true))
            if let feather = areas.area?.feather, feather > 2 { dash.addPath(path(Self.ellipse(mask, Double(1 - feather / 100)), closed: true)) }
        case .shape: line.addPath(path(mask.corners.map { Place($0) }, closed: true))
        case .brush, .object, .color, .brightness: return
        }
        for (grip, point) in grips(of: mask) {
            // open ones: where nothing is selected any more, and the one that turns
            if grip == .to || grip == .turn { ring.addEllipse(in: Self.box(point, 5)) } else { knob.addEllipse(in: Self.box(point, 5)) }
        }
    }

    /// Filled ones are on the object, open ones are not.
    private func drawClicks(_ dash: CGMutablePath, _ knob: CGMutablePath, _ ring: CGMutablePath) {
        let clicks = areas.clicks, corners = clicks.filter { $0.kind == .corner }.map { Place($0.at) }
        if let boxEnd {
            dash.addRect(Self.rect(pressedAt, boxEnd))
        } else if corners.count == 2 {
            let (a, b) = (corners[0], corners[1])
            dash.addPath(path([a, Place(b.x, a.y), b, Place(a.x, b.y)], closed: true))
        }
        for click in clicks where click.kind != .corner {
            guard let point = point(of: Place(click.at)) else { continue }
            if click.kind == .on { knob.addEllipse(in: Self.box(point, 5)) } else { ring.addEllipse(in: Self.box(point, 5)) }
        }
    }

    private static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// How large it is, and how much of that is soft.
    private func drawBrush(_ line: CGMutablePath, _ dash: CGMutablePath) {
        guard let mouse, let middle = source(at: mouse) else { return }
        let brush = areas.brush
        func circle(_ radius: Float) -> [Place] {
            (0..<48).map { k in
                let angle = Double(k) / 48 * 2 * .pi
                return middle + Place(cos(angle), sin(angle)) * Double(radius)
            }
        }
        line.addPath(path(circle(brush.radius), closed: true))
        if brush.softness > 5 { dash.addPath(path(circle(brush.radius * (1 - brush.softness / 100)), closed: true)) }
    }

    // MARK: the mouse

    func hovered(at point: CGPoint?) {
        mouse = point
        switch areas.task {
        case .paint, .make(.brush, _, _), .make(.shape, _, _): draw()
        default: break
        }
    }

    func cursor(at point: CGPoint) -> NSCursor? {
        if areas.task != .handles { return .crosshair }
        return grip(at: point) == nil ? nil : .pointingHand
    }

    func pressed(at point: CGPoint, _ event: NSEvent) -> Bool {
        mouse = point
        pressedAt = point
        guard isOnPhoto, let source = source(at: point) else { return false }
        switch areas.task {
        case .handles:
            guard let found = grip(at: point), let mask = areas.chosenMask else { return false }
            take(found, of: mask, at: source)
        case .make(.shape, _, _):
            cornersBefore = areas.corners.count
            if cornersBefore > 2, let first = areas.corners.first.flatMap({ self.point(of: Place($0)) }),
               hypot(first.x - point.x, first.y - point.y) < 11 || event.clickCount > 1 {
                finishShape()
            } else {
                areas.addCorner(SIMD2<Float>(source))
            }
        case .make(.brush, _, _), .paint: beginStroke(at: source, event)
        case .make(.object, _, _), .click: return view.photoFrame?.contains(point) ?? false // it is over when the button is up
        case .make: break // it begins as soon as it is dragged
        }
        return true
    }

    private func take(_ found: Grip, of mask: Mask, at source: Place) {
        let place: Place = switch found {
        case .from: Place(mask.from)
        case .to: Place(mask.to)
        case .middle: mask.kind == .radial ? Place(mask.from) : source
        case .corner(let k): Place(mask.corners[k])
        case .radius, .turn: source
        }
        grip = found
        held = (mask, source, place - source)
        editor.begin()
    }

    func dragged(to point: CGPoint, _ event: NSEvent) {
        mouse = point
        guard let source = source(at: point) else { return }
        if held != nil { return move(to: source, straight: event.modifierFlags.contains(.shift)) }
        let isFar = hypot(point.x - pressedAt.x, point.y - pressedAt.y) > 3
        switch areas.task {
        case .make(.linear, _, _), .make(.radial, _, _):
            guard isFar, let start = self.source(at: pressedAt) else { return }
            place(from: start, to: source)
        case .make(.shape, _, _):
            guard let last = areas.corners.last.flatMap({ self.point(of: Place($0)) }), hypot(last.x - point.x, last.y - point.y) > 4 else { return }
            areas.addCorner(SIMD2<Float>(source))
        case .paint: if isPainting { paint(to: source) }
        case .make(.object, _, _), .click:
            guard isFar || boxEnd != nil else { return }
            boxEnd = point
            draw()
        default: break
        }
    }

    func released(at point: CGPoint, _ event: NSEvent) {
        mouse = point
        switch areas.task {
        case .make(.linear, _, _), .make(.radial, _, _): // a click: one of a usual size
            guard held == nil, let start = source(at: point), let end = source(at: CGPoint(x: point.x, y: point.y + (view.photoFrame?.height ?? 400) / 5)) else { break }
            place(from: start, to: end)
        case .make(.shape, _, _):
            // drawn in one go
            if cornersBefore == 0, areas.corners.count > 8 { finishShape() }
        case .make(.object, _, _), .click: select(at: point, event)
        default: break
        }
        grip = nil
        held = nil
        isPainting = false
        editor.end()
        draw()
    }

    private func select(at point: CGPoint, _ event: NSEvent) {
        let isBox = boxEnd.map { Self.rect(pressedAt, $0) }.map { $0.width > 6 && $0.height > 6 } ?? false
        boxEnd = nil
        if isBox {
            // a photo that is turned or straightened has its corners somewhere else
            let box = Self.rect(pressedAt, point)
            let places = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.minX, y: box.maxY),
                          CGPoint(x: box.maxX, y: box.maxY)].compactMap(source).map { SIMD2<Float>($0) }
            guard places.count == 4 else { return }
            let least = places.dropFirst().reduce(places[0]) { pointwiseMin($0, $1) }, most = places.dropFirst().reduce(places[0]) { pointwiseMax($0, $1) }
            areas.click([Mask.Click(at: least, kind: .corner), Mask.Click(at: most, kind: .corner)])
        } else if let source = source(at: pressedAt) {
            // the first click says what it is
            let isOut = event.modifierFlags.contains(.option) && !areas.clicks.isEmpty
            areas.click([Mask.Click(at: SIMD2<Float>(source), kind: isOut ? .out : .on)])
        }
    }

    /// The drag is not about this any more.
    func cancel() {
        boxEnd = nil
        grip = nil
        held = nil
        isPainting = false
        draw()
    }

    /// A new gradient, whose end is held from now on.
    private func place(from start: Place, to end: Place) {
        guard case .make(let kind, _, _) = areas.task else { return }
        var mask = Mask(kind: kind)
        mask.from = SIMD2<Float>(start)
        mask.to = SIMD2<Float>(end)
        if kind == .radial { mask.radii = Self.round(end - start) }
        editor.begin()
        areas.add(mask)
        guard let mask = areas.chosenMask else { return }
        grip = kind == .radial ? nil : .to
        held = (mask, start, .zero)
        draw()
    }

    private static func round(_ size: Place) -> SIMD2<Float> {
        let size = SIMD2<Float>(Float(abs(size.x)), Float(abs(size.y))), most = size.max()
        return size.clamped(lowerBound: SIMD2(repeating: max(most * 0.15, 0.002)), upperBound: SIMD2(repeating: 20))
    }

    /// - Parameter straight: Shift is held: in steps of 15 degrees, or with the same proportions
    private func move(to mouse: Place, straight: Bool) {
        guard let held else { return }
        let source = mouse + held.by, old = held.mask
        func inSteps(from middle: Place) -> SIMD2<Float> {
            guard straight else { return SIMD2<Float>(source) }
            let way = source - middle, step = Double.pi / 12, angle = (atan2(way.y, way.x) / step).rounded() * step
            return SIMD2<Float>(middle + Place(cos(angle), sin(angle)) * (way * way).sum().squareRoot())
        }
        areas.dragMask { mask in
            switch grip {
            case nil: // a new radial gradient grows from its middle
                let radii = Self.round(source - held.at)
                mask.radii = straight ? SIMD2(repeating: radii.max()) : radii
            case .from: mask.from = inSteps(from: Place(old.to))
            case .to: mask.to = inSteps(from: Place(old.from))
            case .middle where mask.kind == .radial: mask.from = SIMD2<Float>(source)
            case .middle:
                let way = SIMD2<Float>(source - held.at)
                if mask.kind == .linear { (mask.from, mask.to) = (old.from + way, old.to + way) } else { mask.corners = old.corners.map { $0 + way } }
            case .radius(let k):
                let (a, b) = Self.axes(old), way = source - Place(old.from), along = k % 2 == 0 ? a : b
                let new = Float(max(abs((way * along).sum()), 0.002)), before = k % 2 == 0 ? old.radii.x : old.radii.y
                mask.radii = straight ? old.radii * (new / max(before, 1e-4)) : k % 2 == 0 ? SIMD2(new, old.radii.y) : SIMD2(old.radii.x, new)
            case .turn:
                let way = source - Place(old.from), angle = remainder(atan2(way.y, way.x) * 180 / .pi - 90 * Double(right), 360)
                mask.turn = Float(straight ? (angle / 15).rounded() * 15 : angle)
            case .corner(let k): if mask.corners.indices.contains(k) { mask.corners[k] = SIMD2<Float>(source) }
            }
        }
        draw()
    }

    /// How much a point of the view is in the camera's picture.
    private var pixel: Float {
        guard let a = source(at: .zero), let b = source(at: CGPoint(x: 1, y: 0)) else { return 0.0005 }
        return Float(((b - a) * (b - a)).sum().squareRoot())
    }

    func finishShape() { areas.finishShape(detail: 1.5 * pixel) }

    // MARK: painting

    private func beginStroke(at source: Place, _ event: NSEvent) {
        let brush = areas.brush
        let stroke = Mask.Stroke(erases: brush.erases != event.modifierFlags.contains(.option), radius: brush.radius,
                                 softness: brush.softness / 100, strength: brush.strength / 100, points: [SIMD2<Float>(source)])
        editor.begin()
        isPainting = true
        if case .make = areas.task {
            var mask = Mask(kind: .brush)
            mask.strokes = [stroke]
            areas.add(mask)
        } else {
            areas.dragMask { $0.strokes.append(stroke) }
        }
        draw()
    }

    private func paint(to source: Place) {
        let point = SIMD2<Float>(source), near = max(areas.brush.radius * 0.12, pixel)
        areas.dragMask { mask in
            guard let last = mask.strokes.last?.points.last, ((point - last) * (point - last)).sum().squareRoot() > near else { return }
            mask.strokes[mask.strokes.count - 1].points.append(point)
        }
        draw()
    }
}
