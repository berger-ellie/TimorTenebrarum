/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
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
    /// False if the file has another name by now. Then it is asked for again.
    var isUpToDate: (Photo) -> Bool = { _ in true }

    private struct Entry {
        var picture: Picture
        var bytes: Int
        var used: Int
    }

    private var entries: [Int32: Entry] = [:]
    private(set) var bytes = 0, clock = 0
    private let queue = WorkQueue()
    // some cores stay free for the window and for an import
    private let workers = max(2, ProcessInfo.processInfo.activeProcessorCount - 4)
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
        let missing = photos.filter { (entries[$0.id] == nil || stale.contains($0.id)) && !rendering.contains($0.id) }
        let pixels = pixels
        // the camera knows nothing of the user's changes
        for photo in missing where photo.edited { askEngine(photo.id) }
        queue.want(missing.filter { !$0.edited }, limit: workers) { Decoder.picture(of: $0, pixels: pixels) }
            done: { [weak self] photo, result in self?.loaded(photo, result) }
    }

    /// The photo looks different now. The old picture stays until the new one is there.
    func renew(_ photo: Photo) {
        stale.insert(photo.id)
        if rendering.contains(photo.id) { late[photo.id] = photo } else if photo.edited { askEngine(photo.id) } else { onStale() }
    }
    /// The same for many: only those that somebody looks at are made at once.
    func renew(_ photos: [Photo]) {
        for photo in photos {
            stale.insert(photo.id)
            if rendering.contains(photo.id) { late[photo.id] = photo }
        }
        onStale()
    }
    /// A new version of a photo looks like that one until it is changed.
    func copy(_ id: Int32, to new: Int32) {
        guard let entry = entries[id], case .image = entry.picture else { return }
        let isOld = stale.contains(id) || rendering.contains(id)
        keep(new, entry.picture)
        if isOld { stale.insert(new) }
    }
    /// Pictures that show the photo as it was, and what changed while the engine made one.
    private var stale: Set<Int32> = [], late: [Int32: Photo] = [:]
    /// Somebody has to ask again for what is on screen.
    var onStale: () -> Void = {}

    /// Photos whose files were not found may be there now.
    func forgetProblems() {
        for (id, entry) in entries { if case .problem = entry.picture { entries[id] = nil } }
    }

    private func loaded(_ photo: Photo, _ result: Decoder.Result) {
        switch result {
        case .image(let image):
            keep(photo.id, .image(image))
            if max(image.width, image.height) < pixels / 2, photo.isRaw { askEngine(photo.id) }
        case .noPreview:
            askEngine(photo.id)
        case .missing:
            guard isUpToDate(photo) else { return }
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
        if let photo = late.removeValue(forKey: id) {
            if !photo.edited { return onStale() } // the camera's picture is right again
            askEngine(id)
        }
        if let image { keep(id, .image(image)) } else if entries[id] == nil { keep(id, .problem("Can’t be shown")) }
        onLoaded([id])
    }

    private func keep(_ id: Int32, _ picture: Picture) {
        clock += 1
        stale.remove(id)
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
