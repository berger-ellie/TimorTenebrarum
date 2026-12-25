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

/// A slider's name, its number, which can be typed, and the track. A double-click
/// on the name sets it back.
struct ControlSlider: View {
    @ObservedObject var editor: Editor
    let name: String, control: tt_control
    var look = Track.Look.plain
    var help = ""
    /// Next to a wheel there is less room.
    var isSmall = false
    /// The name for VoiceOver if this one needs what is around it.
    var spoken: String?

    var body: some View {
        ValueSlider(editor: editor, name: name, value: editor.adjust[control], range: Adjust.range(control), format: Self.format(control),
                    look: look, help: help, isSmall: isSmall, spoken: spoken, drag: { editor.set([(control, $0)]) },
                    type: { editor.set(control, to: $0) }, reset: { editor.reset([control]) }, hover: { editor.focus(control) })
    }

    static func format(_ control: tt_control) -> NumberFormat {
        switch control {
        case TT_EXPOSURE, TT_MIDDLE, TT_FILM_EXPOSURE, TT_FILM_PUSH: .stops
        case TT_TEMPERATURE: .kelvin
        case TT_SHARP_RADIUS: .exact(unit: " px", signed: false)
        case TT_STRAIGHTEN: .exactDegrees
        default: Adjust.range(control).upperBound == 360 ? .degrees : Adjust.range(control).lowerBound == 0 ? .plain : .signed
        }
    }
}

/// A name, a number to type, and a slider.
struct ValueSlider: View {
    @ObservedObject var editor: Editor
    let name: String, value: Float, range: ClosedRange<Float>, format: NumberFormat
    var look = Track.Look.plain, help = "", isSmall = false, spoken: String?
    let drag: (Float) -> Void, type: (Float) -> Void, reset: () -> Void, hover: () -> Void

    var body: some View {
        let isReady = editor.opened != nil
        VStack(spacing: isSmall ? 0 : 1) {
            HStack(spacing: 4) {
                Text(name).font(.system(size: isSmall ? 11 : 13)).lineLimit(1).fixedSize()
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2, perform: reset)
                    .help([help, "Double-click to reset."].filter { !$0.isEmpty }.joined(separator: " "))
                Spacer(minLength: 2)
                NumberField(value: value, format: format, name: spoken ?? name, isSmall: isSmall, commit: type)
                    .frame(width: isSmall ? 44 : 74, height: 18)
            }
            TrackHolder(value: value, range: range, look: look, name: spoken ?? name, words: format.text(value),
                        begin: { editor.begin() }, change: drag, end: { editor.end() }, hover: hover)
                .frame(height: 18)
        }
        .disabled(!isReady).opacity(isReady ? 1 : 0.45)
    }
}

enum NumberFormat: Equatable {
    case signed, plain, stops, kelvin, degrees
    /// With one digit after the point.
    case exact(unit: String, signed: Bool)
    static let exactDegrees = exact(unit: "°", signed: true)
    /// One side of a shape.
    case ratio
    case millimeters

    func text(_ value: Float) -> String {
        switch self {
        case .signed: value.rounded() == 0 ? "0" : String(format: "%+d", Int(value.rounded()))
        case .plain: "\(Int(value.rounded()))"
        case .stops: abs(value) < 0.005 ? "0 stops" : String(format: "%+.2f stops", value)
        case .kelvin: "\(Int(value.rounded())) K"
        case .degrees: "\(Int(value.rounded()))°"
        case .ratio: String(format: "%.4g", value)
        case .millimeters: String(format: "%.4g mm", value)
        case .exact(let unit, let signed): (abs(value) < 0.05 ? "0" : String(format: signed ? "%+.1f" : "%.1f", value)) + unit
        }
    }

    /// "1,5" and "1.5" both work, and so do numbers with their unit.
    func value(_ text: String) -> Float? {
        var number = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "−", with: "-")
        number = String(number.prefix { "+-0123456789., ’'\u{a0}".contains($0) }).filter { !" ’'\u{a0}".contains($0) }
        if self == .kelvin { number = number.filter(\.isNumber) } // "5,500" are not 5.5 kelvin
        return Float(number.replacingOccurrences(of: ",", with: ".")).flatMap { $0.isFinite ? $0 : nil }
    }

    var step: Float { self == .stops || self == .exact(unit: " px", signed: false) || self == .exactDegrees ? 0.1 : self == .kelvin ? 50 : 1 }
}

// MARK: numbers

struct NumberField: NSViewRepresentable {
    let value: Float, format: NumberFormat, name: String
    var isSmall = false
    let commit: (Float) -> Void

    func makeNSView(context: Context) -> Field { Field(isSmall ? 11 : 12) }

    func updateNSView(_ field: Field, context: Context) {
        field.commit = commit
        field.format = format
        field.setAccessibilityLabel(name)
        field.isEnabled = context.environment.isEnabled
        field.show(value)
    }

    /// Looks like text until one clicks it. Enter or a click elsewhere takes the new
    /// number, Esc keeps the old one, and the up and down arrows go in steps.
    final class Field: NSTextField, NSTextFieldDelegate {
        var commit: (Float) -> Void = { _ in }
        var format = NumberFormat.signed
        private var value: Float = 0
        private var isTyping = false

        init(_ size: Double) {
            super.init(frame: .zero)
            isBordered = false
            drawsBackground = false
            backgroundColor = Look.window
            textColor = Look.secondary
            alignment = .right
            font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
            focusRingType = .none
            lineBreakMode = .byClipping
            cell?.isScrollable = true
            delegate = self
        }

        required init?(coder: NSCoder) { fatalError() }

        func show(_ new: Float) {
            value = new
            if !isTyping, stringValue != format.text(new) { stringValue = format.text(new) }
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            isTyping = true
            drawsBackground = true
            textColor = Look.text
            // after the click that brought it here
            DispatchQueue.main.async { [weak self] in self?.currentEditor()?.selectAll(nil) }
            return true
        }

        private func take() {
            guard let new = format.value(stringValue), format.text(new) != format.text(value) else { return }
            commit(new)
        }

        func controlTextDidEndEditing(_ note: Notification) {
            guard isTyping else { return }
            take()
            isTyping = false
            drawsBackground = false
            textColor = Look.secondary
            show(value)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline):
                leave()
            case #selector(NSResponder.cancelOperation):
                stringValue = format.text(value)
                leave()
            case #selector(NSResponder.moveUp), #selector(NSResponder.moveDown):
                let step = format.step * (NSEvent.modifierFlags.contains(.shift) ? 10 : 1)
                let old = format.value(textView.string) ?? value
                commit(old + (command == #selector(NSResponder.moveUp) ? step : -step))
                DispatchQueue.main.async { [weak self] in
                    guard let self, isTyping else { return }
                    textView.string = format.text(value)
                    textView.selectAll(nil)
                }
            default: return false
            }
            return true
        }

        private func leave() { (window as? Window)?.giveKeysBack() }
    }
}

// MARK: the track

struct TrackHolder: NSViewRepresentable {
    let value: Float, range: ClosedRange<Float>, look: Track.Look, name: String, words: String
    let begin: () -> Void, change: (Float) -> Void, end: () -> Void, hover: () -> Void

    func makeNSView(context: Context) -> Track { Track(range, look) }

    func updateNSView(_ track: Track, context: Context) {
        track.begin = begin
        track.change = change
        track.end = end
        track.hover = hover
        track.isEnabled = context.environment.isEnabled
        if !track.isEnabled { track.cancel() }
        track.setAccessibilityLabel(name)
        track.setAccessibilityValueDescription(words)
        track.value = value
    }
}

/// A line with a knob. Shift moves it in smaller steps.
final class Track: NSView {
    enum Look { case plain, temperature, tint, red, green, blue, fine }

    var begin: () -> Void = {}, change: (Float) -> Void = { _ in }, end: () -> Void = {}, hover: () -> Void = {}
    var isEnabled = true
    var value: Float = 0 { didSet { if value != oldValue { needsDisplay = true } } }
    private let range: ClosedRange<Float>, look: Look
    private var grab = 0.0, last = 0.0, isDragging = false
    private static let radius = 6.5

    init(_ range: ClosedRange<Float>, _ look: Look) {
        self.range = range
        self.look = look
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: places

    /// Kelvin in even steps for the eye: 500 K are a lot at 3000 and little at 10000.
    private var isMired: Bool { look == .temperature }

    private func part(_ value: Float) -> Double {
        let low = Double(range.lowerBound), high = Double(range.upperBound), v = Double(value)
        if look == .fine { // the way back from below
            let half = v / high / 0.8 / 2, root = (half * half + pow(0.25 / 3, 3)).squareRoot()
            return 0.5 + (cbrt(half + root) + cbrt(half - root)) / 2
        }
        return isMired ? (1 / low - 1 / v) / (1 / low - 1 / high) : (v - low) / (high - low)
    }

    private func value(_ part: Double) -> Float {
        let low = Double(range.lowerBound), high = Double(range.upperBound), part = min(max(part, 0), 1)
        if isMired {
            let kelvin = 1 / (1 / low - part * (1 / low - 1 / high)), step = kelvin < 4000 ? 10.0 : kelvin < 10000 ? 50 : 100
            return Float((kelvin / step).rounded() * step)
        }
        if look == .fine { // a horizon is mostly off by less than a degree: slow in the middle
            let t = 2 * part - 1
            return Float((high * (0.2 * t + 0.8 * t * t * t) * 10).rounded() / 10)
        }
        let v = low + part * (high - low), step = high - low <= 10 ? 0.01 : 1
        return Float((v / step).rounded() * step)
    }

    private var length: Double { max(bounds.width - 2 * Self.radius, 1) }
    private func x(_ value: Float) -> Double { Self.radius + part(value) * length }
    /// For the self-test, in the window.
    func place(of value: Float) -> NSPoint { convert(NSPoint(x: x(value), y: bounds.midY), to: nil) }

    // MARK: drawing

    override func draw(_ dirty: NSRect) {
        let line = NSRect(x: 0, y: bounds.midY - 1.5, width: bounds.width, height: 3)
        let shape = NSBezierPath(roundedRect: line, xRadius: 1.5, yRadius: 1.5)
        if let gradient = Self.gradients[look] {
            gradient.draw(in: shape, angle: 0)
        } else {
            Timor.Look.color(0x4c4c4c).setFill()
            shape.fill()
            // from the middle, or from the left if there is none
            let from = range.contains(0) && range.lowerBound < 0 ? x(0) : Self.radius, to = x(value)
            Timor.Look.color(0x9a9a9a).setFill()
            NSRect(x: min(from, to), y: line.minY, width: abs(to - from), height: 3).fill()
            if range.lowerBound < 0 { NSRect(x: from - 0.5, y: bounds.midY - 4, width: 1, height: 8).fill() }
        }
        let knob = NSBezierPath(ovalIn: NSRect(x: x(value) - Self.radius, y: bounds.midY - Self.radius, width: 2 * Self.radius, height: 2 * Self.radius))
        Timor.Look.text.setFill()
        knob.fill()
        Timor.Look.window.setStroke()
        knob.lineWidth = 1.5
        knob.stroke()
    }

    /// Only where a direction means a color.
    private static let gradients: [Look: NSGradient] = {
        func make(_ colors: [Int]) -> NSGradient { NSGradient(colors: colors.map(Timor.Look.color))! }
        return [.temperature: make([0x4a78c8, 0x8a8a8a, 0xd0a040]), .tint: make([0x4c9c50, 0x8a8a8a, 0xb450a8]),
                .red: make([0x3a3a3a, 0xc85048]), .green: make([0x3a3a3a, 0x58a858]), .blue: make([0x3a3a3a, 0x5878d8])]
    }()

    // MARK: mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { if isEnabled { hover() } }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        (window as? Window)?.giveKeysBack()
        let at = convert(event.locationInWindow, from: nil).x, knob = x(value)
        begin()
        isDragging = true
        grab = abs(at - knob) <= Self.radius + 2 ? at - knob : 0
        last = at
        if grab == 0, at != knob { move(to: at) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let at = convert(event.locationInWindow, from: nil).x
        if event.modifierFlags.contains(.shift) {
            // the knob falls behind the mouse, which then holds it from there
            grab += (at - last) * 0.8
        }
        last = at
        move(to: at - grab)
    }

    /// Another photo has come: the rest of the drag is not for that one.
    func cancel() { isDragging = false }

    private func move(to x: Double) {
        let new = value((x - Self.radius) / length)
        guard new != value else { return }
        value = new
        change(new)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        end()
    }

    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        if new == nil, isDragging { isDragging = false; end() }
    }

    // MARK: accessibility

    override func accessibilityValue() -> Any? { NSNumber(value: value) }
    override func accessibilityMinValue() -> Any? { NSNumber(value: range.lowerBound) }
    override func accessibilityMaxValue() -> Any? { NSNumber(value: range.upperBound) }
    private func stepBy(_ part: Double) -> Bool {
        guard isEnabled else { return false }
        begin()
        move(to: x(value) + part * length)
        end()
        return true
    }
    override func accessibilityPerformIncrement() -> Bool { stepBy(0.05) }
    override func accessibilityPerformDecrement() -> Bool { stepBy(-0.05) }
}

// MARK: a color wheel

struct WheelView: View {
    @ObservedObject var editor: Editor
    let wheel: Wheel

    var body: some View {
        VStack(spacing: 3) {
            Text(wheel.rawValue).font(.system(size: 12, weight: .medium))
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { editor.reset([wheel.hue, wheel.strength, wheel.brightness]) }
                .help("Drag inside the circle to give the \(description) a color. Double-click the name to reset it.")
            DiscHolder(hue: editor.adjust[wheel.hue], strength: editor.adjust[wheel.strength], name: wheel.rawValue,
                       begin: { editor.begin() },
                       change: { editor.set([(wheel.strength, $1), (wheel.hue, $0)]) }, end: { editor.end() },
                       hover: { editor.focus(wheel.strength) })
                .frame(width: 108, height: 108)
            HStack(spacing: 2) {
                Text("Hue").foregroundStyle(Color.secondaryText)
                NumberField(value: editor.adjust[wheel.hue], format: .degrees, name: "\(wheel.rawValue): hue", isSmall: true) { hue in
                    editor.set(wheel.hue, to: (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360))
                }
                .frame(width: 32, height: 16)
                Spacer(minLength: 2)
                Text("Strength").foregroundStyle(Color.secondaryText)
                NumberField(value: editor.adjust[wheel.strength], format: .plain, name: "\(wheel.rawValue): strength", isSmall: true) {
                    editor.set(wheel.strength, to: $0)
                }
                .frame(width: 26, height: 16)
            }
            .font(.system(size: 11))
            ControlSlider(editor: editor, name: "Brightness", control: wheel.brightness, isSmall: true, spoken: "\(wheel.rawValue): brightness")
        }
        .disabled(editor.opened == nil).opacity(editor.opened == nil ? 0.45 : 1)
    }

    private var description: String {
        switch wheel {
        case .shadows: "dark parts"
        case .mids: "tones in the middle"
        case .highs: "bright parts"
        case .overall: "whole photo"
        }
    }
}

struct DiscHolder: NSViewRepresentable {
    let hue: Float, strength: Float, name: String
    let begin: () -> Void, change: (_ hue: Float, _ strength: Float) -> Void, end: () -> Void, hover: () -> Void

    func makeNSView(context: Context) -> Disc { Disc() }

    func updateNSView(_ disc: Disc, context: Context) {
        disc.begin = begin
        disc.change = change
        disc.end = end
        disc.hover = hover
        disc.isEnabled = context.environment.isEnabled
        if !disc.isEnabled { disc.cancel() }
        disc.setAccessibilityLabel("\(name): color")
        disc.show(hue, strength)
    }
}

/// All hues around, stronger towards the edge.
final class Disc: NSView {
    var begin: () -> Void = {}, change: (Float, Float) -> Void = { _, _ in }, end: () -> Void = {}, hover: () -> Void = {}
    var isEnabled = true
    private var hue: Float = 0, strength: Float = 0
    private var grab = CGSize.zero, last = NSPoint.zero, isDragging = false
    private static let edge = 6.0 // room for the knob

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.colorWell)
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let picture: CGImage? = {
        let size = 216, radius = Double(size) / 2
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data?.bindMemory(to: UInt8.self, capacity: size * size * 4) else { return nil }
        var rgb: [Float] = [0, 0, 0]
        for y in 0..<size {
            for x in 0..<size {
                let dx = Double(x) + 0.5 - radius, dy = radius - Double(y) - 0.5, r = (dx * dx + dy * dy).squareRoot()
                let cover = min(max(radius - r, 0), 1)
                tt_wheel_color(Float((atan2(dy, dx) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)), Float(min(r / radius, 1) * 100), &rgb)
                for c in 0..<3 { data[4 * (y * size + x) + c] = UInt8(min(max(Double(rgb[c]), 0), 1) * 255 * cover) }
                data[4 * (y * size + x) + 3] = UInt8(255 * cover)
            }
        }
        return context.makeImage()
    }()

    func show(_ hue: Float, _ strength: Float) {
        guard hue != self.hue || strength != self.strength else { return }
        (self.hue, self.strength) = (hue, strength)
        needsDisplay = true
    }

    private var middle: NSPoint { NSPoint(x: bounds.midX, y: bounds.midY) }
    private var radius: Double { min(bounds.width, bounds.height) / 2 - Self.edge }
    private func point(_ hue: Float, _ strength: Float) -> NSPoint {
        let angle = Double(hue) * .pi / 180, r = Double(strength) / 100 * radius
        return NSPoint(x: middle.x + cos(angle) * r, y: middle.y + sin(angle) * r)
    }
    /// For the self-test, in the window.
    func place(_ hue: Float, _ strength: Float) -> NSPoint { convert(point(hue, strength), to: nil) }

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let box = NSRect(x: middle.x - radius, y: middle.y - radius, width: 2 * radius, height: 2 * radius)
        context.setAlpha(0.75) // the photo is what should catch the eye
        Self.picture.map { context.draw($0, in: box) }
        context.setAlpha(1)
        Look.window.withAlphaComponent(0.6).setFill()
        NSRect(x: middle.x - 4, y: middle.y - 0.5, width: 8, height: 1).fill()
        NSRect(x: middle.x - 0.5, y: middle.y - 4, width: 1, height: 8).fill()
        let at = point(hue, strength)
        let knob = NSBezierPath(ovalIn: NSRect(x: at.x - 5, y: at.y - 5, width: 10, height: 10))
        Look.text.setFill()
        knob.fill()
        Look.window.setStroke()
        knob.lineWidth = 1.5
        knob.stroke()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { if isEnabled { hover() } }

    override func mouseDown(with event: NSEvent) {
        let at = convert(event.locationInWindow, from: nil)
        guard isEnabled, hypot(at.x - middle.x, at.y - middle.y) <= radius + Self.edge else { return }
        (window as? Window)?.giveKeysBack()
        let knob = point(hue, strength)
        begin()
        isDragging = true
        last = at
        grab = hypot(at.x - knob.x, at.y - knob.y) <= 8 ? CGSize(width: at.x - knob.x, height: at.y - knob.y) : .zero
        if grab == .zero, at != knob { move(to: at) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let at = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.shift) {
            grab.width += (at.x - last.x) * 0.8
            grab.height += (at.y - last.y) * 0.8
        }
        last = at
        move(to: NSPoint(x: at.x - grab.width, y: at.y - grab.height))
    }

    /// Another photo has come: the rest of the drag is not for that one.
    func cancel() { isDragging = false }

    private func move(to at: NSPoint) {
        let dx = at.x - middle.x, dy = at.y - middle.y, new = Float((min(hypot(dx, dy) / radius, 1) * 100).rounded())
        let angle = new == 0 ? hue : Float((atan2(dy, dx) * 180 / .pi + 360).rounded().truncatingRemainder(dividingBy: 360))
        guard new != strength || angle != hue else { return }
        show(angle, new)
        change(angle, new)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        end()
    }

    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        if new == nil, isDragging { isDragging = false; end() }
    }

    override func accessibilityValue() -> Any? { "hue \(Int(hue)) degrees, strength \(Int(strength))" }
}
