/*
    Timor test app: one photo, one slider.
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

/// Draws the engine's pictures with Metal.
///
/// The layer takes linear light with BT.2020 primaries, where 1.0 is the
/// screen's normal white. macOS converts that to the screen's own colours and
/// shows values above 1.0 as HDR where the screen can. darktable's own Mac
/// window does the same (src/gui/presenter_quartz.m).
final class PhotoView: NSView {
    /// The size to render for, in screen pixels.
    var onSize: (Int, Int) -> Void = { _, _ in }
    /// A picture reached the screen at this time (CACurrentMediaTime's clock).
    var onShown: ((Frame, CFTimeInterval) -> Void)?

    private(set) var picture: Frame?
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let sharp: MTLSamplerState, smooth: MTLSamplerState
    private var texture: MTLTexture?
    private var reported = (0, 0)
    private let metal = CAMetalLayer()

    private static let shaders = """
        #include <metal_stdlib>
        using namespace metal;
        struct Corner { float4 position [[position]]; float2 at; };
        vertex Corner corner(uint i [[vertex_id]], constant float4 &box [[buffer(0)]]) {
            const float2 at = float2(i & 1, i >> 1);
            return { float4(mix(box.xy, box.zw, at), 0, 1), at };
        }
        fragment float4 colour(Corner in [[stage_in]], texture2d<float> picture [[texture(0)]],
                               sampler reader [[sampler(0)]]) {
            return float4(picture.sample(reader, in.at).rgb, 1);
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
        layer = metal
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        sizeChanged()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sizeChanged()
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
        onSize(size.0, size.1)
        draw()
    }

    func show(_ frame: Frame) {
        let info = frame.info
        // the engine's memory is used as it is, without a copy
        let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Int(info.width),
                                                             height: Int(info.height), mipmapped: false)
        shape.storageMode = .shared
        shape.usage = .shaderRead
        texture = device.makeBuffer(bytesNoCopy: UnsafeMutableRawPointer(mutating: info.pixels),
                                    length: info.length, options: .storageModeShared,
                                    deallocator: nil)?
            .makeTexture(descriptor: shape, offset: 0, bytesPerRow: info.bytes_per_row)
        picture = frame
        draw()
    }

    func clear() {
        picture = nil
        texture = nil
        draw()
    }

    /// - Parameter copy: receives what was drawn, for the self-test
    func draw(copy: ((MTLBuffer, Int, Int) -> Void)? = nil) {
        guard reported.0 > 0, let drawable = metal.nextDrawable(), let commands = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.03, green: 0.03, blue: 0.03, alpha: 1)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let frame = picture
        if let frame, let texture {
            let size = metal.drawableSize, info = frame.info
            // in the middle, on whole pixels; smaller if the window just shrank
            let fit = min(1, size.width / Double(info.shown_width), size.height / Double(info.shown_height))
            let width = (Double(info.shown_width) * fit).rounded(), height = (Double(info.shown_height) * fit).rounded()
            let left = ((size.width - width) / 2).rounded(.down), top = ((size.height - height) / 2).rounded(.down)
            var box = SIMD4<Float>(Float(left / size.width * 2 - 1), Float(1 - top / size.height * 2),
                                   Float((left + width) / size.width * 2 - 1), Float(1 - (top + height) / size.height * 2))
            let exact = Int(width) == texture.width && Int(height) == texture.height
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(&box, length: MemoryLayout.size(ofValue: box), index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentSamplerState(exact ? sharp : smooth, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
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
        if let frame, let onShown {
            drawable.addPresentedHandler { shown in
                let time = shown.presentedTime
                DispatchQueue.main.async { onShown(frame, time) }
            }
        }
        commands.addCompletedHandler { _ in withExtendedLifetime(frame) {} } // the GPU reads its memory
        commands.present(drawable)
        commands.commit()
    }
}
