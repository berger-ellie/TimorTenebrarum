/*
    Timor: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import ImageIO
import QuartzCore

/// Small pictures for the grid. The camera's preview comes first; the engine
/// only makes one if there is none, or none large enough.
@MainActor
final class Thumbnails {
    enum Picture {
        case image(CGImage)
        case problem(String)
    }

    /// The longer side, in screen pixels. Larger than any cell needs is a waste.
    var pixels = 440
    /// How much memory the pictures may take. 200 MB are about 450 of them.
    var limit = 200 << 20
    var onLoaded: ([Int32]) -> Void = { _ in }
    var render: (_ photo: Int32, _ pixels: Int) -> Void = { _, _ in }

    private struct Entry {
        var picture: Picture
        var bytes: Int
        var used: Int
    }

    private var entries: [Int32: Entry] = [:]
    private var bytes = 0, clock = 0
    private let queue = Queue()
    private var rendering: Set<Int32> = []

    subscript(id: Int32) -> Picture? {
        guard let entry = entries[id] else { return nil }
        clock += 1
        entries[id]!.used = clock
        return entry.picture
    }

    /// Load these, the first one first. What was wanted before and has not
    /// begun is forgotten, so a fast scroll does not leave work behind.
    func want(_ photos: [Photo]) {
        let missing = photos.filter { entries[$0.id] == nil && !rendering.contains($0.id) }
        queue.want(missing, pixels: pixels) { [weak self] photo, result in self?.loaded(photo, result) }
    }

    private func loaded(_ photo: Photo, _ result: Decoder.Result) {
        switch result {
        case .image(let image):
            keep(photo.id, .image(image))
            if max(image.width, image.height) < pixels / 2, photo.isRaw { askEngine(photo.id) }
        case .noPreview:
            askEngine(photo.id)
        case .missing:
            keep(photo.id, .problem("File not found"))
        }
        onLoaded([photo.id])
    }

    private func askEngine(_ id: Int32) {
        guard rendering.insert(id).inserted else { return }
        render(id, pixels)
    }

    func rendered(_ id: Int32, _ image: CGImage?) {
        rendering.remove(id)
        if let image { keep(id, .image(image)) } else if entries[id] == nil { keep(id, .problem("Can’t be shown")) }
        onLoaded([id])
    }

    private func keep(_ id: Int32, _ picture: Picture) {
        clock += 1
        bytes -= entries[id]?.bytes ?? 0
        var size = 0
        if case .image(let image) = picture { size = image.bytesPerRow * image.height }
        entries[id] = Entry(picture: picture, bytes: size, used: clock)
        bytes += size
        guard bytes > limit else { return }
        for (id, entry) in entries.sorted(by: { $0.value.used < $1.value.used }) where bytes > limit * 9 / 10 {
            entries[id] = nil
            bytes -= entry.bytes
        }
    }

    /// Photos waiting for a worker.
    private final class Queue: @unchecked Sendable {
        typealias Answer = @MainActor (Photo, Decoder.Result) -> Void
        private let lock = NSLock()
        private var waiting: [Photo] = [], next = 0, busy: Set<Int32> = [], workers = 0
        private var pixels = 0
        private var answer: Answer = { _, _ in }
        // some cores stay free for the window and for an import
        private let most = max(2, ProcessInfo.processInfo.activeProcessorCount - 4)
        private let threads = DispatchQueue(label: "thumbnails", qos: .userInitiated, attributes: .concurrent)

        func want(_ photos: [Photo], pixels: Int, answer: @escaping Answer) {
            lock.withLock {
                waiting = photos.filter { !busy.contains($0.id) }
                next = 0
                self.pixels = pixels
                self.answer = answer
                while workers < min(most, waiting.count) {
                    workers += 1
                    threads.async { self.work() }
                }
            }
        }

        private func take() -> (Photo, Int, Answer)? {
            lock.withLock {
                guard next < waiting.count else { workers -= 1; return nil }
                next += 1
                busy.insert(waiting[next - 1].id)
                return (waiting[next - 1], pixels, answer)
            }
        }

        private func work() {
            while let (photo, pixels, answer) = take() {
                let result = autoreleasepool { Decoder.picture(of: photo, pixels: pixels) }
                DispatchQueue.main.async {
                    self.lock.withLock { _ = self.busy.remove(photo.id) }
                    answer(photo, result)
                }
            }
        }
    }
}

enum Decoder {
    enum Result {
        case image(CGImage), noPreview, missing
    }

    /// The photo's own preview, turned upright and ready for the screen.
    static func picture(of photo: Photo, pixels: Int) -> Result {
        guard FileManager.default.isReadableFile(atPath: photo.path) else { return .missing }
        var turn = photo.orientation, source: CGImageSource?
        if photo.isRaw {
            source = Engine.preview(photo.path, atLeast: pixels).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
        } else {
            source = CGImageSourceCreateWithURL(URL(fileURLWithPath: photo.path) as CFURL, nil)
            turn = 1 // the system turns ordinary pictures itself
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: pixels,
                                        kCGImageSourceCreateThumbnailWithTransform: !photo.isRaw,
                                        kCGImageSourceShouldCacheImmediately: true]
        guard let source, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return .noPreview }
        // some cameras save the preview upright already
        if turn >= 5, photo.width > photo.height, image.height > image.width { turn = 1 }
        return upright(image, turn).map { .image($0) } ?? .noPreview
    }

    private static let space = CGColorSpace(name: CGColorSpace.displayP3)!

    /// A copy in the layout the screen uses, so that showing it takes no time.
    private static func upright(_ image: CGImage, _ turn: Int) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height), swapped = turn >= 5
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let context = CGContext(data: nil, width: swapped ? image.height : image.width,
                                      height: swapped ? image.width : image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        // where the picture's axes go, with y upwards as Core Graphics has it
        let transform: CGAffineTransform = switch turn {
        case 2: .init(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case 3: .init(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 4: .init(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        case 5: .init(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w)
        case 6: .init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        case 7: .init(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: .init(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        default: .identity
        }
        context.concatenate(transform)
        context.interpolationQuality = .none // same size
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }
}
