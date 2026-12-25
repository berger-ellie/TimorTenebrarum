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

/// How far the pictures are zoomed in, and where. All views share one, so that
/// they show the same part of every photo.
@MainActor
final class Zoom: ObservableObject {
    /// Screen pixels for each pixel of the photo; nil fits the whole photo.
    private(set) var scale: Double?
    /// The middle of the view, from 0 to 1 across the photo.
    private(set) var center = CGPoint(x: 0.5, y: 0.5)
    /// For the buttons. Does not change while a pinch goes on.
    @Published private(set) var isFit = true
    var onChange: (_ isZoomed: Bool) -> Void = { _ in }
    private let views = NSHashTable<PictureView>.weakObjects()

    func add(_ view: PictureView) { views.add(view) }

    func set(_ scale: Double?, center: CGPoint? = nil) {
        self.scale = scale
        if let center { self.center = center }
        if isFit != (scale == nil) { isFit = scale == nil; onChange(!isFit) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for view in views.allObjects { view.place() }
        CATransaction.commit()
    }

    func toggle() { set(scale == nil ? 1 : nil) }

    /// For the measurements.
    var all: [PictureView] { views.allObjects.filter { $0.window != nil } }
}

/// One large photo. Click for 100 % and back, drag or scroll to move, pinch.
@MainActor
final class PictureView: NSView {
    private let library: Library
    private(set) var photo: Photo?
    private var isActive = true
    private let picture = PictureLayer(), peaking = PictureLayer(), clipping = PictureLayer(), words = CATextLayer(), plate = CALayer()
    private var dragged = false
    /// Of the whole photo on screen, in points, and how that compares to its pixels.
    private var size = CGSize.zero, scale = 1.0, fit = 1.0
    /// What is on screen, for the measurements.
    private(set) var isSharp = false

    private var zoom: Zoom { library.zoom }

    init(library: Library) {
        self.library = library
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.masksToBounds = true
        for part in [picture, peaking, clipping] {
            part.contentsGravity = .resize
            part.minificationFilter = .linear
            layer?.addSublayer(part)
        }
        plate.backgroundColor = Look.window.withAlphaComponent(0.85).cgColor
        plate.cornerRadius = 5
        words.fontSize = 12
        words.alignmentMode = .center
        words.foregroundColor = Look.text.cgColor
        plate.addSublayer(words)
        layer?.addSublayer(plate)
        zoom.add(self)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var backing: Double { window.map { Double($0.backingScaleFactor) } ?? 2 }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        refresh()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        words.contentsScale = backing
        refresh()
    }

    func show(_ photo: Photo, isActive: Bool) {
        self.isActive = isActive
        setAccessibilityLabel(photo.fullName)
        guard photo.id != self.photo?.id || photo.marks.rejected != self.photo?.marks.rejected else { return }
        self.photo = photo
        refresh()
    }

    func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place()
        CATransaction.commit()
    }

    // MARK: layout

    /// The photo's size in its own pixels, the right way round. The camera's
    /// picture stands for the whole photo, even if it is smaller.
    private func fullSize(_ photo: Photo, _ width: Int, _ height: Int, _ turn: Int, _ longer: Int) -> CGSize {
        let known = Double(max(photo.width, photo.height, 1))
        let factor = Double(longer) >= known * 0.9 || photo.width == 0 ? 1 : known / Double(longer)
        let w = Double(width) * factor, h = Double(height) * factor
        return turn >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    func place() {
        guard let photo, bounds.width > 1, bounds.height > 1 else { return }
        library.visiblePictures.setView(Int(max(bounds.width, bounds.height) * backing))
        let own = library.visiblePictures[photo.id]
        // until the original is there, the photo stays as it is
        let shot = own?.small == nil && own?.large == nil ? library.pictures[photo.id] : own
        var contents: Any?, width = 0, height = 0, turn = 1, sizeOf: (Int, Int)?
        if let small = shot?.small ?? shot?.large {
            (contents, width, height, turn) = (small.surface, small.width, small.height, small.turn)
            if let large = shot?.large { sizeOf = (large.width, large.height) }
        } else if case .image(let image)? = library.thumbnails[photo.id] {
            (contents, width, height) = (image, image.width, image.height)
        }
        let full = shot?.finished ?? fullSize(photo, sizeOf?.0 ?? width, sizeOf?.1 ?? height, turn, max(sizeOf?.0 ?? width, sizeOf?.1 ?? height))
        guard contents != nil, full.width > 0 else {
            picture.contents = nil
            peaking.contents = nil
            clipping.contents = nil
            size = .zero
            isSharp = false
            say(own)
            library.visiblePictures.needsMore(photo.id, true)
            return
        }
        let view = CGSize(width: bounds.width * backing, height: bounds.height * backing)
        fit = min(view.width / full.width, view.height / full.height, 1)
        scale = zoom.scale.map { max($0, fit) } ?? fit
        size = CGSize(width: full.width * scale / backing, height: full.height * scale / backing)
        let needed = max(full.width, full.height) * scale // pixels
        if let large = shot?.large, Double(max(width, height)) < needed * 0.98, large.longer > max(width, height) {
            (contents, width, height) = (large.surface, large.width, large.height)
        }
        // a little soft is better than a second of waiting, unless one looks closely
        isSharp = Double(max(width, height)) >= min(needed, max(full.width, full.height)) * (zoom.scale == nil ? 0.5 : 0.75)
            && (!library.showsPeaking || shot?.isComplete ?? false) // a small picture looks sharp everywhere
        picture.show(contents, width, height)
        peaking.show(library.showsPeaking ? shot?.peaking?.surface : nil, width, height)
        clipping.show(library.editor.clipping.isShown ? shot?.clipping?.surface : nil, width, height)
        let transform = Self.turned(turn).concatenating(
            CGAffineTransform(scaleX: size.width / Double(turn >= 5 ? height : width), y: size.height / Double(turn >= 5 ? width : height)))
        let c = middle(zoom.center)
        func round(_ v: Double) -> Double { (v * backing).rounded() / backing }
        let corner = CGPoint(x: round(bounds.width / 2 - c.x * size.width), y: round(bounds.height / 2 - c.y * size.height))
        for part in [picture, peaking, clipping] {
            part.setAffineTransform(transform)
            part.position = CGPoint(x: corner.x + size.width / 2, y: corner.y + size.height / 2)
            part.opacity = photo.marks.rejected ? 0.45 : 1
        }
        say(own)
        library.visiblePictures.needsMore(photo.id, !isSharp)
    }

    /// As close to this point as the photo's edges allow.
    private func middle(_ center: CGPoint) -> CGPoint {
        func limit(_ c: Double, _ view: Double, _ photo: Double) -> Double {
            photo <= view ? 0.5 : min(max(c, view / 2 / photo), 1 - view / 2 / photo)
        }
        return CGPoint(x: limit(center.x, bounds.width, size.width), y: limit(center.y, bounds.height, size.height))
    }

    /// What EXIF's numbers mean, with y downwards: first the mirror, then the turn.
    private static func turned(_ turn: Int) -> CGAffineTransform {
        let mirror = CGAffineTransform(scaleX: -1, y: 1)
        return switch turn {
        case 2: mirror
        case 3: .init(rotationAngle: .pi)
        case 4: .init(scaleX: 1, y: -1)
        case 5: mirror.concatenating(.init(rotationAngle: -.pi / 2))
        case 6: .init(rotationAngle: .pi / 2)
        case 7: mirror.concatenating(.init(rotationAngle: .pi / 2))
        case 8: .init(rotationAngle: -.pi / 2)
        default: .identity
        }
    }

    private func say(_ shot: Pictures.Shot?) {
        let text: String? = switch shot?.detail {
        case .problem(let problem): problem
        case _ where library.showsOriginal: shot?.isMissing ?? false ? "The camera left no picture in this file" : "Original"
        case .all: nil
        default: isSharp ? nil : "Loading full detail…"
        }
        plate.isHidden = text == nil
        guard let text else { return }
        words.string = text
        let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width + 24
        plate.frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: bounds.height - 38, width: width.rounded(.up), height: 26)
        words.frame = CGRect(x: 0, y: 5, width: plate.frame.width, height: 17)
    }

    /// What is in the middle, to compare views.
    var placeForTest: String {
        let c = middle(zoom.center)
        return String(format: "%.3f %.3f %.3f", c.x, c.y, scale)
    }

    // MARK: mouse

    /// Where a point of the view is on the photo.
    private func spot(_ point: CGPoint) -> CGPoint {
        let c = middle(zoom.center)
        guard size.width > 0 else { return c }
        return CGPoint(x: c.x + (point.x - bounds.width / 2) / size.width, y: c.y + (point.y - bounds.height / 2) / size.height)
    }

    /// Zoom so that what is under this point stays there.
    func zoom(to scale: Double?, at point: CGPoint) {
        guard let new = scale, size.width > 0 else { return zoom.set(nil) }
        let spot = spot(point), width = size.width * new / self.scale, height = size.height * new / self.scale
        zoom.set(new, center: CGPoint(x: min(max(spot.x - (point.x - bounds.width / 2) / width, 0), 1),
                                        y: min(max(spot.y - (point.y - bounds.height / 2) / height, 0), 1)))
    }

    func pan(by delta: CGSize) {
        guard zoom.scale != nil, size.width > 0 else { return }
        let c = middle(zoom.center)
        zoom.set(zoom.scale, center: middle(CGPoint(x: c.x - delta.width / size.width, y: c.y - delta.height / size.height)))
    }

    override func mouseDown(with event: NSEvent) {
        dragged = false
        library.takeKeys()
    }

    override func mouseDragged(with event: NSEvent) {
        if abs(event.deltaX) + abs(event.deltaY) > 0 { dragged = true }
        pan(by: CGSize(width: event.deltaX, height: event.deltaY))
    }

    override func mouseUp(with event: NSEvent) {
        guard !dragged, let photo else { return }
        if event.modifierFlags.contains(.command) { library.toggle(photo.id) }
        else if !isActive { library.select(photo.id) } // the first click only chooses it
        else { zoom(to: zoom.scale == nil ? 1 : nil, at: convert(event.locationInWindow, from: nil)) }
    }

    override func scrollWheel(with event: NSEvent) {
        let factor = event.hasPreciseScrollingDeltas ? 1.0 : 10.0
        pan(by: CGSize(width: event.scrollingDeltaX * factor, height: event.scrollingDeltaY * factor))
    }

    override func magnify(with event: NSEvent) {
        let new = min(scale * (1 + event.magnification), 8)
        if zoom.scale == nil, new <= scale { return }
        zoom(to: new <= fit * 1.01 && zoom.scale != nil && event.magnification < 0 ? nil : new, at: convert(event.locationInWindow, from: nil))
    }

    override func accessibilityPerformPress() -> Bool { zoom.toggle(); return true }
}

/// Shows a surface or an image. Can also be drawn into a file for the tests,
/// which layers with a surface can't by themselves.
private final class PictureLayer: CALayer {
    func show(_ contents: Any?, _ width: Int, _ height: Int) {
        if (self.contents as AnyObject?) !== (contents as AnyObject?) { self.contents = contents }
        let size = CGSize(width: width, height: height)
        if bounds.size != size { bounds = CGRect(origin: .zero, size: size) }
    }

    override func render(in context: CGContext) {
        guard let contents, CFGetTypeID(contents as CFTypeRef) == IOSurfaceGetTypeID() else { return super.render(in: context) }
        let surface = contents as! IOSurfaceRef
        let image = CIImage(ioSurface: surface)
        guard let drawn = CIContext().createCGImage(image, from: image.extent) else { return }
        context.saveGState()
        context.translateBy(x: 0, y: bounds.height) // the view counts downwards
        context.scaleBy(x: 1, y: -1)
        context.draw(drawn, in: bounds)
        context.restoreGState()
    }
}

struct PictureBox: NSViewRepresentable {
    let library: Library, photo: Photo, isActive: Bool

    func makeNSView(context: Context) -> PictureView { PictureView(library: library) }
    func updateNSView(_ view: PictureView, context: Context) { view.show(photo, isActive: isActive) }
}
