/*
    Timor: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import SwiftUI
import TimorBridge

/// Everything that the user has set for a photo.
struct Edits: Equatable {
    var adjust: Adjust
    /// Those for parts of it, in the order they work in, which is that of their ids.
    var areas: [Area] = []
    var retouch = Retouch()
}

/// The photo that is open in the Adjust and Edit tabs: its picture, what the user has
/// set, and the steps to undo. The panels are for the photo, or for one of its areas.
@MainActor
final class Editor: ObservableObject {
    enum Panel: String, CaseIterable, Codable {
        case whiteBalance = "White balance", light = "Light", presence = "Presence", toneCurves = "Tone curves"
        case color = "Color", colorCurves = "Color curves", pointColor = "Point color", finish = "Detail and finish"

        /// The ones an area has.
        static let ofAreas: [Panel] = [.whiteBalance, .light, .presence, .toneCurves, .color, .colorCurves, .finish]
    }

    private let engine: Engine
    let view: PhotoView?
    let scopes: Scopes
    let headroom = Headroom()
    private(set) lazy var areas = Areas(editor: self, engine: engine)
    private(set) lazy var retouching = Retouching(editor: self)

    /// The photo to show, and once the engine has it open, its details.
    @Published private(set) var photo: Photo?
    @Published private(set) var opened: OpenPhoto?
    @Published private(set) var edits = Edits(adjust: Editor.nothing) { didSet { if edits.adjust.lut != oldValue.adjust.lut { checkLUT() } } }
    /// The area that the panels are for, or nil for the photo.
    @Published private(set) var target: Int32?
    @Published private(set) var problem: String?
    /// Something to tell about the last action, until the next one.
    @Published private(set) var notice: String?
    @Published private(set) var showsOriginal = false
    /// What the next click into the photo is for.
    @Published private(set) var picking: Picking?
    enum Picking: Equatable { case white, curve(Curve), color, areaColor }
    @Published private(set) var isFit = true
    /// How much brighter than white the screen can go, 1 if it can't.
    @Published private(set) var brightest = 1.0
    @Published var openPanels: Set<Panel> = Set(Panel.allCases) { didSet { if openPanels != oldValue { onSettings(); watchCurves() } } }
    /// The tabs of the two panels with curves.
    @Published var toneTab = Curve.rgb { didSet { tabChanged() } }
    @Published var colorTab = Curve.hueHue { didSet { tabChanged() } }
    /// The panel whose curve is shown larger.
    @Published var largePanel: Panel?
    /// The point of a curve that can be typed or deleted.
    @Published private(set) var selection: (curve: Curve, point: Int)?
    /// The point color whose sliders show.
    @Published private var chosenColor = 0
    /// The settings one step deeper that are open.
    @Published var openDetails: Set<Detail> = []
    enum Detail { case ranges, noise, sharpness, film, mask }
    /// Why the last file was no LUT, until another one is chosen.
    @Published private(set) var lutProblem: String?
    /// The copy of this photo's LUT is gone.
    @Published private(set) var isLUTMissing = false
    /// The films there is data for, and the papers to print them on.
    private(set) var films: [Stock] = [], papers: [Stock] = []
    @Published var showsStrip = true { didSet { if showsStrip != oldValue { onSettings() } } }

    var onSettings: () -> Void = {}
    /// One step to undo.
    var onStep: (_ photo: Int32, _ before: Edits, _ after: Edits) -> Void = { _, _, _ in }
    /// The keys belong to the photo again.
    var onTouched: () -> Void = {}
    var onChange: ((UInt64) -> Void)? // for the measurements
    var onOpened: () -> Void = {}

    private(set) var lastChange: UInt64 = 0          // pictures say which one they show
    private var before: Edits?                       // while a slider is dragged
    private var pending: (photo: Int32, edits: Edits)? // for a photo that is not open yet
    private var isVisible = false
    /// The Edit tab shows, not Adjust.
    @Published private(set) var isLocal = false
    private var closing: DispatchWorkItem?
    private var asksForWhite = false, asksForColor = false
    /// Where the open photo is on the curves that show.
    private(set) var curvePhotos: [Curve: CurvePhoto] = [:]
    let graphs = NSHashTable<CurveGraph>.weakObjects()
    private var hoveredRange: Int?, shownRange: Int?

    init(engine: Engine) {
        self.engine = engine
        view = PhotoView(device: MTLCreateSystemDefaultDevice())
        scopes = Scopes(engine: engine)
        engine.onOpened = { [weak self] in self?.opened($0, $1) }
        engine.onFrame = { [weak self] in self?.show($0) }
        engine.onWhite = { [weak self] in self?.found($1, of: $0) }
        engine.onCurve = { [weak self] in self?.told($0) }
        engine.onColor = { [weak self] in self?.found(color: $1, of: $0) }
        headroom.onChange = { [weak self] in
            self?.engine.setHeadroom($0)
            self?.look()
        }
        view?.isInteractive = true
        view?.usesHDR = false
        view?.onSize = { [weak self] _, _ in self?.look() }
        view?.onMove = { [weak self] center in
            guard let self else { return }
            if isFit != (center == nil) { isFit = center == nil }
            look()
        }
        view?.onTouched = { [weak self] in self?.onTouched() }
        view?.onHover = { [weak self] place in self?.graphs.allObjects.forEach { $0.mark(place) } }
    }

    func watch(_ window: NSWindow) {
        headroom.watch(window)
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self, weak window] _ in
            MainActor.assumeIsolated { self?.screenChanged(window?.screen) }
        }
        screenChanged(window.screen)
    }

    private func screenChanged(_ screen: NSScreen?) {
        let new = Headroom.now(screen).potential
        if new != brightest { brightest = new }
    }

    // MARK: the photo or an area

    /// What the panels show and change.
    var adjust: Adjust {
        guard let target, var adjust = edits.areas.first(where: { $0.id == target })?.adjust else { return edits.adjust }
        // until it has a white balance of its own, it has the photo's
        if adjust[TT_WHITE_CHOSEN] == 0 { (adjust[TT_TEMPERATURE], adjust[TT_TINT]) = photoLight }
        return adjust
    }

    /// The color of the light that the photo is balanced for.
    var photoLight: (temperature: Float, tint: Float) {
        let photo = edits.adjust, isOwn = photo[TT_WHITE_BALANCE] != 0 && photo[TT_WHITE_CHOSEN] != 0
        let light = isOwn ? photo : opened?.start ?? photo
        return (light[TT_TEMPERATURE], light[TT_TINT])
    }

    /// What Reset goes back to. An area begins with nothing but what the photo has.
    private var start: Adjust? {
        guard var start = opened?.start else { return nil }
        if target != nil { (start[TT_TEMPERATURE], start[TT_TINT]) = photoLight }
        return start
    }

    private func with(_ adjust: Adjust) -> Edits {
        var new = edits
        if let target {
            if let k = new.areas.firstIndex(where: { $0.id == target }) { new.areas[k].adjust = adjust }
        } else {
            new.adjust = adjust
        }
        return new
    }

    /// From now on the panels are for this area.
    func aim(at area: Int32?) {
        guard area != target else { return }
        if isDragging { // an area that is just being made
            stopPicking()
            selection = nil
        } else {
            stop()
        }
        target = area
        watchCurves()
    }

    // MARK: which photo

    /// Whether the Adjust or the Edit tab shows. The photo stays open for a little while
    /// after that, because people go back and forth.
    func setVisible(_ visible: Bool, _ photo: Photo?, areas showsAreas: Bool = false) {
        closing?.cancel()
        closing = nil
        isVisible = visible
        if isLocal != showsAreas {
            finish()
            isLocal = showsAreas
            areas.setVisible(showsAreas)
        }
        if visible {
            engine.setScopes(scopes.kinds)
            show(photo)
            watchCurves()
        } else {
            finish()
            watchCurves()
            let work = DispatchWorkItem { [weak self] in self?.close() }
            closing = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
        }
    }

    func show(_ new: Photo?) {
        guard isVisible, new?.id != photo?.id || new != nil && opened == nil && problem != nil else { return }
        finish()
        photo = new
        opened = nil
        problem = nil
        areas.maskChanged()
        if !isFit { view?.look(at: nil) }
        guard let new else { return close() }
        view?.setAccessibilityLabel(new.name)
        view?.clear(standIn(new))
        engine.open(new.id)
    }

    /// For the panels while there is no photo.
    private static let nothing: Adjust = {
        var new = Adjust()
        for control in Panel.allCases.map(\.power) { new[control] = 1 }
        new[TT_PRESERVE_COLOR] = Float(TT_PRESERVE_BY_BRIGHTEST.rawValue)
        new[TT_TONE] = Float(TT_SMOOTH.rawValue)
        new[TT_TEMPERATURE] = 5000
        for (control, start) in [(TT_NOISE_BRIGHTNESS, 100), (TT_NOISE_COLOR, 100), (TT_SHARP_RADIUS, 2), (TT_SHARP_THRESHOLD, 10),
                                 (TT_LUT_STRENGTH, 100), (TT_GRAIN_SIZE, 50), (TT_VIGNETTE_SIZE, 50), (TT_VIGNETTE_SOFTNESS, 50),
                                 (TT_FILM_GLOW, 100), (TT_FILM_GRAIN, 100)] as [(tt_control, Float)] {
            new[control] = start
        }
        return new
    }()

    /// What to show until the engine has the photo.
    var standIn: (Photo) -> CGImage? = { _ in nil }

    /// Without this the engine keeps the photo's file in memory.
    func close() {
        finish()
        closing?.cancel()
        closing = nil
        photo = nil
        opened = nil
        edits = Edits(adjust: Self.nothing)
        areas.photoChanged()
        problem = nil
        pending = nil
        view?.clear()
        scopes.clear()
        forgetCurves()
        engine.close()
    }

    private func opened(_ new: OpenPhoto?, _ error: String?) {
        if let new {
            guard new.id == photo?.id else { return } // there is a newer wish
            problem = nil
            if films.isEmpty { // the engine knows them since it has started
                let all = engine.stocks
                (films, papers) = (all.filter { !$0.isPaper }, all.filter(\.isPaper))
            }
            opened = new
            edits = Edits(adjust: new.adjust, areas: new.areas, retouch: new.retouch)
            areas.photoChanged()
            if let pending, pending.photo == new.id { apply(pending.edits) }
            pending = nil
            updateHDR()
            watchCurves()
            look()
            onOpened()
        } else if let error, opened == nil, photo != nil {
            problem = "This photo can’t be opened: \(error)."
            edits = Edits(adjust: Self.nothing) // not the last photo's numbers
            areas.photoChanged()
            pending = nil
            scopes.clear()
        }
    }

    // MARK: the picture

    private func show(_ frame: Frame) {
        guard frame.info.photo == photo?.id, let view else { return }
        let isFirst = view.picture == nil
        view.show(frame)
        if frame.info.headroom > 1 || isHDR { headroom.pictureShown() }
        // a photo smaller than the view is not made larger
        if isFirst { look() }
    }

    private var lastLook = (width: 0, height: 0)

    /// Tell the engine what the view shows.
    private func look() {
        guard let view, view.size.width > 0 else { return }
        var (width, height) = view.size
        if let center = view.center { return engine.show(width: width, height: height, zoom: 1, center: center) }
        if let info = view.picture?.info, info.photo == photo?.id, info.full_width > 0 {
            let full = (width: Int(info.full_width), height: Int(info.full_height))
            if full.width < width, full.height < height { (width, height) = full }
        }
        engine.fit(width: width, height: height)
    }

    func toggleZoom() { if opened != nil { view?.toggleZoom() } }
    func fit() { view?.look(at: nil) }

    func setOriginal(_ shows: Bool) {
        guard opened != nil, shows != showsOriginal else { return }
        showsOriginal = shows
        engine.showOriginal(shows)
        areas.maskChanged()
    }

    /// SDR or HDR, for this photo. It only changes the view.
    var isHDR: Bool { edits.adjust[TT_HDR] != 0 }
    func setHDR(_ on: Bool) { changeEdits { $0.adjust[TT_HDR] = on ? 1 : 0 } }

    private func updateHDR() { if view?.usesHDR != isHDR { view?.usesHDR = isHDR } }

    // MARK: changes

    /// A slider, a wheel or a point is held down. Everything until end() is one step.
    func begin() {
        guard opened != nil, before == nil else { return }
        prepare()
        before = edits
        view?.isHurrying = true
        engine.dragBegan()
    }

    func set(_ values: [(tt_control, Float)]) {
        guard opened != nil else { return }
        if before == nil { begin() } // undo in the middle of a drag has ended it
        var new = adjust
        for (control, value) in values {
            let range = Adjust.range(control)
            new[control] = min(max(value, range.lowerBound), range.upperBound)
        }
        if let first = values.first?.0 { turnOn(first, &new) }
        send(new)
    }

    /// The areas themselves, while something of them is dragged.
    func set(areas work: (inout [Area]) -> Void) { drag { work(&$0.areas) } }

    /// The same for what is retouched.
    func set(retouch work: (inout Retouch) -> Void) { drag { work(&$0.retouch) } }

    private func drag(_ work: (inout Edits) -> Void) {
        guard opened != nil else { return }
        if before == nil { begin() }
        var new = edits
        work(&new)
        send(new)
    }

    func end() {
        guard let old = before else { return }
        before = nil
        view?.isHurrying = false
        engine.dragEnded()
        remember(old)
        updateRange()
        areas.dragEnded()
    }

    var isDragging: Bool { before != nil }

    /// Something that happens in one go.
    func changeEdits(_ work: (inout Edits) -> Void) {
        guard opened != nil else { return }
        end()
        prepare()
        let old = edits
        var new = edits
        work(&new)
        send(new)
        remember(old)
    }

    /// The same for what the panels show.
    func change(_ work: (inout Adjust) -> Void) {
        var new = adjust
        work(&new)
        changeEdits { $0 = with(new) }
    }

    func set(_ control: tt_control, to value: Float) {
        change {
            let range = Adjust.range(control)
            $0[control] = min(max(value, range.lowerBound), range.upperBound)
            turnOn(control, &$0)
        }
    }

    /// Changes are only seen if the panel is on, and if white is not the camera's.
    private func turnOn(_ control: tt_control, _ new: inout Adjust) {
        if let panel = Panel.allCases.first(where: { $0.controls.contains(control) }) { new[panel.power] = 1 }
        if control == TT_TEMPERATURE || control == TT_TINT { new[TT_WHITE_CHOSEN] = 1 }
        if control == TT_SOFTNESS { mixLast(&new) }
    }

    /// In black and white the color curves and point color need the colors that are
    /// still there before the gray mix. Photos from before there were any keep their
    /// mix until one of them is changed; without changes both look the same.
    private func mixLast(_ new: inout Adjust) { if target == nil, new[TT_BLACK_AND_WHITE] != 0 { new[TT_GRAY_LAST] = 1 } }

    private func prepare() {
        notice = nil
        if showsOriginal { setOriginal(false) } // else one would not see what changes
    }

    private func send(_ new: Adjust) { if new != adjust { send(with(new)) } }

    private func send(_ new: Edits) {
        guard new != edits, opened != nil else { return }
        let wasGray = isGray, old = edits
        edits = new
        updateHDR()
        if isGray != wasGray { watchCurves() }
        tellEngine(from: old)
        onChange?(lastChange)
    }

    /// Only what is another one now.
    private func tellEngine(from old: Edits) {
        guard let opened else { return }
        if edits.adjust != old.adjust { lastChange = engine.set(edits.adjust, of: opened.id) }
        if edits.areas != old.areas {
            lastChange = engine.set(edits.areas, of: opened.id)
            areas.changed(from: old.areas)
        }
        if edits.retouch != old.retouch {
            lastChange = engine.set(edits.retouch, of: opened.id)
            retouching.changed(from: old.retouch)
        }
    }

    private func remember(_ old: Edits) {
        guard let opened, old != edits else { return }
        onStep(opened.id, old, edits)
    }

    /// The panels are for something else now.
    private func stop() {
        end()
        stopPicking()
        selection = nil
        chosenColor = 0
    }

    /// End everything that is half done.
    private func finish() {
        stop()
        areas.stop()
        hoverRange(nil)
        notice = nil
        lutProblem = nil
        setOriginal(false)
        showsOriginal = false
    }

    private func apply(_ new: Edits) {
        let old = edits
        edits = new
        updateHDR()
        tellEngine(from: old)
        if new.areas != old.areas { areas.show(whatChangedFrom: old.areas) }
        if new.retouch != old.retouch { retouching.open() }
        watchCurves()
    }

    /// Undo and redo: for the open photo at once, for another one when it is open.
    func restore(_ new: Edits, of id: Int32) {
        end()
        areas.stopHalfDone()
        prepare()
        if opened?.id == id { apply(new) } else { pending = (id, new) }
    }

    /// An undo waits for its photo, and the next one has to wait too.
    var isWaiting: Bool { pending != nil }

    // MARK: panels

    func isOn(_ panel: Panel) -> Bool { adjust[panel.power] != 0 }
    func turn(_ panel: Panel, on: Bool) { change { $0[panel.power] = on ? 1 : 0 } }

    /// If the panel has anything to reset.
    func isChanged(_ panel: Panel) -> Bool {
        guard let start else { return false }
        var new = adjust
        reset(panel, &new, start)
        return new != adjust
    }

    func reset(_ panel: Panel) {
        guard let start else { return }
        change { reset(panel, &$0, start) }
    }

    private func reset(_ panel: Panel, _ new: inout Adjust, _ start: Adjust) {
        // only what shows: color keeps its settings while the photo is black and white
        for control in panel.controls where panel != .color || target != nil || Self.gray.contains(control) == isGray { new[control] = start[control] }
        for curve in panel.curves where !isGray || Curve.grays.contains(curve) { new[curve.raw] = start[curve.raw] }
        if panel == .finish { (new.lut, new.film, new.paper) = (start.lut, start.film, start.paper) }
        if panel == .pointColor { for k in 0..<Adjust.mostColors { new[point: k] = start[point: k] } }
        new[panel.power] = 1
        if panel == .light { // the one for black and white or the one for color, whichever shows
            new[toneControl] = start[TT_TONE]
            new[contrastControl] = start[TT_CONTRAST]
        }
    }

    func reset(_ controls: [tt_control]) {
        guard let start else { return }
        change {
            for control in controls { $0[control] = start[control == TT_GRAY_CONTRAST ? TT_CONTRAST : control] }
            if controls.contains(TT_TEMPERATURE) || controls.contains(TT_TINT),
               $0[TT_TEMPERATURE] == start[TT_TEMPERATURE], $0[TT_TINT] == start[TT_TINT] { $0[TT_WHITE_CHOSEN] = 0 }
        }
    }

    // MARK: black and white

    private static let gray = [TT_GRAY_RED, TT_GRAY_GREEN, TT_GRAY_BLUE]
    var isGray: Bool { edits.adjust[TT_BLACK_AND_WHITE] != 0 }
    var toneControl: tt_control { isGray && target == nil ? TT_GRAY_TONE : TT_TONE }
    var contrastControl: tt_control { isGray && target == nil ? TT_GRAY_CONTRAST : TT_CONTRAST }

    func setGray(_ gray: Bool) {
        change {
            $0[TT_BLACK_AND_WHITE] = gray ? 1 : 0
            $0[TT_GRAY_LAST] = gray ? 1 : 0
            $0[TT_COLOR] = 1
            // the first time it begins with what color has; after that it has its own
            if gray, $0[TT_GRAY_TONE] == 0 {
                $0[TT_GRAY_TONE] = $0[TT_TONE]
                $0[TT_GRAY_CONTRAST] = $0[TT_CONTRAST]
            }
        }
    }

    // MARK: white balance

    struct Light {
        let name: String, temperature: Float, tint: Float
    }

    static let lights = [Light(name: "Daylight", temperature: 5500, tint: 10), Light(name: "Shade", temperature: 7500, tint: 10),
                         Light(name: "Cloudy", temperature: 6500, tint: 10), Light(name: "Tungsten", temperature: 2850, tint: 0),
                         Light(name: "Fluorescent", temperature: 3800, tint: 21), Light(name: "Flash", temperature: 5500, tint: 0)]

    /// What the menu says.
    var light: String {
        guard adjust[TT_WHITE_CHOSEN] != 0 else { return usualLight }
        return Self.lights.first { $0.temperature == adjust[TT_TEMPERATURE] && $0.tint == adjust[TT_TINT] }?.name ?? "Custom"
    }

    /// What it is without a white balance of its own.
    var usualLight: String { target == nil ? "As shot" : "As the photo" }

    private func setWhite(_ temperature: Float, _ tint: Float) {
        change {
            $0[TT_WHITE_BALANCE] = 1
            $0[TT_WHITE_CHOSEN] = 1
            $0[TT_TEMPERATURE] = temperature
            $0[TT_TINT] = tint
        }
    }

    func use(_ light: Light) { setWhite(light.temperature, light.tint) }

    func useAsShot() {
        guard let start else { return }
        change {
            $0[TT_WHITE_BALANCE] = 1
            $0[TT_WHITE_CHOSEN] = start[TT_WHITE_CHOSEN]
            $0[TT_TEMPERATURE] = start[TT_TEMPERATURE]
            $0[TT_TINT] = start[TT_TINT]
        }
    }

    func findWhite() {
        guard opened != nil else { return }
        end()
        stopPicking()
        prepare()
        asksForWhite = true
        engine.findWhite(at: nil)
    }

    private func found(_ white: (temperature: Float, tint: Float)?, of id: Int32) {
        guard asksForWhite, id == opened?.id else { return }
        asksForWhite = false
        if let white {
            stopPicking()
            setWhite(white.temperature, white.tint)
        } else {
            notice = picking == .white ? "This place is too dark, too bright or too colorful to tell. Click another one."
                : "Nothing in this photo tells the color of the light."
        }
    }

    // MARK: picking in the photo

    /// The next click into the photo is for this; for the same again it stops.
    func pick(_ what: Picking) {
        guard opened != nil else { return }
        if picking == what { return stopPicking() }
        end()
        stopPicking()
        prepare()
        picking = what
        notice = switch what {
        case .white: "Click something in the photo that should be neutral gray or white."
        case .curve: "Click a place in the photo to get a point for it on the curve."
        case .color: "Click the color in the photo that you want to change."
        case .areaColor: "Click the color in the photo that the area should have."
        }
        view?.onPick = { [weak self] place in self?.picked(place) }
    }

    func stopPicking() {
        if picking != nil { notice = nil }
        let wasForArea = picking == .areaColor
        picking = nil
        view?.onPick = nil
        asksForWhite = false
        asksForColor = false
        if wasForArea { areas.stop() }
    }

    private func picked(_ place: CGPoint) {
        switch picking {
        case .white:
            asksForWhite = true
            engine.findWhite(at: place)
        case .curve(let curve):
            guard let photo = curvePhotos[curve] else { return } // it comes in a moment
            guard let x = photo.place(at: place) else {
                notice = "This place has no color. Click another one."
                return
            }
            stopPicking()
            let y = curve.value(at: x, adjust[curve.raw], softness: adjust[TT_SOFTNESS])
            begin()
            addPoint(Curve.Point(x, y), to: curve, withNeighbors: true)
            end()
        case .color, .areaColor:
            asksForColor = true
            engine.findColor(at: place)
        case nil: break
        }
    }

    // MARK: curves

    /// In black and white only some of them do anything.
    var toneCurve: Curve { isGray ? .rgb : toneTab }
    var colorCurve: Curve { !isGray || Curve.grays.contains(colorTab) ? colorTab : .hueLum }

    private var curvesOnScreen: [Curve] {
        guard isVisible, opened != nil, !isLocal || target != nil else { return [] }
        return (openPanels.contains(.toneCurves) ? [toneCurve] : []) + (openPanels.contains(.colorCurves) ? [colorCurve] : [])
    }

    private func watchCurves() {
        let shown = curvesOnScreen
        if let selection, !shown.contains(selection.curve) { self.selection = nil }
        if case .curve(let curve) = picking, !shown.contains(curve) { stopPicking() }
        engine.watchCurves(of: target)
        engine.watch(shown.map(\.raw))
    }

    private func tabChanged() { watchCurves() }

    private func told(_ news: CurvePhoto) {
        guard news.photo == photo?.id, news.area == target, let curve = Curve(news.curve) else { return }
        curvePhotos[curve] = news
        for graph in graphs.allObjects where graph.curve == curve { graph.photoChanged() }
    }

    private func forgetCurves() {
        curvePhotos = [:]
        graphs.allObjects.forEach { $0.photoChanged() }
    }

    func selectedPoint(of curve: Curve) -> Int? {
        guard let selection, selection.curve == curve, curve.shown(adjust[curve.raw]).indices.contains(selection.point) else { return nil }
        return selection.point
    }

    func selectPoint(_ k: Int?, of curve: Curve) { selection = k.map { (curve, $0) } }

    private func setPoints(_ points: [Curve.Point], of curve: Curve) {
        guard opened != nil else { return }
        if before == nil { begin() }
        var new = adjust
        new[curve.raw] = curve.stored(points)
        new[curve.control] = 1
        if !curve.isDiagonal { mixLast(&new) }
        send(new)
    }

    /// Between begin() and end(). Selects the point, or one that is there already.
    @discardableResult
    func addPoint(_ point: Curve.Point, to curve: Curve, withNeighbors: Bool = false) -> Bool {
        let old = curve.shown(adjust[curve.raw])
        guard let (points, k) = curve.adding(point, to: adjust[curve.raw], withNeighbors: withNeighbors, softness: adjust[TT_SOFTNESS]) else {
            notice = "This curve has \(Adjust.mostPoints) points, which is as many as it can have."
            return false
        }
        if points != old { setPoints(points, of: curve) }
        selection = (curve, k)
        return true
    }

    /// While it is dragged.
    func movePoint(_ k: Int, of curve: Curve, to point: Curve.Point) {
        var points = curve.shown(adjust[curve.raw])
        guard points.indices.contains(k) else { return }
        points[k] = point
        setPoints(points, of: curve)
    }

    /// To numbers that somebody has typed.
    func setPoint(_ k: Int, of curve: Curve, x: Float? = nil, y: Float? = nil) {
        var points = curve.shown(adjust[curve.raw])
        guard points.indices.contains(k) else { return }
        let top = ToneAxis(isHDR: isHDR).top
        if let x {
            let room = curve.room(for: k, in: points, top: top)
            points[k].x = min(max(x, room.lowerBound), room.upperBound)
        }
        if let y { points[k].y = min(max(y, curve.isDiagonal ? 0 : -1), curve.isTone ? top : 1) }
        end()
        begin()
        setPoints(points, of: curve)
        end()
    }

    func removePoint(_ k: Int, of curve: Curve) {
        var points = curve.shown(adjust[curve.raw])
        guard points.indices.contains(k) else { return }
        end()
        if curve.isDiagonal, k == 0 || k == points.count - 1 {
            notice = "The two ends of this curve always stay. They can be moved."
            return
        }
        points.remove(at: k)
        if !curve.isDiagonal, points.allSatisfy({ $0.y == 0 }) { points = [] } // only neighbors that hold nothing any more
        begin()
        setPoints(points, of: curve)
        end()
        selection = nil
    }

    /// The Delete key.
    @discardableResult
    func removeSelectedPoint() -> Bool {
        guard let selection, selectedPoint(of: selection.curve) != nil else { return false }
        removePoint(selection.point, of: selection.curve)
        return true
    }

    func isChanged(_ curve: Curve) -> Bool { start.map { adjust[curve.raw] != $0[curve.raw] } ?? false }
    func reset(_ curve: Curve) {
        guard let start else { return }
        selection = nil
        change { $0[curve.raw] = start[curve.raw] }
    }

    // MARK: point color

    /// The colors that have been picked, in that order.
    var colors: [tt_point] { (0..<Adjust.mostColors).map { adjust[point: $0] }.filter { $0.state != Int32(TT_NO_POINT.rawValue) } }
    var selectedColor: Int? { colors.isEmpty ? nil : min(chosenColor, colors.count - 1) }
    func selectColor(_ k: Int) { chosenColor = k }

    private func found(color: (hue: Float, chroma: Float, lightness: Float)?, of id: Int32) {
        guard asksForColor, id == opened?.id else { return }
        asksForColor = false
        guard let color else {
            notice = "The color of this place can’t be told. Click another one."
            return
        }
        let isForArea = picking == .areaColor
        if isForArea { areas.found(hue: color.hue, chroma: color.chroma, lightness: color.lightness) }
        stopPicking()
        if isForArea { return }
        let k = colors.count
        guard k < Adjust.mostColors else { return }
        change {
            $0[point: k] = tt_point(state: Int32(TT_POINT_ON.rawValue), hue: color.hue, chroma: color.chroma, lightness: color.lightness,
                                    turn: 0, saturation: 0, light: 0, range: 50)
            $0[TT_POINT_COLOR] = 1
            mixLast(&$0)
        }
        chosenColor = k
    }

    /// While a slider is dragged.
    func setColor(_ k: Int, _ value: WritableKeyPath<tt_point, Float>, to number: Float) {
        guard opened != nil else { return }
        if before == nil { begin() }
        var new = adjust
        new[point: k][keyPath: value] = number
        new[TT_POINT_COLOR] = 1
        mixLast(&new)
        send(new)
    }

    func turnColor(_ k: Int, on: Bool) { change { $0[point: k].state = Int32((on ? TT_POINT_ON : TT_POINT_OFF).rawValue) } }

    func removeColor(_ k: Int) {
        hoverRange(nil)
        change {
            for next in k..<Adjust.mostColors { $0[point: next] = next + 1 < Adjust.mostColors ? $0[point: next + 1] : tt_point() }
        }
    }

    /// The mouse is over the Range slider of this color: show what it reaches.
    func hoverRange(_ k: Int?) {
        hoveredRange = k
        updateRange()
    }

    private func updateRange() {
        // the mouse may leave the slider while it holds it
        guard hoveredRange != shownRange, hoveredRange != nil || !isDragging else { return }
        shownRange = hoveredRange
        engine.showRange(of: hoveredRange)
    }

    // MARK: a LUT

    /// A look that is there already, or "" for none.
    func useLUT(_ name: String) {
        lutProblem = nil
        change {
            $0.lut = name
            if !name.isEmpty { $0[TT_FINISH] = 1 }
        }
    }

    /// From a file. The app keeps its own copy, so the file may be moved after that.
    func addLUT(_ file: URL) {
        guard let id = opened?.id else { return }
        lutProblem = nil
        let engine = engine
        Task { [weak self] in
            // a large one takes a moment
            let (name, problem) = await Task.detached { engine.addLUT(file.path) }.value
            guard let self, opened?.id == id else { return }
            if let problem { lutProblem = "“\(file.lastPathComponent)”: \(problem)" } else { useLUT(name) }
            checkLUT()
        }
    }

    var luts: [String] { engine.luts }

    static func title(ofLUT name: String) -> String {
        ((name as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    private func checkLUT() {
        let missing = !edits.adjust.lut.isEmpty && !engine.hasLUT(edits.adjust.lut)
        if missing != isLUTMissing { isLUTMissing = missing }
    }

    // MARK: film

    /// The photo's film. One that there is no data for changes nothing.
    var film: Stock? { films.first { $0.id == adjust.film } }
    /// The film does what else the tone mapping and its contrast do.
    var hasFilmTone: Bool { film != nil && isOn(.finish) }
    /// What it is printed on, if it is.
    var paper: Stock? { papers.first { $0.id == adjust.paper } ?? engine.usualPaper(of: adjust.film) }
    var usualPaper: Stock? { engine.usualPaper(of: adjust.film) }

    /// Tone mapping and Contrast keep their values for when the film is taken out again.
    func useFilm(_ film: Stock?) {
        change {
            $0.film = film?.id ?? ""
            if film != nil { $0[TT_FINISH] = 1 }
        }
    }
    func usePaper(_ paper: Stock?) { change { $0.paper = paper?.id ?? "" } }

    // MARK: speed

    /// The control the mouse is over will probably move next.
    func focus(_ control: tt_control) { focus(.control(control)) }
    func focus(_ part: Engine.Part) {
        guard opened != nil else { return }
        if let target { engine.focus(target, part) } else { engine.focus(part) }
    }
}

extension Editor.Panel {
    /// The panel's own switch.
    var power: tt_control {
        switch self {
        case .whiteBalance: TT_WHITE_BALANCE
        case .light: TT_LIGHT
        case .presence: TT_PRESENCE
        case .toneCurves: TT_TONE_CURVES
        case .color: TT_COLOR
        case .colorCurves: TT_COLOR_CURVES
        case .pointColor: TT_POINT_COLOR
        case .finish: TT_FINISH
        }
    }

    /// All that Reset sets back.
    var controls: [tt_control] {
        switch self {
        case .whiteBalance: [TT_WHITE_CHOSEN, TT_TEMPERATURE, TT_TINT]
        case .light: [TT_EXPOSURE, TT_HIGHLIGHTS, TT_SHADOWS, TT_WHITES, TT_BLACKS]
        case .presence: [TT_TEXTURE, TT_CLARITY, TT_DEHAZE]
        case .toneCurves: [TT_PRESERVE_COLOR]
        case .colorCurves: [TT_SOFTNESS]
        case .pointColor: []
        case .finish: [TT_NOISE, TT_NOISE_BRIGHTNESS, TT_NOISE_COLOR, TT_SHARPNESS, TT_SHARP_RADIUS, TT_SHARP_THRESHOLD, TT_LUT_STRENGTH,
                       TT_GRAIN, TT_GRAIN_SIZE, TT_VIGNETTE, TT_VIGNETTE_SIZE, TT_VIGNETTE_SOFTNESS] + Self.film
        case .color: Wheel.allCases.flatMap { [$0.hue, $0.strength, $0.brightness] }
            + [TT_VIBRANCE, TT_SATURATION, TT_MIDDLE, TT_SHADOWS_REACH, TT_HIGHS_REACH, TT_GRAY_RED, TT_GRAY_GREEN, TT_GRAY_BLUE]
        }
    }

    /// What the chosen film does.
    static let film = [TT_FILM_EXPOSURE, TT_FILM_PUSH, TT_FILM_GLOW, TT_FILM_GRAIN, TT_PRINT_BRIGHTNESS, TT_PRINT_CONTRAST, TT_PRINT_WARMTH, TT_PRINT_TINT]

    var curves: [Curve] { self == .toneCurves ? Curve.tones : self == .colorCurves ? Curve.colors : [] }
}

enum Wheel: String, CaseIterable {
    case shadows = "Shadows", mids = "Mids", highs = "Highs", overall = "Overall"

    private var first: tt_control {
        switch self {
        case .shadows: TT_SHADOWS_HUE
        case .mids: TT_MIDS_HUE
        case .highs: TT_HIGHS_HUE
        case .overall: TT_OVERALL_HUE
        }
    }
    var hue: tt_control { first }
    var strength: tt_control { tt_control(first.rawValue + 1) }
    var brightness: tt_control { tt_control(first.rawValue + 2) }
}
