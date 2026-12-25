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

/// Lies over the photo: the crop with its handles, the lines to straighten by, and the
/// line somebody draws for that. Everything else goes through to the photo.
final class CropView: NSView {
    unowned let editor: Editor
    private let photo: PhotoView

    private let shade = CAShapeLayer(), under = CAShapeLayer(), lines = CAShapeLayer(), border = CAShapeLayer()
    private let handles = CAShapeLayer(), level = CAShapeLayer()

    /// How near to a side the mouse has to be, inside and outside.
    static let reach = 12.0

    init(_ editor: Editor, _ photo: PhotoView) {
        (self.editor, self.photo) = (editor, photo)
        super.init(frame: photo.frame)
        wantsLayer = true
        shade.fillColor = NSColor.black.withAlphaComponent(0.6).cgColor
        shade.fillRule = .evenOdd
        // bright lines with something dark beneath them show on every photo
        for (layer, white, alpha, width) in [(under, 0, 0.3, 2.0), (lines, 1, 0.6, 0.75), (border, 1, 0.9, 1)] as [(CAShapeLayer, CGFloat, CGFloat, CGFloat)] {
            layer.strokeColor = NSColor(white: white, alpha: alpha).cgColor
            layer.fillColor = nil
            layer.lineWidth = width
        }
        handles.fillColor = NSColor.white.cgColor
        handles.shadowOpacity = 0.6
        handles.shadowRadius = 1.5
        handles.shadowOffset = .zero
        level.strokeColor = Look.accent.cgColor
        level.fillColor = nil
        level.lineWidth = 2
        for part in [shade, under, lines, border, handles, level] { layer?.addSublayer(part) }
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { takesMouse ? super.hitTest(point) : nil }

    private var isLeveling: Bool { editor.picking == .level }
    private var takesMouse: Bool { isLeveling || editor.isCropping }

    // MARK: what shows

    /// The crop on screen, or all of the photo if it shows without what is around it.
    private(set) var box: NSRect?
    /// Screen points for one of the photo's pixels.
    private var scale = 1.0

    /// After every picture and every change.
    func refresh() {
        (box, scale) = measure()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let crops = box != nil && photo.shown?.uncropped ?? false && editor.isCropping
        for part in [shade, border, handles] { part.isHidden = !crops }
        let cells = box == nil || editor.showsOriginal ? 0 : editor.isStraightening ? 12 : crops ? 3 : 0
        lines.isHidden = cells == 0
        under.isHidden = cells == 0
        if let box {
            if crops {
                let around = CGMutablePath()
                around.addRect(bounds)
                around.addRect(box)
                shade.path = around
                border.path = CGPath(rect: box.insetBy(dx: -0.5, dy: -0.5), transform: nil)
                handles.path = Self.handles(box)
            }
            if cells > 0 {
                let path = Self.grid(box, cells)
                lines.path = path
                under.path = path
            }
        }
        if !isLeveling { drawn = nil }
        level.isHidden = drawn == nil
        if let drawn {
            let path = CGMutablePath()
            path.addLines(between: [drawn.from, drawn.to])
            for end in [drawn.from, drawn.to] { path.addEllipse(in: NSRect(x: end.x - 4, y: end.y - 4, width: 8, height: 8)) }
            level.path = path
        }
        CATransaction.commit()
        let state = (box, takesMouse, isLeveling)
        if state != cursorsFor {
            cursorsFor = state
            window?.invalidateCursorRects(for: self)
        }
    }

    private func measure() -> (NSRect?, Double) {
        guard let shown = photo.shown, let outline = editor.outline(at: shown.change), let first = photo.point(of: .zero),
              let last = photo.point(of: CGPoint(x: 1, y: 1)), last.x > first.x, last.y > first.y else { return (nil, 1) }
        guard shown.uncropped else { return (NSRect(x: first.x, y: first.y, width: last.x - first.x, height: last.y - first.y), (last.x - first.x) / outline.box.width) }
        let across = (last.x - first.x) / outline.whole.width, down = (last.y - first.y) / outline.whole.height
        return (NSRect(x: first.x + outline.box.minX * across, y: first.y + outline.box.minY * down,
                       width: outline.box.width * across, height: outline.box.height * down), across)
    }

    /// Thirds, or about square cells for straightening.
    private static func grid(_ box: NSRect, _ cells: Int) -> CGPath {
        let path = CGMutablePath(), side = max(box.width, box.height) / Double(cells)
        let across = cells == 3 ? 3 : max(2, Int((box.width / side).rounded())), down = cells == 3 ? 3 : max(2, Int((box.height / side).rounded()))
        for k in 1..<across {
            let x = box.minX + box.width * Double(k) / Double(across)
            path.addLines(between: [CGPoint(x: x, y: box.minY), CGPoint(x: x, y: box.maxY)])
        }
        for k in 1..<down {
            let y = box.minY + box.height * Double(k) / Double(down)
            path.addLines(between: [CGPoint(x: box.minX, y: y), CGPoint(x: box.maxX, y: y)])
        }
        return path
    }

    /// Angles around the corners and bars along the sides, outside of the photo.
    private static func handles(_ box: NSRect) -> CGPath {
        let path = CGMutablePath(), thick = 4.0, long = min(22, box.width / 4, box.height / 4)
        for right in [false, true] {
            let x = right ? box.maxX : box.minX - thick
            for bottom in [false, true] {
                let y = bottom ? box.maxY : box.minY - thick
                path.addRect(CGRect(x: right ? box.maxX - long : box.minX - thick, y: y, width: long + thick, height: thick))
                path.addRect(CGRect(x: x, y: bottom ? box.maxY - long : box.minY, width: thick, height: long))
            }
            path.addRect(CGRect(x: x, y: box.midY - long / 2, width: thick, height: long))
        }
        for y in [box.minY - thick, box.maxY] { path.addRect(CGRect(x: box.midX - long / 2, y: y, width: long, height: thick)) }
        return path
    }

    // MARK: mouse

    /// The sides that are here: two at a corner, none (0) inside, nil outside.
    func handle(at point: NSPoint) -> tt_handles? {
        guard let box, box.insetBy(dx: -Self.reach, dy: -Self.reach).contains(point) else { return nil }
        // in a small crop there has to be a middle to hold
        let inside = (x: min(Self.reach, box.width / 4), y: min(Self.reach, box.height / 4))
        var sides: UInt32 = 0
        if point.x < box.minX + inside.x { sides |= TT_LEFT.rawValue } else if point.x > box.maxX - inside.x { sides |= TT_RIGHT.rawValue }
        if point.y < box.minY + inside.y { sides |= TT_TOP.rawValue } else if point.y > box.maxY - inside.y { sides |= TT_BOTTOM.rawValue }
        return tt_handles(sides)
    }

    private var drag: (handle: tt_handles, at: NSPoint, from: Adjust)?
    private var drawn: (from: NSPoint, to: NSPoint)?
    private var cursorsFor: (box: NSRect?, takes: Bool, levels: Bool) = (nil, false, false)

    override func mouseDown(with event: NSEvent) {
        let at = convert(event.locationInWindow, from: nil)
        editor.onTouched()
        if isLeveling {
            drawn = (at, at)
        } else if let handle = handle(at: at), photo.shown?.uncropped ?? false {
            editor.begin()
            drag = (handle, at, editor.adjust)
            if handle.rawValue == 0 { NSCursor.closedHand.set() }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let at = convert(event.locationInWindow, from: nil)
        if isLeveling, let drawn {
            self.drawn = (drawn.from, at)
            refresh()
        } else if let drag {
            editor.dragCrop(drag.handle, by: CGSize(width: (at.x - drag.at.x) / scale, height: (at.y - drag.at.y) / scale), from: drag.from)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isLeveling, let drawn {
            self.drawn = nil
            if hypot(drawn.to.x - drawn.from.x, drawn.to.y - drawn.from.y) < 20 { editor.level(nil) }
            else if let from = photo.anyPlace(at: drawn.from), let to = photo.anyPlace(at: drawn.to) { editor.level((from, to)) }
            refresh()
        } else if drag != nil {
            drag = nil
            editor.end()
            window?.invalidateCursorRects(for: self)
        }
    }

    override func viewWillMove(toWindow new: NSWindow?) {
        if new == nil, drag != nil { drag = nil; editor.end() }
        super.viewWillMove(toWindow: new)
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        refresh()
    }

    override func resetCursorRects() {
        guard takesMouse else { return }
        if isLeveling { return addCursorRect(bounds, cursor: .crosshair) }
        guard let box, photo.shown?.uncropped ?? false else { return }
        let r = Self.reach, x = min(r, box.width / 4), y = min(r, box.height / 4)
        let columns = [(box.minX - r, box.minX + x), (box.minX + x, box.maxX - x), (box.maxX - x, box.maxX + r)]
        let rows = [(box.minY - r, box.minY + y), (box.minY + y, box.maxY - y), (box.maxY - y, box.maxY + r)]
        let places: [[NSCursor.FrameResizePosition?]] = [[.topLeft, .top, .topRight], [.left, nil, .right], [.bottomLeft, .bottom, .bottomRight]]
        for (row, places) in zip(rows, places) {
            for (column, place) in zip(columns, places) {
                addCursorRect(NSRect(x: column.0, y: row.0, width: column.1 - column.0, height: row.1 - row.0),
                              cursor: place.map { .frameResize(position: $0, directions: .all) } ?? .openHand)
            }
        }
    }
}

struct CropHolder: NSViewRepresentable {
    let view: CropView

    func makeNSView(context: Context) -> CropView { view }
    func updateNSView(_ view: CropView, context: Context) {}
}

// MARK: the panel

struct FramePanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let isReady = editor.opened != nil
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if editor.isCropping {
                    Button("Done") { editor.setCropping(false) }.buttonStyle(MainButton()).help("Return key")
                    Button("Reset crop") { editor.uncrop() }.buttonStyle(SmallButton()).disabled(!editor.isCropped)
                        .help("Back to the whole photo. Straightening and perspective stay.")
                } else {
                    Button("Crop") { editor.setCropping(true) }.buttonStyle(SmallButton()).help("C key")
                }
                Spacer(minLength: 0)
                if let size = editor.outline?.box.size {
                    Text("\(Int(size.width).formatted()) × \(Int(size.height).formatted())").foregroundStyle(Color.secondaryText).monospacedDigit()
                        .lineLimit(1).help("The size of the finished photo in pixels")
                }
            }
            .frame(height: 30)
            if editor.isCropping { note("Drag the corners or sides, or the photo itself. Nothing is lost: what is outside comes back whenever you want it.") }
            HStack {
                Text("Shape")
                Spacer()
                Pick(title: editor.shape.name, items: Editor.Shape.menu.map { shape in shape.map { shape in (shape.name, { editor.use(shape) }) } }).frame(width: 180)
            }
            if case .custom(let width, let height) = editor.shape {
                HStack(spacing: 6) {
                    Text("Width to height")
                    Spacer()
                    number(width, "Width") { editor.use(.custom($0, height)) }
                    Text("to").foregroundStyle(Color.secondaryText)
                    number(height, "Height") { editor.use(.custom(width, $0)) }
                }
            }
            Button("Swap portrait and landscape") { editor.swapCrop() }.buttonStyle(SmallButton())
        }
        .disabled(!isReady).opacity(isReady ? 1 : 0.45)
        ControlSlider(editor: editor, name: "Straighten", control: TT_STRAIGHTEN, look: .fine, help: "To the right the photo turns clockwise.").padding(.top, 4)
        VStack(alignment: .leading, spacing: 8) {
            Button(editor.picking == .level ? "Stop drawing" : "Draw a level line") { editor.pick(.level) }
                .buttonStyle(SmallButton(isOn: editor.picking == .level))
                .help("Along something that should be level or upright, like the horizon or a wall")
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow { turn("Rotate left", TT_TURN_LEFT); turn("Rotate right", TT_TURN_RIGHT) }
                GridRow { turn("Flip horizontally", TT_FLIP_ACROSS); turn("Flip vertically", TT_FLIP_DOWN) }
            }
        }
        .disabled(!isReady).opacity(isReady ? 1 : 0.45)
        Deeper(editor: editor, detail: .perspective, title: "Perspective") {
            Button("Auto") { editor.findUpright() }.buttonStyle(SmallButton()).disabled(!isReady)
                .help("Look for lines in the photo and make them upright and level. This also sets Straighten.")
            ControlSlider(editor: editor, name: "Vertical", control: TT_VERTICAL, help: "For walls that lean together: to the right the top gets wider.",
                          spoken: "Perspective: vertical")
            ControlSlider(editor: editor, name: "Horizontal", control: TT_HORIZONTAL, help: "To the right the left side gets higher.",
                          spoken: "Perspective: horizontal")
        }
        Deeper(editor: editor, detail: .lens, title: "Lens correction") { LensPart(editor: editor) }
    }

    private func turn(_ name: String, _ how: tt_turning) -> some View {
        Button { editor.turn(how) } label: { Text(name).frame(maxWidth: .infinity) }.buttonStyle(SmallButton())
    }

    private func number(_ value: Float, _ name: String, _ take: @escaping (Float) -> Void) -> some View {
        NumberField(value: value, format: .ratio, name: name, commit: take).frame(width: 46, height: 18)
            .padding(.horizontal, 6).frame(height: 26).background(RoundedRectangle(cornerRadius: 5).fill(Color.window))
    }
}

/// Straight lines, even brightness and no colored edges, for the lens the photo was taken with.
struct LensPart: View {
    @ObservedObject var editor: Editor

    var body: some View {
        if let opened = editor.opened {
            let isKnown = opened.lens == TT_LENS_KNOWN || opened.lens == TT_LENS_IN_FILE
            if isKnown || !editor.adjust.lens.isEmpty {
                Choice(values: [(true, "On"), (false, "Off")], selected: editor.adjust[TT_LENS] != 0, width: 60) { editor.set(TT_LENS, to: $0 ? 1 : 0) }
            }
            if isKnown { note(words(opened)) } else { ChosenLens(editor: editor, opened: opened, words: words(opened)).id(opened.id) }
        }
    }

    private func words(_ photo: OpenPhoto) -> String {
        let name = photo.lensName.isEmpty ? "" : "“\(photo.lensName)”"
        return switch photo.lens {
        case TT_LENS_KNOWN: "Lens found: \(name). It straightens bent lines and evens out dark corners and colored edges."
        case TT_LENS_IN_FILE: "\(name.isEmpty ? "The camera" : "Lens found: \(name). The camera") has written into the file what to correct."
        case TT_LENS_UNKNOWN: "No data for this lens was found: \(name). If it is in the list under another name, you can choose it."
        default: "No lens was found, as the file does not say which one it was. You can choose it."
        }
    }
}

/// For a file that does not say what is needed.
private struct ChosenLens: View {
    @ObservedObject var editor: Editor
    let opened: OpenPhoto, words: String
    @State private var search = ""

    var body: some View {
        let id = editor.adjust.lens, lens = editor.lenses?.all.first { $0.id == id }
        Group {
            if id.isEmpty { note(words) } else { chosen(id, lens) }
            HStack(spacing: 6) {
                Button(editor.isChoosingLens ? "Close the list" : id.isEmpty ? "Choose lens" : "Choose another") { editor.isChoosingLens.toggle() }
                    .buttonStyle(SmallButton(isOn: editor.isChoosingLens))
                if !id.isEmpty { Button("No lens") { editor.useLens(nil) }.buttonStyle(SmallButton()).help("Back to no correction") }
            }
            if editor.isChoosingLens { list }
        }
        .onAppear { editor.findLenses() }
        .onChange(of: editor.isChoosingLens) { search = "" }
    }

    @ViewBuilder private func chosen(_ id: String, _ lens: Lens?) -> some View {
        let parts = id.split(separator: "|", maxSplits: 1).map(String.init)
        note("Chosen by you: \(lens.map { "\($0.maker) \($0.name)" } ?? parts.last ?? id)")
        if editor.lenses != nil, lens == nil { note("There is no data for it here, so nothing is corrected.") }
        if let lens, lens.zooms, opened.focalLength <= 0 {
            HStack {
                Text("Focal length")
                Spacer()
                NumberField(value: editor.adjust[TT_LENS_FOCAL], format: .millimeters, name: "Focal length") {
                    editor.set(TT_LENS_FOCAL, to: min(max($0, lens.lengths.lowerBound), lens.lengths.upperBound))
                }
                .frame(width: 70, height: 18).padding(.horizontal, 6).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.window))
            }
            note("The file does not tell it. This lens goes from \(NumberFormat.ratio.text(lens.lengths.lowerBound)) to \(NumberFormat.millimeters.text(lens.lengths.upperBound)).")
        }
        if opened.aperture <= 0 { note("The file does not tell the aperture either, so dark corners stay as they are.") }
    }

    private var list: some View {
        let found = editor.lenses?.all.filter { $0.matches(search) } ?? []
        return VStack(alignment: .leading, spacing: 6) {
            Entry(words: "Search maker or model", text: $search, commit: { if found.count == 1 { use(found[0]) } }, cancel: { editor.isChoosingLens = false })
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if editor.lenses == nil { note("Looking for lenses…").padding(8) }
                    else if found.isEmpty { note("No lens with these words.").padding(8) }
                    let own = found.filter { !$0.needsAdapter }, others = found.filter(\.needsAdapter)
                    if !own.isEmpty { group("For this camera", own) }
                    if !others.isEmpty { group("With an adapter", others) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 240)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.window))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: Look.color(0x4c4c4c))))
        }
    }

    @ViewBuilder private func group(_ title: String, _ lenses: [Lens]) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 8).padding(.top, 8)
        ForEach(lenses.indices, id: \.self) { k in
            let lens = lenses[k]
            if k == 0 || lenses[k - 1].maker != lens.maker {
                Text(lens.maker).font(.system(size: 11)).foregroundStyle(Color.secondaryText).padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 2)
            }
            let isOn = lens.id == editor.adjust.lens
            Button { use(lens) } label: {
                Text(lens.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(isOn ? Color.window : .primaryText)
                    .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                    .background(isOn ? Color.secondaryText : .clear).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("\(lens.maker) \(lens.name)").accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }

    private func use(_ lens: Lens) {
        editor.useLens(lens)
        editor.isChoosingLens = false
    }
}
