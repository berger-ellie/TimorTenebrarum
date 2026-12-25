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
import TimorBridge

/// One curve to work on: click to add a point, drag it, double-click it to remove it.
struct GraphHolder: NSViewRepresentable {
    @ObservedObject var editor: Editor
    let curve: Curve

    func makeNSView(context: Context) -> CurveGraph { CurveGraph(editor) }

    func updateNSView(_ graph: CurveGraph, context: Context) {
        graph.isEnabled = context.environment.isEnabled
        graph.show(curve, editor.adjust[curve.raw], softness: editor.adjust[TT_SOFTNESS],
                   selected: editor.selectedPoint(of: curve), ToneAxis(isHDR: editor.isHDR))
    }
}

final class CurveGraph: NSView {
    var isEnabled = true { didSet { if isEnabled != oldValue { needsDisplay = true }; if !isEnabled { isDragging = false } } }
    private weak var editor: Editor?
    private(set) var curve = Curve.rgb
    private var stored: [Curve.Point] = [], softness: Float = 0, selected: Int?, axis = ToneAxis()
    private var photo: CurvePhoto?, mark: Float?
    private var heights: [Double] = []
    private var isDragging = false, grab = CGSize.zero, last = NSPoint.zero
    private static let edge = 8.0 // room for points in the corners

    init(_ editor: Editor) {
        self.editor = editor
        super.init(frame: .zero)
        wantsLayer = true
        editor.graphs.add(self)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: what it shows

    func show(_ curve: Curve, _ points: [Curve.Point], softness: Float, selected: Int?, _ axis: ToneAxis) {
        if curve != self.curve { isDragging = false }
        let isNew = curve != self.curve || axis != self.axis
        guard isNew || points != stored || softness != self.softness || selected != self.selected else { return }
        (self.curve, stored, self.softness, self.selected, self.axis) = (curve, points, softness, selected, axis)
        if isNew {
            mark = nil
            photo = editor?.curvePhotos[curve]
            heights = []
        }
        setAccessibilityLabel("\(curve.rawValue) curve")
        setAccessibilityValueDescription(points.isEmpty ? "changes nothing" : "\(points.count) points")
        needsDisplay = true
    }

    /// The engine has news about the photo.
    func photoChanged() {
        photo = editor?.curvePhotos[curve]
        heights = []
        needsDisplay = true
    }

    /// Where the pointer is in the photo.
    func mark(_ place: CGPoint?) {
        let new = place.flatMap { photo?.place(at: $0) }
        guard new != mark else { return }
        mark = new
        needsDisplay = true
    }

    private var points: [Curve.Point] { curve.shown(stored) }

    // MARK: places

    private var box: NSRect { bounds.insetBy(dx: Self.edge, dy: Self.edge) }

    private func x(_ value: Float) -> Double { box.minX + (curve.isTone ? axis.place(value) : Double(value)) * box.width }
    private func y(_ value: Float) -> Double {
        box.minY + (curve.isTone ? axis.place(value) : curve.isDiagonal ? Double(value) : Double(value + 1) / 2) * box.height
    }
    private func at(_ point: Curve.Point) -> NSPoint { NSPoint(x: x(point.x), y: y(point.y)) }

    private func point(at place: NSPoint) -> Curve.Point {
        let h = min(max((place.x - box.minX) / box.width, 0), 1), v = min(max((place.y - box.minY) / box.height, 0), 1)
        return curve.isTone ? Curve.Point(axis.value(h), axis.value(v)) : Curve.Point(Float(h), curve.isDiagonal ? Float(v) : Float(2 * v - 1))
    }

    /// For the self-test, in the window.
    func place(of point: Curve.Point) -> NSPoint { convert(at(point), to: nil) }

    /// Points above white can't be reached in SDR, where nothing is brighter.
    private func isReachable(_ point: Curve.Point) -> Bool { !curve.isTone || point.x <= axis.top + 1e-4 }

    private func number(at place: NSPoint) -> Int? {
        let all = points.enumerated().filter { isReachable($0.element) }.map { ($0.offset, hypot(at($0.element).x - place.x, at($0.element).y - place.y)) }
        return all.min { $0.1 < $1.1 }.flatMap { $0.1 <= 9 ? $0.0 : nil }
    }

    // MARK: drawing

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let box = box
        Look.window.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        if let picture = Backdrop.picture(curve) {
            context.setAlpha(isEnabled ? 0.55 : 0.25)
            context.interpolationQuality = .medium
            context.draw(picture, in: box)
            context.setAlpha(1)
        }
        drawGrid(box)
        drawHistogram(box)
        drawCurve(box)
        if isEnabled { drawMark(box) }
        for (k, point) in points.enumerated() where isReachable(point) {
            let at = at(point), isSelected = k == selected, r = isSelected ? 5.5 : 4.5
            let knob = NSBezierPath(ovalIn: NSRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r))
            Look.window.setStroke()
            knob.lineWidth = 3
            knob.stroke()
            (isSelected ? Look.accent : Look.text).setFill()
            knob.fill()
        }
    }

    private func drawGrid(_ box: NSRect) {
        NSColor(white: 1, alpha: 0.1).setFill()
        for k in 1..<4 {
            NSRect(x: box.minX + box.width * Double(k) / 4, y: box.minY, width: 1, height: box.height).fill()
            NSRect(x: box.minX, y: box.minY + box.height * Double(k) / 4, width: box.width, height: 1).fill()
        }
        // what changes nothing
        let still = NSBezierPath()
        still.move(to: curve.isDiagonal ? NSPoint(x: box.minX, y: box.minY) : NSPoint(x: box.minX, y: box.midY))
        still.line(to: curve.isDiagonal ? NSPoint(x: box.maxX, y: box.maxY) : NSPoint(x: box.maxX, y: box.midY))
        still.setLineDash([3, 3], count: 2, phase: 0)
        NSColor(white: 1, alpha: 0.35).setStroke()
        still.stroke()
        if curve.isTone, axis.isHDR {
            NSColor(white: 1, alpha: 0.5).setFill()
            NSRect(x: x(1), y: box.minY, width: 1, height: box.height).fill()
            NSRect(x: box.minX, y: y(1), width: box.width, height: 1).fill()
        }
        for (text, isRight, middle) in captions {
            let words = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: Look.secondary])
            let width = words.size().width
            // beside the points in the corners, and where a straight curve has already left the words behind
            words.draw(at: NSPoint(x: middle.map { x($0) - width - 4 } ?? (isRight ? box.maxX - width - 3 : box.minX + 26), y: box.minY + 1))
        }
    }

    private var captions: [(String, isRight: Bool, at: Float?)] {
        if curve.isTone { return axis.isHDR ? [("Black", false, nil), ("White", false, 1), ("4 stops over white", true, nil)] : [("Black", false, nil), ("White", true, nil)] }
        if curve.isRing { return [] }
        return curve == .lumSat ? [("Dark", false, nil), ("Bright", true, nil)] : [("Gray", false, nil), ("Colorful", true, nil)]
    }

    /// The photo's own, on the same axis as the curve.
    private func drawHistogram(_ box: NSRect) {
        guard let photo, photo.to > photo.from else { return }
        let columns = max(Int(box.width), 1)
        if heights.count != columns {
            let steps = Double(photo.histogram.count - 1), range = Double(photo.to - photo.from)
            // everything below each step, to take as much of them as a column covers
            var below = [0.0]
            for count in photo.histogram { below.append(below.last! + Double(count)) }
            func amount(_ column: Int) -> Double {
                let place = Double(column) / Double(columns), value = Double(curve.isTone ? axis.value(place) : Float(place))
                let step = min(max((value - Double(photo.from)) / range * steps + 0.5, 0), steps + 1), k = min(Int(step), below.count - 2)
                return below[k] + (step - Double(k)) * (below[k + 1] - below[k])
            }
            heights = (0..<columns).map { amount($0 + 1) - amount($0) }
            // the few highest, such as clipped white, do not make the rest flat
            let full = heights.sorted()[columns * 98 / 100]
            let most = full > 0 ? full * 1.15 : max(heights.max() ?? 0, 1)
            heights = heights.map { min($0 / most, 1) }
        }
        let shape = NSBezierPath()
        shape.move(to: NSPoint(x: box.minX, y: box.minY))
        for (k, height) in heights.enumerated() { shape.line(to: NSPoint(x: box.minX + Double(k) + 0.5, y: box.minY + height * box.height * 0.8)) }
        shape.line(to: NSPoint(x: box.maxX, y: box.minY))
        shape.close()
        NSColor(white: 1, alpha: Backdrop.picture(curve) == nil ? 0.13 : 0.22).setFill()
        shape.fill()
    }

    private var line: NSColor {
        switch curve {
        case .red: Look.color(0xff8a80)
        case .green: Look.color(0x8fdc8f)
        case .blue: Look.color(0x93b4ff)
        default: Look.text
        }
    }

    private func drawCurve(_ box: NSRect) {
        let top = curve.isTone ? axis.top : 1, count = curve.isTone && axis.isHDR ? 8192 : max(Int(box.width) * 2, 8)
        let values = curve.values(stored, softness: softness, from: 0, to: top, count: count)
        let path = NSBezierPath()
        var last = -1.0
        for (k, value) in values.enumerated() {
            let place = NSPoint(x: x(Float(k) / Float(count - 1) * top), y: y(value))
            guard place.x >= last + 0.4 || k == count - 1 else { continue }
            last = place.x
            path.isEmpty ? path.move(to: place) : path.line(to: place)
        }
        path.lineJoinStyle = .round
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: bounds.insetBy(dx: 0, dy: Self.edge - 2)).addClip()
        Look.window.withAlphaComponent(0.75).setStroke()
        path.lineWidth = 4
        path.stroke()
        line.withAlphaComponent(isEnabled ? 1 : 0.5).setStroke()
        path.lineWidth = 1.75
        path.stroke()
    }

    private func drawMark(_ box: NSRect) {
        guard let mark, x(mark) <= box.maxX + 1 else { return }
        Look.text.withAlphaComponent(0.8).setFill()
        NSRect(x: x(mark) - 0.5, y: box.minY, width: 1, height: box.height).fill()
        let at = NSPoint(x: x(mark), y: min(max(y(curve.value(at: mark, stored, softness: softness)), box.minY), box.maxY))
        let ring = NSBezierPath(ovalIn: NSRect(x: at.x - 4, y: at.y - 4, width: 8, height: 8))
        Look.window.setFill()
        ring.fill()
        Look.text.setStroke()
        ring.lineWidth = 1.5
        ring.stroke()
    }

    // MARK: mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { if isEnabled { editor?.focus(.curve(curve.raw)) } }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let editor else { return }
        (window as? Window)?.giveKeysBack() // among them Delete
        let place = convert(event.locationInWindow, from: nil), old = number(at: place)
        if event.clickCount == 2, let old { return editor.removePoint(old, of: curve) }
        editor.begin()
        last = place
        if let old {
            editor.selectPoint(old, of: curve)
            let knob = at(points[old])
            grab = CGSize(width: place.x - knob.x, height: place.y - knob.y)
            isDragging = true
        } else {
            var new = point(at: place)
            // close to the curve it goes onto it, and nothing changes yet
            let now = curve.value(at: new.x, stored, softness: softness)
            if abs(y(now) - place.y) < 8 { new.y = now }
            grab = .zero
            isDragging = editor.addPoint(new, to: curve)
            if isDragging { grab = CGSize(width: 0, height: place.y - y(new.y)) } else { editor.end() }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, let editor, let k = editor.selectedPoint(of: curve) else { return }
        let place = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.shift) {
            // the point falls behind the mouse, which then holds it from there
            grab.width += (place.x - last.x) * 0.8
            grab.height += (place.y - last.y) * 0.8
        }
        last = place
        let points = curve.shown(editor.adjust[curve.raw])
        guard points.indices.contains(k) else { return }
        var new = point(at: NSPoint(x: place.x - grab.width, y: place.y - grab.height))
        // a point in a corner stays exactly there
        if curve.isDiagonal, abs(new.x) < 0.001 { new.x = 0 }
        let room = curve.room(for: k, in: points, top: axis.top)
        new.x = min(max(new.x, room.lowerBound), room.upperBound)
        if new != points[k] { editor.movePoint(k, of: curve, to: new) }
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        editor?.end()
    }

    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        if new == nil, isDragging { isDragging = false; editor?.end() }
    }
}

/// Behind the color curves: what a color with this hue, brightness or saturation
/// would become if the curve went through here.
@MainActor
private enum Backdrop {
    private static var pictures: [Curve: CGImage] = [:]

    static func picture(_ curve: Curve) -> CGImage? {
        guard !curve.isTone else { return nil }
        if let picture = pictures[curve] { return picture }
        let width = 180, height = 48
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data?.bindMemory(to: UInt8.self, capacity: width * height * 4) else { return nil }
        var rgb: [Float] = [0, 0, 0]
        let blue: Float = 0.75
        for row in 0..<height {
            for column in 0..<width {
                let x = (Float(column) + 0.5) / Float(width), v = 1 - (Float(row) + 0.5) / Float(height), y = 2 * v - 1
                switch curve {
                case .hueHue: tt_hue_color(x + 0.25 * y, 62, 48, &rgb)
                case .hueSat: tt_hue_color(x, 62, 34 * (1 + y), &rgb)
                case .hueLum: tt_hue_color(x, 50 * pow(2, 0.85 * y), 48, &rgb)
                case .lumSat: tt_hue_color(blue, 8 + 84 * x, 30 * (1 + y), &rgb)
                case .satSat: tt_hue_color(blue, 55, min(60 * x * (1 + y), 90), &rgb)
                case .satLum: tt_hue_color(blue, 50 * (1 + 0.7 * y), 60 * x, &rgb)
                default: tt_hue_color(blue, 55, 70 * v, &rgb) // chroma
                }
                for c in 0..<3 { data[4 * (row * width + column) + c] = UInt8(rgb[c] * 255) }
            }
        }
        pictures[curve] = context.makeImage()
        return pictures[curve]
    }
}
