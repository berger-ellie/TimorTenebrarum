/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import CoreVideo
import ImageIO
@preconcurrency import IOSurface
import VideoToolbox

/// A large picture in memory that the screen shows without a copy.
struct Picture {
    let surface: IOSurfaceRef
    /// How it has to be turned, as in EXIF. The size is from before that.
    let turn: Int
    var width: Int { IOSurfaceGetWidth(surface) }
    var height: Int { IOSurfaceGetHeight(surface) }
    var longer: Int { max(width, height) }
    var bytes: Int { IOSurfaceGetAllocSize(surface) }
}

/// The large pictures for Single, Compare and Survey. The camera's own picture
/// comes first. If it is smaller than the photo and that matters for what is
/// on screen, the engine makes one at full size.
@MainActor
final class Pictures {
    enum Detail {
        case loading, all
        case problem(String)
    }

    struct Shot {
        /// Made for the size of the view, and as large as there is.
        var small: Picture?, large: Picture?, peaking: Picture?, clipping: Picture?
        var detail = Detail.loading
        /// The large one is the engine's, or as large as the photo.
        var isComplete = false
        /// There is nothing in the file to show.
        fileprivate var isEmpty = false
        var isMissing: Bool { isEmpty && small == nil }
        fileprivate var used = 0
        /// How large the photo is with its edits, once the engine has made it: it may be cropped.
        var finished: CGSize?
    }

    /// The longer side of the views, in screen pixels.
    private var viewPixels = 2000
    /// What to paint over the photos.
    struct Marks: Equatable { var peaking = false, clipping = false }
    var marks = Marks() { didSet { if marks != oldValue { update() } } }
    /// Somebody looks closely, so the next photos should be ready for that too.
    var isZoomed = false { didSet { if isZoomed != oldValue { update() } } }
    var renderFull: ([Int32]) -> Void = { _ in }
    var onChange: (Int32) -> Void = { _ in }

    /// Pictures that are not on screen stay as long as they fit into this.
    private let limit = 450 << 20

    private var shots: [Int32: Shot] = [:]
    private var clock = 0
    private var shown: [Photo] = [], ahead: [Photo] = []
    /// Photos on screen that need more detail than the camera's picture has.
    private var short: Set<Int32> = []
    private var asked: [Int32] = []
    private var pause: DispatchWorkItem?
    private let queue = WorkQueue()

    subscript(id: Int32) -> Shot? { shots[id] }

    /// What is on screen, and what probably comes next.
    func want(_ shown: [Photo], ahead: [Photo]) {
        self.shown = shown
        self.ahead = ahead
        short.formIntersection(shown.map(\.id))
        update()
    }

    /// A view shows more pixels than the picture has, or does no longer.
    func needsMore(_ id: Int32, _ needed: Bool) {
        guard needed != short.contains(id), !needed || shown.contains(where: { $0.id == id }) else { return }
        if needed { short.insert(id) } else { short.remove(id) }
        askEngine()
    }

    func setView(_ pixels: Int) {
        guard abs(pixels - viewPixels) > viewPixels / 10 else { return }
        viewPixels = pixels
        DispatchQueue.main.async { self.update() } // this comes from the middle of a layout
    }

    /// Many large ones at once only while they are needed.
    private var keepsLarge: Bool { shown.count <= 8 || isZoomed }

    func forgetAll() {
        guard !shots.isEmpty || !shown.isEmpty else { return }
        shown = []; ahead = []
        update()
        shots = [:]
    }

    /// The photo looks different now.
    func forget(_ id: Int32) {
        shots[id] = nil
        asked.removeAll { $0 == id }
    }

    private func update() {
        clock += 1
        // the camera knows nothing of the user's changes: these wait for the engine
        for photo in shown + ahead where photo.edited && shots[photo.id] == nil { shots[photo.id] = Shot() }
        for photo in shown + ahead { shots[photo.id]?.used = clock }
        let pixels = viewPixels, marks = marks
        let missing = (shown + ahead).filter { photo in
            guard let shot = shots[photo.id] else { return true }
            if photo.edited, shot.large == nil { return false }
            if case .problem = shot.detail, shot.small == nil { return false }
            if shot.isEmpty { return false }
            // a view of another size needs another small one
            let fits = shot.small.map { abs(log2(Double($0.longer) / Double(min(pixels, max(shot.large?.longer ?? pixels, 1))))) < 0.6 }
            return shot.large == nil && (keepsLarge || shot.small == nil) || fits == false
                || marks.peaking && shot.peaking == nil || marks.clipping && shot.clipping == nil
        }
        let known = shots.compactMapValues { $0.isComplete ? $0.large : nil }
        queue.want(missing, limit: 3) { photo in
            Decoder.shot(of: photo, pixels: pixels, marks: marks, large: known[photo.id])
        } done: { [weak self] photo, result in
            guard let self else { return }
            loaded(photo, result)
            if viewPixels != pixels || self.marks != marks { update() } // changed meanwhile
        }
        askEngine()
        clean()
    }

    /// False if the file has another name by now. Then it is asked for again.
    var isUpToDate: (Photo) -> Bool = { _ in true }

    /// Photos whose files were not found may be there now.
    func forgetProblems() {
        for (id, shot) in shots { if case .problem = shot.detail, shot.small == nil { shots[id] = nil } }
    }

    private func loaded(_ photo: Photo, _ new: Decoder.Shot) {
        if new.problem != nil, !isUpToDate(photo) { return }
        var shot = shots[photo.id] ?? Shot()
        // the engine's picture may have come in the meantime
        if shot.isComplete, !new.isComplete, shot.large != nil { return }
        shot.small = new.small ?? shot.small
        shot.large = new.large ?? shot.large
        shot.peaking = new.peaking ?? shot.peaking
        shot.clipping = new.clipping ?? shot.clipping
        shot.isComplete = new.isComplete
        shot.isEmpty = new.large == nil
        shot.used = clock
        if let problem = new.problem { shot.detail = .problem(problem) }
        else if new.isComplete { shot.detail = .all }
        else if case .problem = shot.detail {} // the engine has tried already
        else { shot.detail = .loading }
        shots[photo.id] = shot
        onChange(photo.id)
        askEngine()
        clean()
    }

    /// Only for photos that stay on screen for a moment: it takes a second.
    private func askEngine() {
        let edited = Set((shown + ahead).filter(\.edited).map(\.id))
        let wanted = shown.map(\.id).filter { id in
            guard short.contains(id) || edited.contains(id), let shot = shots[id], !shot.isComplete, case .loading = shot.detail else { return false }
            return true
        } + ahead.prefix(2).map(\.id).filter { id in
            // the camera's picture is there, but not large enough
            guard let shot = shots[id], !shot.isComplete, case .loading = shot.detail else { return false }
            return edited.contains(id) || isZoomed || marks.peaking || (shot.large?.longer ?? 0) < viewPixels / 2
        }
        guard wanted != asked else { return }
        asked = wanted
        pause?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.renderFull(wanted) }
        pause = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (wanted.isEmpty ? 0 : 0.2), execute: work)
    }

    func rendered(_ id: Int32, _ surface: IOSurfaceRef?) {
        asked.removeAll { $0 == id }
        guard let surface else {
            shots[id, default: Shot()].detail = .problem(shots[id]?.small == nil ? "This photo can’t be shown" : "Full detail can’t be loaded")
            return onChange(id)
        }
        let pixels = viewPixels, marks = marks
        DispatchQueue.global(qos: .userInitiated).async {
            let large = Decoder.compact(surface) ?? Picture(surface: surface, turn: 1)
            let shot = Decoder.finish(large, pixels: pixels, marks: marks, isComplete: true)
            DispatchQueue.main.async {
                self.shots[id] = Shot(small: shot.small, large: shot.large, peaking: shot.peaking, clipping: shot.clipping, detail: .all, isComplete: true,
                                      used: self.clock, finished: CGSize(width: large.width, height: large.height))
                self.onChange(id)
                self.clean()
            }
        }
    }

    private func bytes(_ shot: Shot) -> Int { [shot.small, shot.large, shot.peaking, shot.clipping].reduce(0) { $0 + ($1?.bytes ?? 0) } }
    var bytes: Int { shots.values.reduce(0) { $0 + bytes($1) } }

    private func clean() {
        if !keepsLarge { for (id, shot) in shots where shot.small != nil && shot.large != nil { shots[id]!.large = nil } }
        var total = bytes
        let pinned = Set(shown.map(\.id))
        for (id, shot) in shots.sorted(by: { $0.value.used < $1.value.used }) where total > limit && !pinned.contains(id) {
            total -= bytes(shot)
            shots[id] = nil
        }
    }
}

/// Photos waiting for a few background threads. A new list replaces the old one.
final class WorkQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [Photo] = [], next = 0, busy: Set<Int32> = [], workers = 0
    private var work: ((Photo) -> () -> Void)?
    private let threads = DispatchQueue(label: "pictures", qos: .userInitiated, attributes: .concurrent)

    func want<Result>(_ photos: [Photo], limit: Int, work: @escaping (Photo) -> Result, done: @escaping @MainActor (Photo, Result) -> Void) {
        lock.withLock {
            waiting = photos.filter { !busy.contains($0.id) }
            next = 0
            self.work = { photo in
                let result = work(photo)
                return { MainActor.assumeIsolated { done(photo, result) } }
            }
            while workers < min(limit, waiting.count) {
                workers += 1
                threads.async { self.run() }
            }
        }
    }

    private func take() -> (Photo, (Photo) -> () -> Void)? {
        lock.withLock {
            guard next < waiting.count, let work else { workers -= 1; return nil }
            next += 1
            busy.insert(waiting[next - 1].id)
            return (waiting[next - 1], work)
        }
    }

    private func run() {
        while let (photo, work) = take() {
            let finish = autoreleasepool { work(photo) }
            DispatchQueue.main.async {
                self.lock.withLock { _ = self.busy.remove(photo.id) }
                finish()
            }
        }
    }
}

extension Decoder {
    struct Shot {
        var small: Picture?, large: Picture?, peaking: Picture?, clipping: Picture?
        var isComplete = false
        var problem: String?
    }

    /// Everything there is without the engine. If the large one is known, only
    /// what is made from it.
    static func shot(of photo: Photo, pixels: Int, marks: Pictures.Marks, large known: Picture?) -> Shot {
        if let known { return finish(known, pixels: pixels, marks: marks, isComplete: true) }
        guard FileManager.default.isReadableFile(atPath: photo.path) else { return Shot(problem: "File not found") }
        guard let large = camera(photo) else { return Shot() }
        // cameras cut a few pixels off
        let isComplete = !photo.isRaw || large.longer >= max(photo.width, photo.height) * 9 / 10
        return finish(large, pixels: pixels, marks: marks, isComplete: isComplete)
    }

    static func finish(_ large: Picture, pixels: Int, marks: Pictures.Marks, isComplete: Bool) -> Shot {
        Shot(small: large.longer > pixels * 5 / 4 ? scaled(large, pixels) ?? large : large, large: large,
             peaking: marks.peaking ? Peaking.picture(large) : nil, clipping: marks.clipping ? ClippingMarks.picture(large) : nil, isComplete: isComplete)
    }

    private static func camera(_ photo: Photo) -> Picture? {
        let data = photo.isRaw ? Engine.preview(photo.path, atLeast: 1_000_000)
            : try? Data(contentsOf: URL(fileURLWithPath: photo.path), options: .mappedIfSafe)
        // nothing is decoded yet: this only reads the beginning
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        var turn = photo.orientation
        if !photo.isRaw {
            let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            turn = info?[kCGImagePropertyOrientation] as? Int ?? 1
        } else if turn >= 5, photo.width > photo.height, image.height > image.width {
            turn = 1 // some cameras save the preview upright already
        }
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        if data.starts(with: [0xff, 0xd8]), image.colorSpace?.model != .cmyk,
           let surface = jpeg(data, image.width, image.height, space) {
            return Picture(surface: surface, turn: turn)
        }
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        guard let surface = Engine.surface(width: image.width, height: image.height, p3) else { return nil }
        IOSurfaceLock(surface, [], nil)
        defer { IOSurfaceUnlock(surface, [], nil) }
        guard let context = CGContext(data: IOSurfaceGetBaseAddress(surface), width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: IOSurfaceGetBytesPerRow(surface), space: p3,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Picture(surface: surface, turn: turn)
    }

    /// The Mac's own JPEG hardware: 20 to 40 ms for a whole photo, and the
    /// result takes 1.5 bytes a pixel instead of 4.
    private static func jpeg(_ data: Data, _ width: Int, _ height: Int, _ space: CGColorSpace) -> IOSurfaceRef? {
        var format: CMVideoFormatDescription?, result: CVPixelBuffer?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_JPEG, width: Int32(width), height: Int32(height),
                                       extensions: nil, formatDescriptionOut: &format)
        guard let format else { return nil }
        data.withUnsafeBytes { bytes in
            var block: CMBlockBuffer?, sample: CMSampleBuffer?, session: VTDecompressionSession?, size = data.count
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: UnsafeMutableRawPointer(mutating: bytes.baseAddress),
                                               blockLength: size, blockAllocator: kCFAllocatorNull, customBlockSource: nil,
                                               offsetToData: 0, dataLength: size, flags: 0, blockBufferOut: &block)
            CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                      sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
                                      sampleSizeArray: &size, sampleBufferOut: &sample)
            VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                         imageBufferAttributes: attributes(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange),
                                         outputCallback: nil, decompressionSessionOut: &session)
            guard let session, let sample else { return }
            VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
                if status == noErr { result = image }
            }
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
        }
        return result.flatMap { tagged($0, space) }
    }

    private static func attributes(_ format: OSType) -> CFDictionary {
        [kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
    }

    /// Without its color space the screen would take it for a film.
    private static func tagged(_ buffer: CVPixelBuffer, _ space: CGColorSpace) -> IOSurfaceRef? {
        guard let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue(), let profile = space.copyPropertyList() else { return nil }
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, profile)
        return surface
    }

    private static func transfer(_ picture: Picture, _ width: Int, _ height: Int) -> Picture? {
        var from: Unmanaged<CVPixelBuffer>?, to: CVPixelBuffer?, session: VTPixelTransferSession?
        CVPixelBufferCreateWithIOSurface(nil, picture.surface, nil, &from)
        CVPixelBufferCreate(nil, width & ~1, height & ~1, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                            attributes(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange), &to)
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
        guard let from = from?.takeRetainedValue(), let to, let session else { return nil }
        VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DownsamplingMode, value: kVTDownsamplingMode_Average)
        guard VTPixelTransferSessionTransferImage(session, from: from, to: to) == noErr,
              let surface = CVPixelBufferGetIOSurface(to)?.takeUnretainedValue() else { return nil }
        if let profile = IOSurfaceCopyValue(picture.surface, kIOSurfaceColorSpace) {
            IOSurfaceSetValue(surface, kIOSurfaceColorSpace, profile)
        }
        return Picture(surface: surface, turn: picture.turn)
    }

    static func scaled(_ picture: Picture, _ longer: Int) -> Picture? {
        let factor = Double(longer) / Double(picture.longer)
        return transfer(picture, Int(Double(picture.width) * factor), Int(Double(picture.height) * factor))
    }

    /// An engine picture in the format that takes less memory.
    static func compact(_ surface: IOSurfaceRef) -> Picture? {
        let picture = Picture(surface: surface, turn: 1)
        return transfer(picture, picture.width, picture.height)
    }
}

/// Marks what is sharp: places where the brightness changes from one pixel to
/// the next. Looks at every pixel of the large picture, so that a photo that is
/// only sharp when it is small does not count.
enum Peaking {
    private static let color: UInt32 = 0xff39ff5a

    static func picture(_ picture: Picture) -> Picture? {
        let from = picture.surface, width = picture.width, height = picture.height
        let block = max(1, (picture.longer + 2999) / 3000), columns = width / block, rows = height / block
        guard columns > 8, rows > 8, let to = Engine.surface(width: columns, height: rows, CGColorSpace(name: CGColorSpace.sRGB)!) else { return nil }
        IOSurfaceLock(from, .readOnly, nil)
        IOSurfaceLock(to, [], nil)
        defer { IOSurfaceUnlock(from, .readOnly, nil); IOSurfaceUnlock(to, [], nil) }
        // the brightness has a plane of its own; otherwise green is close enough
        let planar = IOSurfaceGetPlaneCount(from) > 0
        let step = planar ? 1 : 4
        let base = (planar ? IOSurfaceGetBaseAddressOfPlane(from, 0) : IOSurfaceGetBaseAddress(from) + 1).assumingMemoryBound(to: UInt8.self)
        let stride = planar ? IOSurfaceGetBytesPerRowOfPlane(from, 0) : IOSurfaceGetBytesPerRow(from)
        let output = IOSurfaceGetBaseAddress(to).assumingMemoryBound(to: UInt32.self), outputRow = IOSurfaceGetBytesPerRow(to) / 4
        DispatchQueue.concurrentPerform(iterations: rows) { row in
            // two pixels at the edges have no neighbors to compare with
            func inside(_ k: Int, _ size: Int) -> Range<Int> {
                let first = min(max(k * block, 2), size - 2)
                return first..<max(first, min((k + 1) * block, size - 2))
            }
            let line = output + row * outputRow, ys = inside(row, height)
            for column in 0..<columns {
                var most: Int32 = 0
                let xs = inside(column, width)
                for y in ys {
                    let p = base + y * stride
                    for x in xs {
                        let q = p + x * step
                        let near = Int32(q[-step]) + Int32(q[step]) + Int32(q[-stride]) + Int32(q[stride])
                        let far = Int32(q[-2 * step]) + Int32(q[2 * step]) + Int32(q[-2 * stride]) + Int32(q[2 * stride])
                        // a soft edge has little of this at both distances
                        most = max(most, abs(4 * Int32(q[0]) - near) + abs(near - far) / 2)
                    }
                }
                line[column] = most > 70 ? color : 0
            }
        }
        return Picture(surface: to, turn: picture.turn)
    }
}

/// Marks what has no detail left in a picture that is finished: where one of the colors is as
/// bright as it can be, or all of them are black.
enum ClippingMarks {
    private static func pixel(_ color: CGColor) -> UInt32 {
        let parts = color.components!.map { UInt32(($0 * 255).rounded()) }
        return 0xff000000 | parts[0] << 16 | parts[1] << 8 | parts[2]
    }

    static func picture(_ picture: Picture) -> Picture? {
        let from = picture.surface, width = picture.width, height = picture.height
        let block = max(1, (picture.longer + 2999) / 3000), columns = width / block, rows = height / block
        guard columns > 0, rows > 0, let to = Engine.surface(width: columns, height: rows, CGColorSpace(name: CGColorSpace.sRGB)!) else { return nil }
        let tooBright = pixel(ClippingColor.tooBright), tooDark = pixel(ClippingColor.tooDark)
        IOSurfaceLock(from, .readOnly, nil)
        IOSurfaceLock(to, [], nil)
        defer { IOSurfaceUnlock(from, .readOnly, nil); IOSurfaceUnlock(to, [], nil) }
        let planar = IOSurfaceGetPlaneCount(from) > 1
        let base = (planar ? IOSurfaceGetBaseAddressOfPlane(from, 0) : IOSurfaceGetBaseAddress(from)).assumingMemoryBound(to: UInt8.self)
        let stride = planar ? IOSurfaceGetBytesPerRowOfPlane(from, 0) : IOSurfaceGetBytesPerRow(from)
        let tint = planar ? IOSurfaceGetBaseAddressOfPlane(from, 1).assumingMemoryBound(to: UInt8.self) : base
        let tintRow = planar ? IOSurfaceGetBytesPerRowOfPlane(from, 1) : 0
        // how brightness and tint make red, green and blue in a JPEG, in 1/1024
        let red: Int32 = 1436, blue: Int32 = 1815, green: (Int32, Int32) = (-352, -731)
        let output = IOSurfaceGetBaseAddress(to).assumingMemoryBound(to: UInt32.self), outputRow = IOSurfaceGetBytesPerRow(to) / 4
        DispatchQueue.concurrentPerform(iterations: rows) { row in
            let line = output + row * outputRow
            for column in 0..<columns {
                var bright = 0, dark = 0
                for y in row * block..<(row + 1) * block {
                    let p = base + y * stride, q = tint + y / 2 * tintRow
                    for x in column * block..<(column + 1) * block {
                        let most: Int32 // of the three colors, in 1/1024
                        if planar {
                            let level = Int32(p[x]) * 1024, cb = Int32(q[x & ~1]) - 128, cr = Int32(q[x | 1]) - 128
                            let r = level + red * cr, g = level + green.0 * cb + green.1 * cr, b = level + blue * cb
                            most = max(r, g, b)
                        } else {
                            most = Int32(max(p[4 * x], p[4 * x + 1], p[4 * x + 2])) * 1024
                        }
                        if most >= 255 * 1024 - 512 { bright += 1 } else if most <= 512 { dark += 1 }
                    }
                }
                // smaller, a place counts if at least half of it does
                let half = (block * block + 1) / 2
                line[column] = bright >= half ? tooBright : dark >= half ? tooDark : 0
            }
        }
        return Picture(surface: to, turn: picture.turn)
    }
}
