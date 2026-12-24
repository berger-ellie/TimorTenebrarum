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

/// The photo that is open in the Adjust tab: its picture, what the user has set,
/// and the steps to undo.
@MainActor
final class Editor: ObservableObject {
    enum Panel: String, CaseIterable, Codable {
        case whiteBalance = "White balance", light = "Light", color = "Color"
    }

    private let engine: Engine
    let view: PhotoView?
    let scopes: Scopes
    let headroom = Headroom()

    /// The photo to show, and once the engine has it open, its details.
    @Published private(set) var photo: Photo?
    @Published private(set) var opened: OpenPhoto?
    @Published private(set) var adjust = Editor.nothing
    @Published private(set) var problem: String?
    /// Something to tell about the last action, until the next one.
    @Published private(set) var notice: String?
    @Published private(set) var showsOriginal = false
    @Published private(set) var isPicking = false
    @Published private(set) var isFit = true
    /// How much brighter than white the screen can go, 1 if it can't.
    @Published private(set) var brightest = 1.0
    @Published var openPanels: Set<Panel> = Set(Panel.allCases) { didSet { if openPanels != oldValue { onSettings() } } }
    @Published var showsRanges = false
    @Published var showsStrip = true { didSet { if showsStrip != oldValue { onSettings() } } }

    var onSettings: () -> Void = {}
    /// One step to undo.
    var onStep: (_ photo: Int32, _ before: Adjust, _ after: Adjust) -> Void = { _, _, _ in }
    /// The keys belong to the photo again.
    var onTouched: () -> Void = {}
    var onChange: ((UInt64) -> Void)? // for the measurements
    var onOpened: () -> Void = {}

    private(set) var lastChange: UInt64 = 0          // pictures say which one they show
    private var before: Adjust?                      // while a slider is dragged
    private var pending: (photo: Int32, adjust: Adjust)? // for a photo that is not open yet
    private var isVisible = false
    private var closing: DispatchWorkItem?
    private var asksForWhite = false

    init(engine: Engine) {
        self.engine = engine
        view = PhotoView(device: MTLCreateSystemDefaultDevice())
        scopes = Scopes(engine: engine)
        engine.onOpened = { [weak self] in self?.opened($0, $1) }
        engine.onFrame = { [weak self] in self?.show($0) }
        engine.onWhite = { [weak self] in self?.found($1, of: $0) }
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

    // MARK: which photo

    /// Whether the Adjust tab shows. The photo stays open for a little while after
    /// that, because people go back and forth.
    func setVisible(_ visible: Bool, _ photo: Photo?) {
        closing?.cancel()
        closing = nil
        isVisible = visible
        if visible {
            engine.setScopes(scopes.kinds)
            show(photo)
        } else {
            finish()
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
        if !isFit { view?.look(at: nil) }
        guard let new else { return close() }
        view?.setAccessibilityLabel(new.name)
        view?.clear(standIn(new))
        engine.open(new.id)
    }

    /// For the panels while there is no photo.
    private static let nothing: Adjust = {
        var new = Adjust()
        for control in [TT_LIGHT, TT_WHITE_BALANCE, TT_COLOR] { new[control] = 1 }
        new[TT_TONE] = Float(TT_SMOOTH.rawValue)
        new[TT_TEMPERATURE] = 5000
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
        adjust = Self.nothing
        problem = nil
        pending = nil
        view?.clear()
        scopes.clear()
        engine.close()
    }

    private func opened(_ new: OpenPhoto?, _ error: String?) {
        if let new {
            guard new.id == photo?.id else { return } // there is a newer wish
            problem = nil
            opened = new
            adjust = new.adjust
            if let pending, pending.photo == new.id { apply(pending.adjust) }
            pending = nil
            updateHDR()
            look()
            onOpened()
        } else if let error, opened == nil, photo != nil {
            problem = "This photo can’t be opened: \(error)."
            adjust = Self.nothing // not the last photo's numbers
            pending = nil
            scopes.clear()
        }
    }

    // MARK: the picture

    private func show(_ frame: Frame) {
        guard frame.info.photo == photo?.id, let view else { return }
        let isFirst = view.picture == nil
        view.show(frame)
        if frame.info.headroom > 1 || adjust[TT_HDR] != 0 { headroom.pictureShown() }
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
    }

    /// SDR or HDR, for this photo. It only changes the view.
    var isHDR: Bool { adjust[TT_HDR] != 0 }

    private func updateHDR() { if view?.usesHDR != isHDR { view?.usesHDR = isHDR } }

    // MARK: changes

    /// A slider or a wheel is held down. Everything until end() is one step.
    func begin(_ control: tt_control) {
        guard opened != nil, before == nil else { return }
        prepare()
        before = adjust
        engine.dragBegan()
    }

    func set(_ values: [(tt_control, Float)]) {
        guard opened != nil else { return }
        if before == nil, let first = values.first?.0 { begin(first) } // undo in the middle of a drag has ended it
        var new = adjust
        for (control, value) in values {
            let range = Adjust.range(control)
            new[control] = min(max(value, range.lowerBound), range.upperBound)
        }
        if let first = values.first?.0 { turnOn(first, &new) }
        send(new)
    }

    func end() {
        guard let old = before else { return }
        before = nil
        engine.dragEnded()
        remember(old)
    }

    var isDragging: Bool { before != nil }

    /// Something that happens in one go.
    func change(_ work: (inout Adjust) -> Void) {
        guard opened != nil else { return }
        end()
        prepare()
        let old = adjust
        var new = adjust
        work(&new)
        send(new)
        remember(old)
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
    }

    private func prepare() {
        notice = nil
        if showsOriginal { setOriginal(false) } // else one would not see what changes
    }

    private func send(_ new: Adjust) {
        guard new != adjust, let opened else { return }
        adjust = new
        updateHDR()
        lastChange = engine.set(new, of: opened.id)
        onChange?(lastChange)
    }

    private func remember(_ old: Adjust) {
        guard let opened, old != adjust else { return }
        onStep(opened.id, old, adjust)
    }

    /// End everything that is half done.
    private func finish() {
        end()
        isPicking = false
        view?.onPick = nil
        asksForWhite = false
        notice = nil
        setOriginal(false)
        showsOriginal = false
    }

    private func apply(_ new: Adjust) {
        adjust = new
        updateHDR()
        if let opened { lastChange = engine.set(new, of: opened.id) }
    }

    /// Undo and redo: for the open photo at once, for another one when it is open.
    func restore(_ new: Adjust, of id: Int32) {
        end()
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
        guard let start = opened?.start else { return false }
        var new = adjust
        reset(panel, &new, start)
        return new != adjust
    }

    func reset(_ panel: Panel) {
        guard let start = opened?.start else { return }
        change { reset(panel, &$0, start) }
    }

    private func reset(_ panel: Panel, _ new: inout Adjust, _ start: Adjust) {
        // only what shows: color keeps its settings while the photo is black and white
        for control in panel.controls where panel != .color || Self.gray.contains(control) == isGray { new[control] = start[control] }
        new[panel.power] = 1
        if panel == .light { // the one for black and white or the one for color, whichever shows
            new[toneControl] = start[TT_TONE]
            new[contrastControl] = start[TT_CONTRAST]
        }
    }

    func reset(_ controls: [tt_control]) {
        guard let start = opened?.start else { return }
        change {
            for control in controls { $0[control] = start[control == TT_GRAY_CONTRAST ? TT_CONTRAST : control] }
            if controls.contains(TT_TEMPERATURE) || controls.contains(TT_TINT),
               $0[TT_TEMPERATURE] == start[TT_TEMPERATURE], $0[TT_TINT] == start[TT_TINT] { $0[TT_WHITE_CHOSEN] = 0 }
        }
    }

    // MARK: black and white

    private static let gray = [TT_GRAY_RED, TT_GRAY_GREEN, TT_GRAY_BLUE]
    var isGray: Bool { adjust[TT_BLACK_AND_WHITE] != 0 }
    var toneControl: tt_control { isGray ? TT_GRAY_TONE : TT_TONE }
    var contrastControl: tt_control { isGray ? TT_GRAY_CONTRAST : TT_CONTRAST }

    func setGray(_ gray: Bool) {
        change {
            $0[TT_BLACK_AND_WHITE] = gray ? 1 : 0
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
        guard adjust[TT_WHITE_CHOSEN] != 0 else { return "As shot" }
        return Self.lights.first { $0.temperature == adjust[TT_TEMPERATURE] && $0.tint == adjust[TT_TINT] }?.name ?? "Custom"
    }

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
        guard let start = opened?.start else { return }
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
        setPicking(false)
        prepare()
        asksForWhite = true
        engine.findWhite(at: nil)
    }

    func setPicking(_ picks: Bool) {
        guard opened != nil else { return }
        isPicking = picks
        notice = picks ? "Click something in the photo that should be neutral gray or white." : nil
        view?.onPick = picks ? { [weak self] place in
            guard let self else { return }
            asksForWhite = true
            engine.findWhite(at: place)
        } : nil
    }

    private func found(_ white: (temperature: Float, tint: Float)?, of id: Int32) {
        guard asksForWhite, id == opened?.id else { return }
        asksForWhite = false
        if let white {
            setPicking(false)
            setWhite(white.temperature, white.tint)
        } else {
            notice = isPicking ? "This place is too dark, too bright or too colorful to tell. Click another one."
                : "Nothing in this photo tells the color of the light."
        }
    }

    // MARK: speed

    /// The control the mouse is over will probably move next.
    func focus(_ control: tt_control) { if opened != nil { engine.focus(control) } }
}

extension Editor.Panel {
    /// The panel's own switch.
    var power: tt_control {
        switch self {
        case .whiteBalance: TT_WHITE_BALANCE
        case .light: TT_LIGHT
        case .color: TT_COLOR
        }
    }

    /// All that Reset sets back.
    var controls: [tt_control] {
        switch self {
        case .whiteBalance: [TT_WHITE_CHOSEN, TT_TEMPERATURE, TT_TINT]
        case .light: [TT_EXPOSURE, TT_HIGHLIGHTS, TT_SHADOWS, TT_WHITES, TT_BLACKS]
        case .color: Wheel.allCases.flatMap { [$0.hue, $0.strength, $0.brightness] }
            + [TT_VIBRANCE, TT_SATURATION, TT_MIDDLE, TT_SHADOWS_REACH, TT_HIGHS_REACH, TT_GRAY_RED, TT_GRAY_GREEN, TT_GRAY_BLUE]
        }
    }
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
