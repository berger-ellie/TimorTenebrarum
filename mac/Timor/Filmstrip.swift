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

/// One row with the photos that Adjust goes through. Only what is on screen
/// exists as layers.
@MainActor
final class Filmstrip: NSView {
    static let height = 92.0
    private static let gap = 6.0, margin = 10.0, cell = NSSize(width: 108, height: 72)

    private let library: Library
    private var cells: [Int: Cell] = [:] // by place in the row
    private var spare: [Cell] = []
    private var photos: [Int32] = [], places: [Int32: Int] = [:]
    private var lastLeft = 0.0

    private final class Cell: CALayer {
        let picture = CALayer(), words = CATextLayer()
        var id: Int32 = 0

        override init() {
            super.init()
            backgroundColor = Look.sidebar.cgColor
            cornerRadius = 3
            borderColor = Look.accent.cgColor
            masksToBounds = true
            picture.contentsGravity = .resizeAspect
            picture.minificationFilter = .trilinear
            words.fontSize = 10
            words.alignmentMode = .center
            words.isWrapped = true
            words.foregroundColor = Look.secondary.cgColor
            addSublayer(picture)
            addSublayer(words)
        }
        override init(layer: Any) { super.init(layer: layer) }
        required init?(coder: NSCoder) { fatalError() }
    }

    init(library: Library) {
        self.library = library
        super.init(frame: .zero)
        wantsLayer = true
        autoresizingMask = [.height]
        setAccessibilityRole(.list)
        setAccessibilityLabel("Photos")
    }

    required init?(coder: NSCoder) { fatalError() }

    func scrollView() -> NSScrollView {
        let scroll = Sideways()
        scroll.hasHorizontalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.backgroundColor = Look.bar
        scroll.documentView = self
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        for change in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] { // a wider window shows more, too
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: change, object: scroll.contentView)
        }
        return scroll
    }

    /// A plain mouse wheel moves the row, too.
    private final class Sideways: NSScrollView {
        override func scrollWheel(with event: NSEvent) {
            guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX), let row = documentView else { return super.scrollWheel(with: event) }
            let factor = event.hasPreciseScrollingDeltas ? 1.0 : 20.0
            let most = max(row.frame.width - contentSize.width, 0)
            contentView.scroll(to: NSPoint(x: min(max(contentView.bounds.minX - event.scrollingDeltaY * factor, 0), most), y: 0))
            reflectScrolledClipView(contentView)
        }
    }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { self.arrange(); self.reveal(animated: false) }
    }

    // MARK: layout

    private var visible: NSRect { enclosingScrollView?.documentVisibleRect ?? .zero }
    private var step: Double { Self.cell.width + Self.gap }
    private func box(_ place: Int) -> NSRect {
        NSRect(origin: NSPoint(x: Self.margin + Double(place) * step, y: (Self.height - Self.cell.height) / 2), size: Self.cell)
    }

    private func places(in area: NSRect) -> Range<Int> {
        let first = max(0, Int((area.minX - Self.margin) / step)), end = max(0, Int((area.maxX - Self.margin) / step)) + 1
        return min(first, photos.count)..<min(max(end, first), photos.count)
    }

    @objc private func scrolled() { arrange() }

    /// Other photos.
    func reload(_ new: [Int32]) {
        photos = new
        places = Dictionary(uniqueKeysWithValues: new.indices.map { (new[$0], $0) })
        setFrameSize(NSSize(width: 2 * Self.margin + Double(new.count) * step - Self.gap, height: Self.height))
        for cell in cells.values { cell.isHidden = true; spare.append(cell) }
        cells = [:]
        arrange()
        reveal(animated: false)
    }

    private func arrange() {
        guard window != nil else { return }
        let area = visible, onScreen = places(in: area)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (place, cell) in cells where !onScreen.contains(place) {
            cells[place] = nil
            cell.isHidden = true
            spare.append(cell)
        }
        for place in onScreen where cells[place] == nil {
            let cell = spare.popLast() ?? newCell()
            cells[place] = cell
            cell.frame = box(place)
            cell.isHidden = false
            fill(cell, photos[place])
        }
        CATransaction.commit()
        let ahead = places(in: area.offsetBy(dx: area.minX >= lastLeft ? area.width : -area.width, dy: 0)).filter { !onScreen.contains($0) }
        lastLeft = area.minX
        library.wantThumbnails((Array(onScreen) + ahead).map { photos[$0] })
    }

    private func newCell() -> Cell {
        let cell = Cell(), scale = window?.backingScaleFactor ?? 2
        cell.contentsScale = scale
        cell.words.contentsScale = scale
        cell.picture.frame = CGRect(origin: .zero, size: Self.cell).insetBy(dx: 3, dy: 3)
        cell.words.frame = CGRect(x: 4, y: 22, width: Self.cell.width - 8, height: 28)
        layer?.addSublayer(cell)
        return cell
    }

    private func fill(_ cell: Cell, _ id: Int32) {
        cell.id = id
        cell.words.string = nil
        switch library.thumbnails[id] {
        case .image(let image): cell.picture.contents = image
        case .problem(let text): cell.picture.contents = nil; cell.words.string = text
        case nil: cell.picture.contents = nil
        }
        cell.picture.opacity = library.isRejected(id) ? 0.35 : 1
        mark(cell)
    }

    /// The open photo, and the others that are selected with it.
    private func mark(_ cell: Cell) {
        let isCurrent = library.current?.id == cell.id
        cell.borderColor = (isCurrent ? Look.accent : Look.secondary).cgColor
        cell.borderWidth = isCurrent ? 2.5 : library.selection.count > 1 && !library.stripIsPart && library.selection.contains(cell.id) ? 2 : 0
    }

    func selectionChanged() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cells.values.forEach(mark)
        CATransaction.commit()
    }

    // MARK: what the library tells

    func refresh(_ ids: [Int32]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for id in ids { if let place = places[id], let cell = cells[place] { fill(cell, id) } }
        CATransaction.commit()
    }

    func currentChanged() {
        selectionChanged()
        reveal(animated: false)
    }

    /// The current photo, with its neighbors where there are some.
    private func reveal(animated: Bool) {
        guard let place = library.current.flatMap({ places[$0.id] }), let scroll = enclosingScrollView, window != nil else { return }
        let wanted = box(place).insetBy(dx: -step, dy: 0), area = visible
        guard area.width > 0, wanted.minX < area.minX || wanted.maxX > area.maxX else { return }
        // a jump puts it into the middle, a step moves only as far as needed
        let isFar = wanted.maxX < area.minX || wanted.minX > area.maxX
        let x = isFar ? wanted.midX - area.width / 2 : wanted.minX < area.minX ? wanted.minX : wanted.maxX - area.width
        scroll.contentView.scroll(to: NSPoint(x: min(max(x, 0), max(frame.width - area.width, 0)), y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// For the self-test.
    var onScreen: Int { cells.count }
    var isFilled: Bool { Set(cells.keys) == Set(places(in: visible)) }
    func image(of id: Int32) -> CGImage? { places[id].flatMap { cells[$0]?.picture.contents }.map { $0 as! CGImage } }
    func box(of id: Int32) -> NSRect? { places[id].map(box) }

    // MARK: mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let place = places(in: NSRect(x: point.x, y: 0, width: 0, height: 1)).first, box(place).contains(point) else { return }
        if event.modifierFlags.contains(.shift) { library.addToOpen(photos[place], upTo: true) }
        else if event.modifierFlags.contains(.command) { library.addToOpen(photos[place], upTo: false) }
        else { library.goTo(photos[place]) }
        library.takeKeys()
    }

    override func accessibilityChildren() -> [Any]? {
        cells.sorted { $0.key < $1.key }.map { place, cell in
            let item = Item()
            item.setAccessibilityRole(.button)
            item.setAccessibilityLabel(library.name(of: cell.id))
            item.setAccessibilityParent(self)
            item.setAccessibilityFrameInParentSpace(box(place))
            item.press = { [weak library] in library?.goTo(cell.id) }
            return item
        }
    }

    private final class Item: NSAccessibilityElement {
        var press: () -> Void = {}
        override func accessibilityPerformPress() -> Bool { press(); return true }
    }
}

struct FilmstripHolder: NSViewRepresentable {
    let strip: Filmstrip

    func makeNSView(context: Context) -> NSScrollView { strip.enclosingScrollView ?? strip.scrollView() }
    func updateNSView(_ view: NSScrollView, context: Context) {}
}
