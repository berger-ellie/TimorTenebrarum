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

/// The areas of the open photo in the Edit tab: which one is chosen, and what the mouse
/// does in the photo.
@MainActor
final class Areas: ObservableObject {
    enum Task: Equatable {
        /// The chosen mask has its handles on the photo.
        case handles
        /// The next click or drag makes a mask: in this area, or in a new one.
        case make(Mask.Kind, Mask.Use, Int32?)
        case paint
        /// Clicks add to the chosen object, or take away from it.
        case click
    }

    struct Brush: Equatable {
        var size: Float = 45, softness: Float = 60, strength: Float = 100, erases = false
        /// From a hair to a third of the photo.
        var radius: Float { 0.0015 * pow(200, size / 100) }
    }

    /// The area whose settings show, and which of its masks is worked on.
    @Published private(set) var selected: Int32?
    @Published private(set) var mask = 0
    @Published private(set) var task = Task.handles
    @Published var brush = Brush() { didSet { tools?.draw() } }
    /// Of the shape that is being made.
    @Published private(set) var corners: [SIMD2<Float>] = []
    /// The clicks that the engine looks for an object with; none: it looks at the photo already.
    @Published private(set) var asked: [Mask.Click]?
    /// It takes a while.
    @Published private var isLooking = false
    /// Why the last click has selected nothing.
    @Published private var missed: String?
    /// There is a model for objects.
    @Published private(set) var canFindObjects = false
    /// Small pictures of the masks.
    @Published private(set) var previews: [Int32: CGImage] = [:]
    /// What the user wants. Without that the mask shows until something is adjusted.
    @Published private var wantsMask: Bool?

    unowned let editor: Editor
    private let engine: Engine
    private(set) var tools: MaskTools?
    private var isVisible = false
    /// A slider or a handle that changes where the area is, is being dragged.
    private var isShaping = false
    /// The area whose mask the engine tells about.
    private var shown: Int32?

    init(editor: Editor, engine: Engine) {
        self.editor = editor
        self.engine = engine
        tools = editor.view.map { MaskTools(self, $0) }
        engine.onPlaces = { [weak self] places in
            guard let self, places.photo == self.editor.photo?.id else { return }
            tools?.places = places
            self.editor.retouching.tools?.places = places
        }
        engine.onMask = { [weak self] in self?.told($0) }
        engine.onObject = { [weak self] in self?.found($0) }
    }

    // MARK: which one

    var list: [Area] { editor.edits.areas }
    var area: Area? { selected.flatMap { id in list.first { $0.id == id } } }
    var chosenMask: Mask? { area.flatMap { $0.masks.indices.contains(mask) ? $0.masks[mask] : nil } }

    /// Whether the Edit tab shows. It remembers the area for when it does again.
    func setVisible(_ visible: Bool) {
        isVisible = visible
        toolChanged()
        engine.watchMasks(visible)
        editor.aim(at: visible ? selected : nil)
        maskChanged()
    }

    /// The mouse is for the areas or for retouching.
    func toolChanged() {
        guard isVisible else { editor.view?.tool = nil; return }
        if editor.retouching.isOpen { editor.view?.tool = editor.retouching.tools } else { editor.view?.tool = tools }
    }

    /// Another photo is open, or none.
    func photoChanged() {
        stop()
        choose(nil)
        previews = [:]
        shown = nil // the engine has forgotten it, too
        canFindObjects = engine.canFindObjects
        tools?.picture = nil
        editor.retouching.photoChanged()
        if tools?.places?.photo != editor.photo?.id {
            tools?.places = nil
            editor.retouching.tools?.places = nil
        }
        maskChanged()
    }

    func select(_ id: Int32?) {
        stop()
        choose(id)
    }

    /// Without an end to what is being dragged.
    private func choose(_ id: Int32?, mask k: Int = 0) {
        if id != nil { editor.retouching.close() }
        if selected != id {
            selected = id
            wantsMask = nil
        }
        mask = k
        if isVisible { editor.aim(at: id) }
        maskChanged()
    }

    func select(mask k: Int) {
        if k != mask { stop() }
        mask = k
        tools?.draw()
    }

    /// The areas have changed, also by an undo.
    func changed(from old: [Area]) {
        if let selected, !list.contains(where: { $0.id == selected }) { choose(nil) }
        for area in old where !list.contains(where: { $0.id == area.id }) { previews[area.id] = nil }
        if let area, mask >= area.masks.count { mask = max(area.masks.count - 1, 0) }
        if (task == .paint && chosenMask?.kind != .brush) || (task == .click && chosenMask?.kind != .object) { stop() }
        maskChanged()
    }

    /// After an undo: the one that it was about.
    func show(whatChangedFrom old: [Area]) {
        if task == .click { (asked, isLooking) = (nil, false) } // what was undone does not come back with the answer
        guard let new = list.first(where: { area in !old.contains(area) }) else { return }
        if new.id != selected { stop() }
        choose(new.id, mask: selected == new.id ? min(mask, max(new.masks.count - 1, 0)) : 0)
    }

    // MARK: its mask on the photo

    var showsMask: Bool {
        guard isVisible, editor.opened != nil, !editor.showsOriginal, let area, !area.masks.isEmpty else { return false }
        if case .make(_, _, let to) = task { return to != nil }
        if task == .click { return wantsMask ?? true }
        return isShaping || (wantsMask ?? changes(of: area).isEmpty)
    }

    func toggleMask() {
        guard area != nil else { return }
        wantsMask = !showsMask
        maskChanged()
    }

    /// What shows on top of the photo may be something else now.
    func maskChanged() {
        let new = showsMask ? selected : nil
        if new != shown {
            shown = new
            tools?.picture = nil
            engine.showMask(of: new)
        }
        tools?.draw()
        editor.retouching.tools?.draw()
    }

    private func told(_ news: MaskPicture) {
        guard news.photo == editor.photo?.id else { return }
        if news.isSmall { previews[news.area] = news.image } else if news.area == shown { tools?.picture = news.image }
    }

    // MARK: changes

    /// While something of the chosen area is dragged. shaping: it changes where the area is.
    func drag(shaping: Bool = false, _ work: (inout Area) -> Void) {
        guard let selected else { return }
        if shaping { isShaping = true }
        editor.set(areas: { list in
            if let k = list.firstIndex(where: { $0.id == selected }) { work(&list[k]) }
        })
        if shaping { maskChanged() }
    }

    func dragMask(_ work: (inout Mask) -> Void) {
        let k = mask
        drag(shaping: true) { if $0.masks.indices.contains(k) { work(&$0.masks[k]) } }
    }

    /// The mouse is over a slider for that.
    func focusMask() { if let selected { engine.focus(selected, nil) } }

    func dragEnded() {
        guard isShaping else { return }
        isShaping = false
        maskChanged()
    }

    /// Something that happens in one go.
    func change(_ id: Int32, _ work: (inout Area) -> Void) {
        editor.changeEdits { edits in
            if let k = edits.areas.firstIndex(where: { $0.id == id }) { work(&edits.areas[k]) }
        }
    }

    func rename(_ id: Int32, to name: String) {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        if !name.isEmpty { change(id) { $0.name = name } }
    }

    func remove(_ id: Int32) {
        stop()
        editor.changeEdits { $0.areas.removeAll { $0.id == id } }
    }

    /// A copy with the same mask and adjustments.
    func duplicate(_ id: Int32) {
        stop()
        guard let new = freeID, var copy = list.first(where: { $0.id == id }) else { return }
        copy.id = new
        copy.name = freeName(copy.name)
        editor.changeEdits { $0.areas = Self.ordered($0.areas + [copy]) }
        choose(new)
    }

    func removeMask(_ k: Int) {
        guard let selected, let area, area.masks.count > 1 else { return }
        stop()
        change(selected) {
            $0.masks.remove(at: k)
            $0.masks[0].use = .add
        }
        mask = min(mask, area.masks.count - 2)
        tools?.draw()
    }

    // MARK: making masks

    var kinds: [Mask.Kind] { (canFindObjects ? [.object] : []) + [.brush, .linear, .radial, .shape, .color, .brightness] }

    private var freeID: Int32? {
        let used = Set(list.map(\.id)), next = (used.max() ?? 0) + 1
        return next <= Int32(Area.most) ? next : (1...Int32(Area.most)).first { !used.contains($0) }
    }
    var hasRoom: Bool { freeID != nil }
    private static func ordered(_ list: [Area]) -> [Area] { list.sorted { $0.id < $1.id } }

    private func freeName(_ name: String) -> String {
        let used = Set(list.map(\.name))
        // "Sky 2" goes on with "Sky 3"
        let words = name.split(separator: " "), base = words.count > 1 && Int(words.last!) != nil ? words.dropLast().joined(separator: " ") : name
        return used.contains(base) ? (2...).lazy.map { "\(base) \($0)" }.first { !used.contains($0) }! : base
    }

    /// The next mask is of this kind. The same again stops it.
    func make(_ kind: Mask.Kind, _ use: Mask.Use = .add, in area: Int32? = nil) {
        guard editor.opened != nil else { return }
        let new = Task.make(kind, use, area), isAgain = task == new
        stop()
        editor.end()
        if isAgain { return }
        editor.setOriginal(false)
        editor.retouching.close()
        task = new
        switch kind {
        case .brightness: // the bright half, to begin with something
            var mask = Mask(kind: .brightness)
            (mask.values[0], mask.values[1]) = (0.6, 1)
            add(mask)
            editor.end()
        case .color: editor.pick(.areaColor)
        case .object:
            ask([])
            maskChanged()
        default: maskChanged()
        }
    }

    /// What the user has just made, as the first step of a drag or before end().
    func add(_ new: Mask) {
        guard case .make(_, let use, let id) = task else { return }
        var new = new
        task = .handles
        if let id, let place = list.firstIndex(where: { $0.id == id }) {
            let count = list[place].masks.count
            guard count < Area.mostMasks else { return }
            new.use = count == 0 ? .add : use
            choose(id, mask: count)
            drag { $0.masks.append(new) }
        } else if let id = freeID, let start = editor.opened?.start {
            let area = Area(id: id, name: freeName(new.kind.name), feather: new.kind.feather, masks: [new], adjust: start)
            editor.set(areas: { $0 = Self.ordered($0 + [area]) })
            choose(id)
        }
        if new.kind == .brush { task = .paint }
        if new.kind == .object { task = .click }
        maskChanged()
    }

    /// The color that was clicked, for a new mask or the chosen one.
    func found(hue: Float, chroma: Float, lightness: Float) {
        if case .make = task {
            var new = Mask(kind: .color)
            new.values = SIMD8(hue, chroma, lightness, 50, 0, 0, 0, 0)
            add(new)
        } else if chosenMask?.kind == .color {
            dragMask { ($0.values[0], $0.values[1], $0.values[2]) = (hue, chroma, lightness) }
        }
        editor.end()
    }

    /// Paint on, or not any more.
    func paint() {
        let isPainting = task == .paint
        stop()
        if !isPainting, chosenMask?.kind == .brush { task = .paint }
        tools?.draw()
    }

    /// End what the mouse is for.
    func stop() {
        guard task != .handles else { return }
        task = .handles
        corners = []
        (asked, missed, isLooking) = (nil, nil, false)
        tools?.cancel()
        if editor.picking == .areaColor { editor.stopPicking() }
        maskChanged()
    }

    /// Before an undo. Painting and clicking go on after it, if there is still something to paint or click on.
    func stopHalfDone() {
        if case .make = task { stop() } else { tools?.cancel() }
    }

    // MARK: an object

    /// Click on more of it, or not any more.
    func refine() {
        let isClicking = task == .click
        stop()
        guard !isClicking, chosenMask?.kind == .object else { return }
        task = .click
        ask([])
        maskChanged()
    }

    /// What the clicks of an object are now, with those that have no answer yet.
    var clicks: [Mask.Click] {
        if let asked, !asked.isEmpty { return asked }
        return task == .click ? chosenMask?.clicks ?? [] : []
    }

    /// More clicks, or the two corners of a box, which replaces an older one.
    func click(_ new: [Mask.Click]) {
        let old = clicks
        ask((new.contains { $0.kind == .corner } ? old.filter { $0.kind != .corner } : old) + new)
    }

    private func ask(_ clicks: [Mask.Click]) {
        (asked, missed) = (clicks, nil)
        engine.findObject(clicks)
        tools?.draw()
        // only if it does not answer at once
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            if let self, asked == clicks { isLooking = true }
        }
    }

    private func found(_ object: FoundObject) {
        guard object.photo == editor.photo?.id, asked == object.clicks else { return }
        (asked, isLooking) = (nil, false)
        if object.problem != nil {
            missed = "Objects can’t be selected in this photo."
        } else if object.clicks.isEmpty { // it has looked at the photo
        } else if let name = object.name {
            var new = Mask(kind: .object)
            (new.object, new.clicks) = (name, object.clicks)
            if case .make(.object, _, _) = task {
                editor.begin()
                add(new)
                editor.end()
            } else if task == .click, let selected, chosenMask?.kind == .object {
                let k = mask
                change(selected) { ($0.masks[k].object, $0.masks[k].clicks) = (new.object, new.clicks) }
            }
        } else {
            missed = "There is nothing to select there. Try another place."
        }
        tools?.draw()
    }

    // MARK: a shape

    func addCorner(_ corner: SIMD2<Float>) {
        corners.append(corner)
        tools?.draw()
    }

    /// With no more corners than it needs. detail: what one does not see any more.
    func finishShape(detail: Float) {
        let points = Self.simple(corners, detail)
        guard points.count > 2 else { return }
        var new = Mask(kind: .shape)
        new.corners = points
        corners = []
        editor.begin()
        add(new)
        editor.end()
    }

    /// Leaves out what is closer than this to the line without it.
    static func simple(_ points: [SIMD2<Float>], _ detail: Float) -> [SIMD2<Float>] {
        guard points.count > 2, let first = points.first, let last = points.last else { return points }
        let along = last - first, length = max((along * along).sum(), 1e-12)
        var most: Float = 0, at = 0
        for k in 1..<points.count - 1 {
            let part = min(max(((points[k] - first) * along).sum() / length, 0), 1), off = points[k] - first - along * part
            let distance = (off * off).sum().squareRoot()
            if distance > most { (most, at) = (distance, k) }
        }
        if most <= detail { return [first, last] }
        return simple(Array(points[...at]), detail).dropLast() + simple(Array(points[at...]), detail)
    }

    // MARK: words and keys

    /// What to do in the photo now, and what the button next to that says.
    var hint: (words: String, button: String)? {
        switch task {
        case .handles, .make(.color, _, _), .make(.brightness, _, _): nil
        case .make(.object, _, _):
            (missed ?? (isLooking ? "Looking at the photo…" : "Click something to select it, or drag a box around it."), "Cancel")
        case .click:
            (missed ?? (isLooking ? "Looking at the photo…" : "Click what else belongs to it. Hold Option to click what does not."), "Done")
        case .make(.linear, _, _): ("Drag from where everything should be selected to where nothing should be.", "Cancel")
        case .make(.radial, _, _): ("Drag from the middle outwards.", "Cancel")
        case .make(.shape, _, _):
            corners.count > 2 ? ("Click the first corner to finish.", "Finish shape")
                : ("Click the corners one after the other, or draw around the area.", "Cancel")
        case .make(.brush, _, _), .paint:
            (brush.erases ? "Paint over what should not be selected." : "Paint over the area. Hold Option to erase.", "Stop painting")
        }
    }

    func hintButton() { if corners.count > 2 { tools?.finishShape() } else { stop() } }

    func keyDown(_ event: NSEvent) -> Bool {
        if editor.retouching.isOpen { return editor.retouching.keyDown(event) }
        switch (event.specialKey, event.charactersIgnoringModifiers?.lowercased()) {
        case (.delete, _), (.deleteForward, _):
            guard !event.isARepeat else { return true }
            if !corners.isEmpty {
                corners.removeLast()
                tools?.draw()
            } else if task == .handles, !editor.removeSelectedPoint(), let selected {
                remove(selected)
            }
        case (.carriageReturn, _), (.enter, _):
            guard corners.count > 2 else { return false }
            tools?.finishShape()
        case (_, "\u{1b}"):
            guard editor.picking == nil else { return false }
            if task != .handles { stop() } else if selected != nil { select(nil) } else { return false }
        case (_, "m"): if !event.isARepeat { toggleMask() }
        case (_, "["): brush.size = max(brush.size - 5, 0)
        case (_, "]"): brush.size = min(brush.size + 5, 100)
        default: return false
        }
        return true
    }

    /// What has been adjusted in an area, in short words and in the order of the panels.
    func changes(of area: Area) -> [String] {
        guard let start = editor.opened?.start else { return [] }
        let new = area.adjust
        var words: [String] = []
        func isOn(_ panel: Editor.Panel) -> Bool { new[panel.power] != 0 }
        func add(_ controls: [(tt_control, String)]) {
            for (control, name) in controls where new[control] != start[control] {
                var number = ControlSlider.format(control).text(new[control]).replacingOccurrences(of: " stops", with: "")
                if number.contains(".") { while let last = number.last, last == "0" || last == "." { number.removeLast(); if last == "." { break } } }
                words.append("\(name) \(number)")
            }
        }
        if isOn(.whiteBalance), new[TT_WHITE_CHOSEN] != 0 {
            let light = editor.photoLight
            if new[TT_TEMPERATURE] != light.temperature { words.append(new[TT_TEMPERATURE] > light.temperature ? "Warmer" : "Cooler") }
            if new[TT_TINT] != light.tint { words.append(new[TT_TINT] > light.tint ? "More magenta" : "Greener") }
        }
        if isOn(.light) {
            add([(TT_EXPOSURE, "Exposure"), (TT_CONTRAST, "Contrast"), (TT_HIGHLIGHTS, "Highlights"), (TT_SHADOWS, "Shadows"),
                 (TT_WHITES, "Whites"), (TT_BLACKS, "Blacks")])
            if Editor.Panel.steps.contains(where: { new[$0] != start[$0] }) { words.append("Brightness steps") }
        }
        if isOn(.presence) { add([(TT_TEXTURE, "Texture"), (TT_CLARITY, "Clarity"), (TT_DEHAZE, "Dehaze")]) }
        if isOn(.toneCurves) { words += Curve.tones.filter { new[$0.raw] != start[$0.raw] }.map { "\($0.rawValue) curve" } }
        if isOn(.color) {
            words += Wheel.allCases.filter { new[$0.strength] != start[$0.strength] || new[$0.brightness] != start[$0.brightness] }
                .map { "\($0.rawValue) wheel" }
            add([(TT_VIBRANCE, "Vibrance"), (TT_SATURATION, "Saturation")])
        }
        if isOn(.colorCurves) { words += Curve.colors.filter { new[$0.raw] != start[$0.raw] }.map(\.rawValue) }
        if isOn(.finish) { add([(TT_NOISE, "Noise reduction"), (TT_SHARPNESS, "Sharpening")]) }
        return words
    }
}

extension Mask.Kind {
    var name: String {
        switch self {
        case .object: "Object"
        case .brush: "Brush"
        case .linear: "Linear gradient"
        case .radial: "Radial gradient"
        case .shape: "Shape"
        case .color: "Color range"
        case .brightness: "Brightness range"
        }
    }

    /// How soft the edge of a new area is.
    var feather: Float {
        switch self {
        case .radial, .color, .brightness: 50
        case .shape: 10
        case .object, .brush, .linear: 0
        }
    }
}

extension Mask.Use {
    var name: String {
        switch self {
        case .add: "Add"
        case .subtract: "Subtract"
        case .intersect: "Intersect"
        }
    }
}
