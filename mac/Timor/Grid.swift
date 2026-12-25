/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit

/// Rows of photos with their marks. Only the rows on screen exist as views,
/// and they are used again while scrolling.
@MainActor
final class GridView: NSView {
    private let library: Library
    private var cells: [Int: Cell] = [:] // by place in the grid
    private var spare: [Cell] = []
    private var columns = 1, cellSize = NSSize(width: 200, height: 180)
    private var lastTop = 0.0
    /// What the window begins with: the first photo of that row, and how much of the row is scrolled away.
    private var top = (place: 0, part: 0.0), keepsTop = false

    private static let smallest = 190.0, margin = 14.0
    fileprivate static let gap = 10.0

    init(library: Library) {
        self.library = library
        super.init(frame: .zero)
        wantsLayer = true
        autoresizingMask = [.width]
        setAccessibilityRole(.grid)
        setAccessibilityLabel("Photos")
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The grid in its scroll view.
    func scrollView() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.backgroundColor = Look.window
        scroll.scrollerStyle = .overlay
        scroll.documentView = self
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(resized),
                                               name: NSView.frameDidChangeNotification, object: scroll.contentView)
        return scroll
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: layout

    private var visible: NSRect { enclosingScrollView?.documentVisibleRect ?? visibleRect }
    private var rowHeight: Double { cellSize.height + Self.gap }

    override func setFrameSize(_ size: NSSize) {
        let old = frame.width
        super.setFrameSize(size)
        guard size.width != old else { return }
        // the photo at the top stays there, although it is in another row now
        keepsTop = true
        measure()
        if top.place > 0 || top.part > 0 {
            let y = Self.margin + (Double(top.place / columns) + top.part) * rowHeight
            scroll(NSPoint(x: 0, y: max(0, min(y, frame.height - visible.height))))
        }
        keepsTop = false
        arrange()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.makeFirstResponder(self) // so that the arrow keys work without a click
        reload()
    }

    /// As many columns as fit, and the height all rows need.
    private func measure() {
        let room = max(frame.width - 2 * Self.margin, Self.smallest)
        columns = max(1, Int((room + Self.gap) / (Self.smallest + Self.gap)))
        let width = ((room + Self.gap) / Double(columns) - Self.gap).rounded(.down)
        let new = NSSize(width: width, height: Cell.height(width))
        if new != cellSize {
            cellSize = new
            for cell in spare + cells.values { cell.setFrameSize(new) }
        }
        let rows = (library.shown.count + columns - 1) / columns
        let height = max(2 * Self.margin - Self.gap + Double(rows) * rowHeight, enclosingScrollView?.contentSize.height ?? 0)
        if height != frame.height { super.setFrameSize(NSSize(width: frame.width, height: height)) }
    }

    private func box(_ place: Int) -> NSRect {
        NSRect(x: Self.margin + Double(place % columns) * (cellSize.width + Self.gap),
               y: Self.margin + Double(place / columns) * rowHeight, width: cellSize.width, height: cellSize.height)
    }

    private func places(in area: NSRect) -> Range<Int> {
        let first = max(0, Int((area.minY - Self.margin) / rowHeight)) * columns
        let end = (max(0, Int((area.maxY - Self.margin) / rowHeight)) + 1) * columns
        return min(first, library.shown.count)..<min(end, library.shown.count)
    }

    @objc private func scrolled() {
        if !keepsTop {
            let rows = max(0, (visible.minY - Self.margin) / rowHeight), row = rows.rounded(.down)
            top = (Int(row) * columns, rows - row)
        }
        arrange()
    }

    /// The window can also become only taller.
    @objc private func resized() { measure(); arrange() }

    /// Views for the photos on screen, each in its place, and a list of the pictures to load.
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
        for place in onScreen {
            let origin = box(place).origin
            if let cell = cells[place] { // with more columns it is somewhere else
                if cell.frame.origin != origin { cell.setFrameOrigin(origin) }
                continue
            }
            let cell = spare.popLast() ?? newCell()
            cells[place] = cell
            cell.setFrameOrigin(origin)
            show(place, in: cell)
            cell.isHidden = false
        }
        CATransaction.commit()

        // what is on screen first, then a screen or two in the direction of travel
        let down = area.minY >= lastTop
        lastTop = area.minY
        let more = places(in: area.offsetBy(dx: 0, dy: (down ? 1.5 : -1.5) * area.height)
            .insetBy(dx: 0, dy: -area.height / 2)).filter { !onScreen.contains($0) }
        library.thumbnails.pixels = Int(cellSize.width * (window?.backingScaleFactor ?? 2))
        library.thumbnails.want((Array(onScreen) + (down ? more : more.reversed())).map(library.photo(at:)))
    }

    private func newCell() -> Cell {
        let cell = Cell(library: library, frame: NSRect(origin: .zero, size: cellSize))
        addSubview(cell)
        return cell
    }

    private func show(_ place: Int, in cell: Cell) {
        let photo = library.photo(at: place)
        cell.show(photo, library.thumbnails[photo.id], library.stackPlaces[photo.id] ?? library.found[photo.id], isSelected: library.selection.contains(photo.id),
                  isCurrent: library.current?.id == photo.id)
    }

    // MARK: what the library tells

    /// Photos came or went.
    func reload() {
        measure()
        // photos that are still on screen keep their cells, so an import that
        // adds to the end changes nothing here
        var old: [Int32: Cell] = [:]
        for cell in cells.values { if let photo = cell.photo { old[photo.id] = cell } }
        cells = [:]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for place in window == nil ? 0..<0 : places(in: visible) {
            guard let cell = old.removeValue(forKey: library.photo(at: place).id) else { continue }
            cells[place] = cell
            cell.setFrameOrigin(box(place).origin)
            show(place, in: cell)
        }
        for cell in old.values { cell.isHidden = true; spare.append(cell) }
        CATransaction.commit()
        arrange()
    }

    /// Marks changed, or pictures arrived.
    func refresh(_ ids: [Int32]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for id in ids {
            if let place = library.place(of: id), let cell = cells[place] { show(place, in: cell) }
        }
        CATransaction.commit()
    }

    func selectionChanged(reveal id: Int32?) {
        if let place = id.flatMap(library.place(of:)) {
            // the whole row, and a little of its neighbour
            let row = box(place).insetBy(dx: 0, dy: -Self.margin)
            if !visible.contains(NSRect(x: visible.minX, y: row.minY, width: 1, height: row.height)) { scrollToVisible(row) }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (place, cell) in cells {
            let id = library.photo(at: place).id
            cell.select(library.selection.contains(id), current: library.current?.id == id)
        }
        CATransaction.commit()
    }

    /// Whether every photo on screen has its picture, for the measurements.
    var missing: Int {
        cells.values.filter { !$0.hasPicture }.count
    }
    var onScreen: Int { cells.count }
    /// Where the photos on screen are, in their order, and which should be there.
    var boxesOnScreen: [(photo: Int32, box: NSRect)] {
        cells.sorted { $0.key < $1.key }.compactMap { cell in cell.value.photo.map { ($0.id, cell.value.frame) } }
    }
    var wantedOnScreen: [Int32] { places(in: visible).map { library.photo(at: $0).id } }
    var namesOnScreen: Set<String> { Set(cells.values.compactMap(\.nameOnScreen)) }
    var cellForTest: Cell? { library.current.flatMap { library.place(of: $0.id) }.flatMap { cells[$0] } }

    // MARK: keys and mouse

    override func keyDown(with event: NSEvent) {
        if library.isEditing { return adjustKeyDown(with: event) }
        guard library.tab == .culling else { return super.keyDown(with: event) }
        let extending = event.modifierFlags.contains(.shift), isGrid = library.mode == .grid
        switch event.specialKey {
        case .leftArrow: library.move(by: -1, extending: extending)
        case .rightArrow: library.move(by: 1, extending: extending)
        case .upArrow: library.move(by: isGrid ? -columns : -1, extending: extending)
        case .downArrow: library.move(by: isGrid ? columns : 1, extending: extending)
        case .carriageReturn, .enter: library.show(isGrid ? .single : .grid)
        case .delete, .deleteForward: if !event.isARepeat { library.removeSelected() }
        default:
            // the menu shows these keys, but they are only for the grid: in a
            // dialog or a text field they are text
            guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                  let key = event.charactersIgnoringModifiers?.lowercased() else { return super.keyDown(with: event) }
            if let stars = Int(key), (0...5).contains(stars) {
                // holding a key down would mark one photo after the other
                if !event.isARepeat { library.mark(.stars(stars)) }
            } else if key == "x" {
                if !event.isARepeat { library.mark(.reject) }
            } else if key == "s" {
                if !event.isARepeat { library.toggleStacks() }
            } else if key == "t" {
                if !event.isARepeat { library.putOnTop() }
            } else if key == "\u{1b}", !isGrid {
                library.show(.grid)
            } else if key == "\u{1b}", library.finder != nil {
                library.closeStacking()
            } else if key == "z", !isGrid {
                if !event.isARepeat { library.zoom.toggle() }
            } else if key == "p", !isGrid {
                if !event.isARepeat { library.showsPeaking.toggle() }
            } else if key == "o", !isGrid {
                if !event.isARepeat { library.showsOriginal.toggle() }
            } else if key == "j", !isGrid {
                if !event.isARepeat { library.editor.clipping.toggle() }
            } else if key == "f", library.mode == .compare {
                if !event.isARepeat { library.makeFavorite() }
            } else {
                super.keyDown(with: event)
            }
        }
    }

    /// All keys come here, also while Adjust or Edit cover the grid.
    private func adjustKeyDown(with event: NSEvent) {
        let editor = library.editor, isPlain = event.modifierFlags.isDisjoint(with: [.command, .control, .option])
        if library.tab == .edit, isPlain, editor.areas.keyDown(event) { return }
        switch (event.specialKey, isPlain ? event.charactersIgnoringModifiers?.lowercased() : nil) {
        case (.leftArrow, _): library.step(by: -1)
        case (.rightArrow, _): library.step(by: 1)
        case (_, "z"): if !event.isARepeat { editor.toggleZoom() }
        case (_, "o"): if !event.isARepeat { editor.setOriginal(!editor.showsOriginal) }
        case (_, "\u{1b}") where editor.picking != nil: editor.stopPicking()
        case (_, "j"): if !event.isARepeat { editor.clipping.toggle() }
        case (_, "c"): if !event.isARepeat { editor.setCropping(!editor.isCropping) }
        case (_, "\u{1b}") where editor.isCropping, (.carriageReturn, _) where editor.isCropping, (.enter, _) where editor.isCropping: editor.setCropping(false)
        case (.delete, _), (.deleteForward, _): if !event.isARepeat { editor.removeSelectedPoint() }
        default: super.keyDown(with: event)
        }
    }

    override func selectAll(_ sender: Any?) { library.selectAll() }

    /// A click between the photos.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        library.select(nil)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityChildren() -> [Any]? { cells.sorted { $0.key < $1.key }.map(\.value) }
}

/// One photo: the picture, and under it the name, the stars, the color label
/// and the Reject button. A closed stack looks like a pile, and the photos of an
/// open one share a band.
@MainActor
final class Cell: NSView, NSViewToolTipOwner {
    private let library: Library
    private let picture = CALayer(), message = CATextLayer(), band = CALayer(), sheets = [CALayer(), CALayer()]
    private let strip = Strip(), pill = StackPill()
    private(set) var photo: Photo?

    private static let inset = 6.0, stripHeight = 44.0, sheetStep = 2.5
    static func height(_ width: Double) -> Double { (width * 2 / 3).rounded() + inset + stripHeight }

    init(library: Library, frame: NSRect) {
        self.library = library
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.cornerRadius = 6
        clipsToBounds = false // the band goes on to the next photo. After the radius, which turns clipping on
        picture.contentsGravity = .resizeAspect
        message.alignmentMode = .center
        message.fontSize = 11
        message.foregroundColor = Look.secondary.cgColor
        layer?.addSublayer(band)
        for sheet in sheets {
            sheet.backgroundColor = Look.raised.cgColor
            sheet.borderColor = Look.color(0x7a7a7a).cgColor
            sheet.borderWidth = 1
            layer?.addSublayer(sheet)
        }
        layer?.addSublayer(picture)
        layer?.addSublayer(message)
        addSubview(strip)
        addSubview(pill)
        place()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        place()
    }

    private func place() {
        let area = pictureArea
        picture.frame = area
        message.frame = CGRect(x: area.minX, y: area.midY - 8, width: area.width, height: 16)
        strip.frame = NSRect(x: area.minX, y: bounds.height - Self.stripHeight, width: area.width, height: Self.stripHeight)
        placeStack()
        setTips()
    }

    private var pictureArea: CGRect {
        CGRect(x: Self.inset, y: Self.inset, width: bounds.width - 2 * Self.inset, height: bounds.height - Self.stripHeight - Self.inset)
    }

    private func setTips() {
        removeAllToolTips()
        for part in Strip.Part.allCases { addToolTip(convert(strip.box(part), from: strip), owner: self, userData: nil) }
        if !pill.isHidden { addToolTip(pill.frame, owner: self, userData: nil) }
    }

    /// The sheets behind a closed stack, and the band behind an open one, which goes on to the next photo.
    private func placeStack() {
        let stack = pill.place, isPile = stack.map { !$0.isOpen } ?? false
        for sheet in sheets { sheet.isHidden = !isPile }
        band.isHidden = isPile || stack == nil
        // a pile needs some room above and beside its picture
        let room = isPile ? Self.sheetStep * Double(sheets.count) - 1 : 0, area = pictureArea
        picture.frame = CGRect(x: area.minX, y: area.minY + room, width: area.width - room, height: area.height - room)
        guard let stack else { return }
        // where the picture itself is in its frame
        var size = picture.bounds.size
        if let image, image.width > 0, image.height > 0 {
            let scale = min(size.width / Double(image.width), size.height / Double(image.height))
            size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
        }
        let box = CGRect(x: picture.frame.midX - size.width / 2, y: picture.frame.midY - size.height / 2, width: size.width, height: size.height)
        if stack.isOpen {
            let half = GridView.gap / 2, before = stack.number > 1 ? half : 0, after = stack.number < stack.count ? half : 0
            band.frame = CGRect(x: -before, y: 0, width: bounds.width + before + after, height: bounds.height)
            var corners: CACornerMask = []
            if before == 0 { corners.formUnion([.layerMinXMinYCorner, .layerMinXMaxYCorner]) }
            if after == 0 { corners.formUnion([.layerMaxXMinYCorner, .layerMaxXMaxYCorner]) }
            band.maskedCorners = corners
            band.cornerRadius = 6
        } else {
            for (k, sheet) in sheets.enumerated() {
                let step = Self.sheetStep * Double(sheets.count - k)
                sheet.frame = box.offsetBy(dx: step, dy: -step)
            }
        }
        // in the corner of the picture, or in its middle if that is very narrow
        let isNarrow = pill.frame.width + 10 > box.width
        pill.setFrameOrigin(NSPoint(x: (isNarrow ? box.midX - pill.frame.width / 2 : box.minX + 5).rounded(), y: (box.minY + 5).rounded()))
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        message.contentsScale = window?.backingScaleFactor ?? 2
    }

    func show(_ photo: Photo, _ loaded: Thumbnails.Picture?, _ stack: Stacks.Place?, isSelected: Bool, isCurrent: Bool) {
        if self.photo?.id != photo.id || self.photo?.marks != photo.marks || self.photo?.name != photo.name || self.photo?.hasVersions != photo.hasVersions { strip.show(photo) }
        self.photo = photo
        image = nil
        switch loaded {
        case .image(let image):
            self.image = image
            picture.contents = image
            message.string = nil
        case .problem(let text):
            picture.contents = nil
            message.string = text
        case nil:
            picture.contents = nil
            message.string = nil
        }
        hasPicture = loaded != nil
        let label = stackLabel
        if pill.place != stack { pill.show(stack) }
        if stack != nil || !band.isHidden || !sheets[0].isHidden { placeStack() }
        if stackLabel != label { setTips() }
        picture.backgroundColor = loaded == nil ? Look.sidebar.cgColor : nil
        picture.opacity = photo.marks.rejected ? 0.35 : 1
        select(isSelected, current: isCurrent)
    }

    private(set) var hasPicture = false
    private var image: CGImage?
    var nameOnScreen: String? { strip.photo?.name }
    /// Where the words about the stack are, if there are any.
    var stackLabel: NSRect? { pill.isHidden ? nil : pill.frame }

    func select(_ selected: Bool, current: Bool) {
        layer?.backgroundColor = (current && selected ? Look.border : selected ? Look.sidebar : NSColor.clear).cgColor
        band.backgroundColor = (current && selected ? Look.border : pill.place?.stack == 0 ? Look.found : Look.color(0x2c2c2c)).cgColor // covers the cell
        layer?.borderColor = Look.accent.cgColor
        layer?.borderWidth = selected ? (current ? 2.5 : 1.5) : 0
    }

    // MARK: mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func mouseDown(with event: NSEvent) {
        guard let photo else { return }
        window?.makeFirstResponder(superview)
        if let stack = pill.place, stack.stack != 0, pill.frame.contains(convert(event.locationInWindow, from: nil)) { return library.toggleStacks(of: photo.id) }
        let part = strip.part(at: strip.convert(event.locationInWindow, from: nil))
        switch part {
        case .star1, .star2, .star3, .star4, .star5:
            let stars = part!.rawValue + 1
            library.mark(.stars(photo.marks.stars == stars ? 0 : stars), clicked: photo.id)
        case .label:
            if !library.selection.contains(photo.id) { library.select(photo.id, reveal: false) }
            labelMenu().popUp(positioning: nil, at: NSPoint(x: strip.box(.label).minX, y: strip.box(.label).maxY + 4), in: strip)
        case .reject:
            library.mark(.reject, clicked: photo.id)
        case nil:
            if event.modifierFlags.contains(.command) { library.toggle(photo.id) }
            else if event.modifierFlags.contains(.shift) { library.extend(to: photo.id) }
            else if event.clickCount == 2 { library.show(.single) }
            else { library.select(photo.id) }
        }
    }

    private func labelMenu() -> NSMenu {
        let menu = NSMenu()
        for label in Photo.Label.allCases {
            let item = NSMenuItem(title: label == .none ? "No color label" : library.name(of: label),
                                  action: #selector(chooseLabel), keyEquivalent: "")
            item.target = self
            item.tag = label.rawValue
            item.image = label.picture
            item.state = photo?.marks.label == label ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc private func chooseLabel(_ item: NSMenuItem) {
        guard let photo, let label = Photo.Label(rawValue: item.tag) else { return }
        library.mark(.label(label), clicked: photo.id)
    }

    nonisolated func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
                          userData: UnsafeMutableRawPointer?) -> String {
        MainActor.assumeIsolated {
            if let stack = pill.place, pill.frame.contains(point) {
                return stack.stack == 0 ? "These \(stack.count) photos would be one stack" : stack.isOpen ? "Close the stack (S)" : "Open the stack (S)"
            }
            return switch strip.part(at: convert(point, to: strip)) {
            case .label: "Color label: \(library.name(of: photo?.marks.label ?? .none)). Click to choose one."
            case .reject: photo?.marks.rejected == true ? "Take the photo back (X)" : "Reject the photo (X)"
            case let star?: star.rawValue == 0 ? "1 star" : "\(star.rawValue + 1) stars"
            case nil: ""
            }
        }
    }

    // MARK: accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .cell }
    override func isAccessibilitySelected() -> Bool { photo.map { library.selection.contains($0.id) } ?? false }

    override func accessibilityLabel() -> String? {
        guard let photo else { return nil }
        let marks = photo.marks
        return [photo.name, photo.versionWords, marks.stars == 0 ? "no stars" : marks.stars == 1 ? "1 star" : "\(marks.stars) stars",
                marks.label == .none ? nil : library.words(for: marks.label), marks.rejected ? "rejected" : nil,
                pill.place.map { $0.stack == 0 ? "\($0.words) that could be one stack" : $0.isOpen ? "\($0.words) in a stack" : "\($0.words), closed" }]
            .compactMap { $0 }.joined(separator: ", ")
    }

    override func accessibilityPerformPress() -> Bool {
        guard let photo else { return false }
        library.select(photo.id)
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let photo else { return nil }
        let library = library, id = photo.id
        func action(_ name: String, _ mark: Library.Mark) -> NSAccessibilityCustomAction {
            NSAccessibilityCustomAction(name: name) { library.mark(mark, clicked: id); return true }
        }
        return [action(photo.marks.rejected ? "Take back" : "Reject", .reject)]
            + (0...5).map { action($0 == 0 ? "No stars" : $0 == 1 ? "1 star" : "\($0) stars", .stars($0)) }
            + Photo.Label.allCases.map { action(library.words(for: $0), .label($0)) }
            + (library.stackPlaces[id].map { place in
                [NSAccessibilityCustomAction(name: place.isOpen ? "Close the stack" : "Open the stack") { library.toggleStacks(of: id); return true }]
            } ?? [])
    }
}

/// On the picture: how many photos are in the stack, or which of them this is.
@MainActor
private final class StackPill: NSView {
    private(set) var place: Stacks.Place?
    private static let style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: Look.text]

    override var isFlipped: Bool { true }

    func show(_ place: Stacks.Place?) {
        self.place = place
        isHidden = place == nil
        guard let place else { return }
        setFrameSize(NSSize(width: (place.words as NSString).size(withAttributes: Self.style).width.rounded(.up) + 14, height: 20))
        needsDisplay = true
    }

    override func draw(_ dirty: NSRect) {
        guard let place else { return }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        Look.window.withAlphaComponent(0.88).setFill()
        shape.fill()
        Look.color(0x7a7a7a).setStroke()
        shape.stroke()
        (place.words as NSString).draw(at: NSPoint(x: 7, y: 3), withAttributes: Self.style)
    }
}

/// The two lines under a photo, drawn in one go.
@MainActor
private final class Strip: NSView {
    enum Part: Int, CaseIterable {
        case star1, star2, star3, star4, star5, label, reject
    }

    private(set) var photo: Photo?

    override var isFlipped: Bool { true }

    func show(_ photo: Photo) {
        self.photo = photo
        needsDisplay = true
    }

    /// Where a part can be clicked: a little more than what is drawn.
    func box(_ part: Part) -> NSRect {
        switch part {
        case .label: NSRect(x: 5 * 16 + 5, y: 19, width: 22, height: 22)
        case .reject: NSRect(x: bounds.width - 62, y: 20, width: 62, height: 20)
        default: NSRect(x: CGFloat(part.rawValue) * 16, y: 19, width: 16, height: 22)
        }
    }

    func part(at point: NSPoint) -> Part? { Part.allCases.first { box($0).contains(point) } }

    private static let left: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        return style
    }()
    private static let centered: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        return style
    }()
    private static let nameStyle: [NSAttributedString.Key: Any] =
        [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Look.text, .paragraphStyle: left]
    private static let versionStyle: [NSAttributedString.Key: Any] =
        [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Look.secondary, .paragraphStyle: left]
    private static let buttonStyle: [NSAttributedString.Key: Any] =
        [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Look.text, .paragraphStyle: centered]
    private static let rejectedStyle: [NSAttributedString.Key: Any] =
        [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: Look.window, .paragraphStyle: centered]

    override func draw(_ dirty: NSRect) {
        guard let photo else { return }
        var room = bounds.width
        if let version = photo.versionWords as NSString? {
            let width = min(version.size(withAttributes: Self.versionStyle).width.rounded(.up) + 1, room * 0.55)
            version.draw(in: NSRect(x: room - width, y: 3, width: width, height: 15), withAttributes: Self.versionStyle)
            room -= width + 8
        }
        (photo.name as NSString).draw(in: NSRect(x: 0, y: 3, width: room, height: 15), withAttributes: Self.nameStyle)
        for k in 0..<5 {
            Star.draw(k < photo.marks.stars, in: box(Part(rawValue: k)!).insetBy(dx: 1.5, dy: 4.5))
        }
        let dot = box(.label)
        photo.marks.label.draw(in: NSRect(x: dot.midX - 5.5, y: dot.midY - 5.5, width: 11, height: 11))

        let button = box(.reject), rejected = photo.marks.rejected
        let shape = NSBezierPath(roundedRect: button.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        if rejected {
            Look.secondary.setFill()
            shape.fill()
        } else {
            Look.color(0x5a5a5a).setStroke()
            shape.stroke()
        }
        ((rejected ? "Rejected" : "Reject") as NSString)
            .draw(in: button.offsetBy(dx: 0, dy: 3), withAttributes: rejected ? Self.rejectedStyle : Self.buttonStyle)
    }
}
