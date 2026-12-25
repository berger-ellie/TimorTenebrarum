/*
    Metus Obscura: the engine for the Mac apps.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import Metal
import QuartzCore
import TimorBridge

/// Something on top of the photo that is worked on with the mouse, like the handles of a
/// mask. Points are in the view, from its upper left corner.
@MainActor
protocol PhotoTool: AnyObject {
    /// As large as the view, with y growing downwards.
    var layer: CALayer { get }
    /// The photo is somewhere else in the view now, or larger or smaller.
    func photoMoved()
    /// If this drag is for the tool. Else it moves the photo, and a click zooms.
    func pressed(at point: CGPoint, _ event: NSEvent) -> Bool
    func dragged(to point: CGPoint, _ event: NSEvent)
    func released(at point: CGPoint, _ event: NSEvent)
    /// The mouse moves without a button, or has left the view.
    func hovered(at point: CGPoint?)
    /// nil for the usual one.
    func cursor(at point: CGPoint) -> NSCursor?
}

/// What clipping is painted with, far apart also for eyes that mix up red and green.
enum ClippingColor {
    static let tooBright = CGColor(srgbRed: 1, green: 0.16, blue: 0.16, alpha: 1)
    static let tooDark = CGColor(srgbRed: 0.16, green: 0.42, blue: 1, alpha: 1)
}

/// Draws the engine's pictures with Metal.
///
/// The layer takes linear light with BT.2020 primaries, where 1.0 is the
/// screen's normal white. macOS converts that to the screen's own colours and
/// shows values above 1.0 as HDR where the screen can. darktable's own Mac
/// window does the same (src/gui/presenter_quartz.m).
///
/// Shows the whole photo, or at 100 % a part of it. While it is dragged, what is
/// there moves along, and a small picture of the whole photo fills the rest until
/// the engine's next one arrives.
final class PhotoView: NSView {
    /// The size to render for, in screen pixels.
    var onSize: (Int, Int) -> Void = { _, _ in }
    /// The part to show changed: its middle, from 0 to 1, or nil for the whole photo.
    var onMove: (CGPoint?) -> Void = { _ in }
    /// The next click means this place in the photo, from 0 to 1.
    var onPick: ((CGPoint) -> Void)? { didSet { window?.invalidateCursorRects(for: self) } }
    /// The mouse is over this place in the photo, from 0 to 1, or not over the photo.
    var onHover: ((CGPoint?) -> Void)?
    var onTouched: () -> Void = {}
    /// What gets the mouse before the photo itself, and is drawn on top of it.
    var tool: PhotoTool? { didSet { if tool !== oldValue { toolChanged(oldValue) } } }
    /// A picture reached the screen at this time (CACurrentMediaTime's clock).
    var onShown: ((Frame, CFTimeInterval) -> Void)?
    /// If the mouse can zoom and move the photo.
    var isInteractive = false
    /// Around a photo that is being cropped, for its handles.
    static let margin = 26.0
    private(set) var picture: Frame?
    private(set) var center: CGPoint?
    /// Lets the screen use its extra brightness.
    var usesHDR = true {
        didSet { if usesHDR != oldValue { metal.wantsExtendedDynamicRangeContent = usesHDR; draw() } }
    }

    /// Paints over what is too bright or too dark in the finished picture to have any detail.
    var showsClipping = false { didSet { if showsClipping != oldValue { draw() } } }
    /// As the shader takes them, in linear light. The last number says if they are used.
    static let marks: [SIMD4<Float>] = [ClippingColor.tooBright, ClippingColor.tooDark].map { color in
        let space = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
        let parts = color.converted(to: space, intent: .defaultIntent, options: nil)?.components?.map(Float.init) ?? [1, 0, 0]
        return SIMD4(parts[0], parts[1], parts[2], 1)
    }

    private struct Picture {
        let frame: Frame, texture: MTLTexture
        var info: tt_frame { frame.info }
        var isWhole: Bool { info.overview || Float(info.shown_width) >= info.whole_width - 1 && Float(info.shown_height) >= info.whole_height - 1 }
        /// For a part of the photo as large as its own pixels.
        var isFull: Bool { !info.overview && info.full_width > 0 && abs(info.whole_width - Float(info.full_width)) < 3 }
    }

    private var newest: Picture?, whole: Picture?
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let sharp: MTLSamplerState, smooth: MTLSamplerState
    private var reported = (0, 0)
    private let metal = CAMetalLayer(), standIn = CALayer()
    private var dragged = false, isTooling = false

    private static let shaders = """
        #include <metal_stdlib>
        using namespace metal;
        struct Corner { float4 position [[position]]; float2 at; };
        vertex Corner corner(uint i [[vertex_id]], constant float4 &box [[buffer(0)]]) {
            const float2 at = float2(i & 1, i >> 1);
            return { float4(mix(box.xy, box.zw, at), 0, 1), at };
        }
        fragment float4 colour(Corner in [[stage_in]], texture2d<float> picture [[texture(0)]],
                               sampler reader [[sampler(0)]], constant float4 *marks [[buffer(0)]]) {
            const float4 seen = picture.sample(reader, in.at);
            if (marks[0].a > 0 && abs(seen.a - 1) > 0.5) { return float4(marks[seen.a > 1 ? 0 : 1].rgb, 1); }
            return float4(seen.rgb, 1);
        }
        """

    init?(device: MTLDevice?) {
        guard let device, let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: PhotoView.shaders, options: nil) else { return nil }
        let steps = MTLRenderPipelineDescriptor()
        steps.vertexFunction = library.makeFunction(name: "corner")
        steps.fragmentFunction = library.makeFunction(name: "colour")
        steps.colorAttachments[0].pixelFormat = .rgba16Float
        let reading = MTLSamplerDescriptor()
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: steps),
              let sharp = device.makeSamplerState(descriptor: reading) else { return nil }
        reading.minFilter = .linear
        reading.magFilter = .linear
        guard let smooth = device.makeSamplerState(descriptor: reading) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        self.sharp = sharp
        self.smooth = smooth
        super.init(frame: .zero)
        metal.device = device
        metal.pixelFormat = .rgba16Float
        metal.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
        metal.wantsExtendedDynamicRangeContent = true
        metal.framebufferOnly = false // the self-test reads back what was drawn
        metal.isOpaque = true
        metal.maximumDrawableCount = 2 // a third one only adds to the time until it is seen
        layer = metal
        wantsLayer = true
        standIn.contentsGravity = .resizeAspect
        standIn.isHidden = true
        metal.addSublayer(standIn)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    // MARK: size

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        sizeChanged()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        sizeChanged()
        draw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        sizeChanged()
    }

    private func sizeChanged() {
        guard let scale = window?.backingScaleFactor else { return }
        let size = (Int(bounds.width * scale), Int(bounds.height * scale))
        guard size.0 > 0, size.1 > 0, size != reported else { return }
        reported = size
        metal.contentsScale = scale
        metal.drawableSize = CGSize(width: size.0, height: size.1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        standIn.frame = bounds
        layOutTool()
        CATransaction.commit()
        onSize(size.0, size.1)
        draw()
        tool?.photoMoved()
    }

    private func toolChanged(_ old: PhotoTool?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        old?.layer.removeFromSuperlayer()
        if let tool { metal.addSublayer(tool.layer) }
        layOutTool()
        CATransaction.commit()
        isTooling = false
        window?.invalidateCursorRects(for: self)
        tool?.photoMoved()
    }

    private func layOutTool() {
        guard let layer = tool?.layer else { return }
        layer.frame = metal.bounds
        layer.isGeometryFlipped = convertToLayer(NSPoint.zero).y > 0.5
    }

    /// In screen pixels.
    var size: (width: Int, height: Int) { reported }

    // MARK: pictures

    /// During a drag a picture does not wait until the one before has been on the
    /// screen for a full turn.
    var isHurrying = false { didSet { metal.displaySyncEnabled = !isHurrying } }

    func show(_ frame: Frame) {
        let info = frame.info
        // the engine's memory is used as it is, without a copy
        let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Int(info.width),
                                                             height: Int(info.height), mipmapped: false)
        shape.storageMode = .shared
        shape.usage = .shaderRead
        guard let texture = device.makeBuffer(bytesNoCopy: UnsafeMutableRawPointer(mutating: info.pixels),
                                              length: info.length, options: .storageModeShared,
                                              deallocator: nil)?
            .makeTexture(descriptor: shape, offset: 0, bytesPerRow: info.bytes_per_row) else { return }
        let new = Picture(frame: frame, texture: texture)
        if let old = (newest ?? whole)?.info {
            if old.photo != info.photo { newest = nil; whole = nil }
            // the crop has changed
            else if old.full_width != info.full_width || old.full_height != info.full_height || old.uncropped != info.uncropped { whole = nil }
        }
        if new.isWhole { whole = new }
        if !info.overview {
            newest = new
            picture = frame
        }
        if !standIn.isHidden { hideStandIn() }
        draw()
        tool?.photoMoved()
    }

    /// Another photo comes: until then show this small picture of it.
    func clear(_ image: CGImage? = nil) {
        picture = nil
        newest = nil
        whole = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        standIn.contents = image
        standIn.isHidden = image == nil
        CATransaction.commit()
        draw()
        tool?.photoMoved()
    }

    private func hideStandIn() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        standIn.isHidden = true
        standIn.contents = nil
        CATransaction.commit()
    }

    /// Show the photo at 100 % around this place, or all of it.
    func look(at new: CGPoint?) {
        center = new.map(limited)
        window?.invalidateCursorRects(for: self)
        onMove(center)
        draw()
        tool?.photoMoved()
    }

    // MARK: places. All in screen pixels, from the upper left corner

    /// What there is to know about the picture on screen.
    var shown: tt_frame? { (newest ?? whole)?.info }
    /// The margin in screen pixels.
    var inset: Int { Int(Self.margin * (window?.backingScaleFactor ?? 1)) }

    /// The photo's own size.
    private var full: CGSize? {
        guard let info = shown, info.full_width > 0 else { return nil }
        return CGSize(width: Int(info.full_width), height: Int(info.full_height))
    }

    /// As large as the photo is shown: never larger than it is.
    private var target: CGSize? {
        guard let full else { return nil }
        if center != nil { return full }
        let margin = shown?.uncropped ?? false ? 2 * inset : 0
        let scale = min(1, Double(reported.0 - margin) / full.width, Double(reported.1 - margin) / full.height)
        return CGSize(width: full.width * scale, height: full.height * scale)
    }

    /// Where the photo's corner is if it is this large, as the engine places it.
    private func corner(_ size: CGSize) -> CGPoint {
        func start(_ size: Double, _ view: Int, _ middle: Double) -> Double {
            if size <= Double(view) { return ((Double(view) - size) / 2).rounded(.down) }
            return -min(max((size * middle - Double(view / 2)).rounded(.towardZero), 0), size - Double(view))
        }
        let middle = center ?? CGPoint(x: 0.5, y: 0.5)
        return CGPoint(x: start(size.width, reported.0, middle.x), y: start(size.height, reported.1, middle.y))
    }

    /// So that the view shows no more than the photo has.
    private func limited(_ center: CGPoint) -> CGPoint {
        guard let full else { return CGPoint(x: min(max(center.x, 0), 1), y: min(max(center.y, 0), 1)) }
        func limit(_ c: Double, _ view: Int, _ size: Double) -> Double {
            let half = Double(view) / 2 / size
            return half >= 0.5 ? 0.5 : min(max(c, half), 1 - half)
        }
        return CGPoint(x: limit(center.x, reported.0, full.width), y: limit(center.y, reported.1, full.height))
    }

    /// The place in the photo, from 0 to 1, that is under this point of the view.
    func place(at point: CGPoint) -> CGPoint? { anyPlace(at: point).flatMap { (0...1).contains($0.x) && (0...1).contains($0.y) ? $0 : nil } }

    /// The same, also next to the photo.
    func anyPlace(at point: CGPoint) -> CGPoint? {
        guard let target, let scale = window?.backingScaleFactor else { return nil }
        let corner = corner(target)
        return CGPoint(x: (point.x * scale - corner.x) / target.width, y: (point.y * scale - corner.y) / target.height)
    }

    /// The other way round.
    func point(of place: CGPoint) -> CGPoint? {
        guard let target, let scale = window?.backingScaleFactor else { return nil }
        let corner = corner(target)
        return CGPoint(x: (corner.x + place.x * target.width) / scale, y: (corner.y + place.y * target.height) / scale)
    }

    /// Where the whole photo lies in the view, also what is outside of it.
    var photoFrame: CGRect? {
        guard let corner = point(of: .zero), let end = point(of: CGPoint(x: 1, y: 1)) else { return nil }
        return CGRect(x: corner.x, y: corner.y, width: end.x - corner.x, height: end.y - corner.y)
    }

    /// If all that is on screen is as sharp as it gets.
    var isSharp: Bool {
        guard let newest, !newest.info.reduced else { return false }
        return center == nil ? newest.isWhole : newest.isFull
    }

    // MARK: drawing

    /// - Parameter copy: receives what was drawn, for the self-test
    func draw(copy: ((MTLBuffer, Int, Int) -> Void)? = nil) {
        guard window != nil, reported.0 > 0, let drawable = metal.nextDrawable(), let commands = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        let gray = 0.01096 // #1b1b1b in linear light, as around it
        pass.colorAttachments[0].clearColor = MTLClearColor(red: gray, green: gray, blue: gray, alpha: 1)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        let marks = showsClipping ? Self.marks : [.zero, .zero]
        encoder.setFragmentBytes(marks, length: MemoryLayout<SIMD4<Float>>.stride * marks.count, index: 0)
        let zoomed = center != nil
        let pictures = zoomed ? [whole, newest.flatMap { $0.isFull ? $0 : nil }] : [whole ?? newest]
        for picture in pictures.compactMap({ $0 }) { draw(picture, encoder) }
        encoder.endEncoding()

        if let copy, let blit = commands.makeBlitCommandEncoder() {
            let width = drawable.texture.width, height = drawable.texture.height
            if let buffer = device.makeBuffer(length: width * height * 8, options: .storageModeShared) {
                blit.copy(from: drawable.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                          sourceSize: MTLSize(width: width, height: height, depth: 1), to: buffer,
                          destinationOffset: 0, destinationBytesPerRow: width * 8, destinationBytesPerImage: width * height * 8)
                commands.addCompletedHandler { _ in DispatchQueue.main.async { copy(buffer, width, height) } }
            }
            blit.endEncoding()
        }
        if let frame = picture, let onShown {
            drawable.addPresentedHandler { shown in
                let time = shown.presentedTime
                DispatchQueue.main.async { onShown(frame, time) }
            }
        }
        commands.addCompletedHandler { _ in withExtendedLifetime(pictures) {} } // the GPU reads their memory
        commands.present(drawable)
        commands.commit()
    }

    private func draw(_ picture: Picture, _ encoder: MTLRenderCommandEncoder) {
        guard let target else { return }
        let info = picture.info, own = CGSize(width: Double(info.whole_width), height: Double(info.whole_height))
        // on whole pixels, one for one, if it was made for this size
        let isExact = abs(own.width - target.width) < 3 && abs(own.height - target.height) < 3
        let size = isExact ? own : target
        let scale = CGSize(width: size.width / own.width, height: size.height / own.height), corner = corner(size)
        let left = corner.x + Double(info.left) * scale.width, top = corner.y + Double(info.top) * scale.height
        let width = Double(info.shown_width) * scale.width, height = Double(info.shown_height) * scale.height
        let view = (width: Double(reported.0), height: Double(reported.1))
        var box = SIMD4<Float>(Float(left / view.width * 2 - 1), Float(1 - top / view.height * 2),
                               Float((left + width) / view.width * 2 - 1), Float(1 - (top + height) / view.height * 2))
        encoder.setVertexBytes(&box, length: MemoryLayout.size(ofValue: box), index: 0)
        encoder.setFragmentTexture(picture.texture, index: 0)
        encoder.setFragmentSamplerState(isExact && !info.reduced ? sharp : smooth, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    // MARK: mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isInteractive }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard isInteractive else { return }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        onHover?(place(at: point))
        guard let tool else { return }
        tool.hovered(at: point)
        ((onPick == nil ? tool.cursor(at: point) : nil) ?? usualCursor).set()
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(nil)
        tool?.hovered(at: nil)
    }

    private var usualCursor: NSCursor { onPick != nil ? .crosshair : center != nil ? .openHand : .arrow }
    override func resetCursorRects() { if usualCursor != .arrow { addCursorRect(bounds, cursor: usualCursor) } }

    /// 100 % with this point staying where it is, or back.
    func toggleZoom(at point: CGPoint? = nil) {
        guard let full, let scale = window?.backingScaleFactor, center == nil else { return look(at: nil) }
        let middle = CGPoint(x: bounds.midX, y: bounds.midY), point = point ?? middle
        let place = place(at: point) ?? CGPoint(x: 0.5, y: 0.5)
        look(at: CGPoint(x: place.x - (point.x - middle.x) * scale / full.width, y: place.y - (point.y - middle.y) * scale / full.height))
    }

    private func pan(_ x: Double, _ y: Double) {
        guard let center, let full, let scale = window?.backingScaleFactor, x != 0 || y != 0 else { return }
        look(at: CGPoint(x: center.x - x * scale / full.width, y: center.y - y * scale / full.height))
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractive else { return super.mouseDown(with: event) }
        dragged = false
        onTouched()
        isTooling = onPick == nil && tool?.pressed(at: convert(event.locationInWindow, from: nil), event) ?? false
    }

    override func mouseDragged(with event: NSEvent) {
        guard isInteractive else { return }
        if isTooling { tool?.dragged(to: convert(event.locationInWindow, from: nil), event); return }
        if abs(event.deltaX) + abs(event.deltaY) > 0 { dragged = true }
        pan(event.deltaX, event.deltaY)
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if isTooling {
            isTooling = false
            tool?.released(at: point, event)
            return
        }
        guard isInteractive, !dragged else { return }
        if let onPick { place(at: point).map(onPick) } else { toggleZoom(at: point) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard isInteractive else { return super.scrollWheel(with: event) }
        let factor = event.hasPreciseScrollingDeltas ? 1.0 : 10.0
        pan(event.scrollingDeltaX * factor, event.scrollingDeltaY * factor)
    }

    /// There are only two sizes: a pinch goes from one to the other.
    override func magnify(with event: NSEvent) {
        guard isInteractive, event.phase != .ended, abs(event.magnification) > 0.01, (event.magnification > 0) == (center == nil) else { return }
        toggleZoom(at: convert(event.locationInWindow, from: nil))
    }
}
