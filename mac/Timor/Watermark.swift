/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import CoreText

/// A text or a picture on top of exported photos, as a name or a logo.
struct Watermark: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable { case text, picture }

    var id = UUID()
    var name = "My watermark"
    var kind = Kind.text
    var text = ""
    /// The name of a family, as in the font menu; empty for the system's own.
    var font = ""
    var isBold = false
    /// sRGB, as 0xffffff.
    var color = 0xffffff
    /// The name of a file in the folder for watermarks.
    var file: String?
    /// From 0 at the top left to 8 at the bottom right, row by row.
    var place = 8
    /// Its height, and how far it is from the photo's edges, in percent of the photo's short edge.
    var size = 4, margin = 3
    var opacity = 70

    static let places = ["Top left", "Top", "Top right", "Left", "Middle", "Right", "Bottom left", "Bottom", "Bottom right"]

    var isEmpty: Bool { kind == .text ? text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : file == nil }

    /// Why it can't be used, for the queue.
    func problem(in folder: String) -> String? {
        guard kind == .picture, let file else { return nil }
        return NSImage(contentsOfFile: folder + "/" + file)?.isValid == true ? nil : "the watermark’s picture is not there"
    }

    // MARK: drawing it

    /// sRGB, 8 bits, RGBA, multiplied by alpha, the first row at the top. Whoever gets it frees the pixels.
    struct Stamp {
        let pixels: UnsafeMutableRawPointer, width: Int, height: Int
        /// Where it goes in the photo, from the top left.
        let x: Int, y: Int
    }

    /// For a photo of this size. nil if there is nothing to draw. Any thread.
    func stamp(width: Int, height: Int, folder: String) -> Stamp? {
        guard !isEmpty, width > 0, height > 0 else { return nil }
        let short = Double(min(width, height)), gap = (short * Double(margin) / 100).rounded()
        let most = max(1, Double(width) - 2 * gap) // no wider than this
        return kind == .text ? textStamp(short, gap, most, width, height) : pictureStamp(short, gap, most, width, height, folder)
    }

    private func textStamp(_ short: Double, _ gap: Double, _ most: Double, _ width: Int, _ height: Int) -> Stamp? {
        // as large as its capitals and what hangs below them, whatever else a font allows room for
        let base = Self.font(font, isBold, 100), words = text.replacingOccurrences(of: "\n", with: " ")
        func line(_ font: NSFont) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)]))
        }
        func extent(_ line: CTLine, _ font: NSFont) -> CGRect {
            let drawn = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            return drawn.isNull ? .zero : drawn.union(CGRect(x: drawn.minX, y: font.descender, width: drawn.width, height: font.capHeight - font.descender))
        }
        let first = extent(line(base), base)
        guard first.width > 0, first.height > 0 else { return nil }
        let scale = min(short * Double(size) / 100 / (base.capHeight - base.descender), most / first.width)
        let real = Self.font(font, isBold, max(1, 100 * scale)), whole = line(real), box = extent(whole, real)
        let w = Int(box.width.rounded(.up)) + 2, h = Int(box.height.rounded(.up)) + 2
        return draw(w, h, gap, width, height) { context in
            // the color is set here: a line's own would not follow the context's alpha
            context.setFillColor(Self.color(color))
            context.setTextDrawingMode(.fill)
            for run in CTLineGetGlyphRuns(whole) as! [CTRun] {
                let attributes = CTRunGetAttributes(run) as! [CFString: Any]
                guard let value = attributes[kCTFontAttributeName] else { continue }
                let font = value as! CTFont, count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count), places = [CGPoint](repeating: .zero, count: count)
                CTRunGetGlyphs(run, CFRange(), &glyphs)
                CTRunGetPositions(run, CFRange(), &places)
                for k in places.indices { places[k].x += 1 - box.minX; places[k].y += 1 - box.minY }
                CTFontDrawGlyphs(font, glyphs, places, count, context)
            }
        }
    }

    private func pictureStamp(_ short: Double, _ gap: Double, _ most: Double, _ width: Int, _ height: Int, _ folder: String) -> Stamp? {
        guard let file, let image = NSImage(contentsOfFile: folder + "/" + file), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(short * Double(size) / 100 / image.size.height, most / image.size.width)
        let w = max(1, Int((image.size.width * scale).rounded())), h = max(1, Int((image.size.height * scale).rounded()))
        return draw(w, h, gap, width, height) { context in
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: CGRect(x: 0, y: 0, width: w, height: h), from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func draw(_ w: Int, _ h: Int, _ gap: Double, _ width: Int, _ height: Int, _ body: (CGContext) -> Void) -> Stamp? {
        guard w <= 30_000, h <= 30_000, let space = CGColorSpace(name: CGColorSpace.sRGB), let pixels = calloc(w * h, 4) else { return nil }
        guard let context = CGContext(data: pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { free(pixels); return nil }
        context.setAlpha(Double(opacity) / 100)
        // what overlaps inside the mark must not shine through itself
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        body(context)
        context.endTransparencyLayer()
        context.flush()
        let column = place % 3, row = place / 3, rest = (x: width - w, y: height - h), gap = Int(gap)
        return Stamp(pixels: pixels, width: w, height: h, x: column == 0 ? gap : column == 1 ? rest.x / 2 : rest.x - gap,
                     y: row == 0 ? gap : row == 1 ? rest.y / 2 : rest.y - gap)
    }

    private static func font(_ family: String, _ isBold: Bool, _ size: Double) -> NSFont {
        let weight = isBold ? 9 : 5, traits: NSFontTraitMask = isBold ? .boldFontMask : []
        if !family.isEmpty, let font = NSFontManager.shared.font(withFamily: family, traits: traits, weight: weight, size: size) { return font }
        return .systemFont(ofSize: size, weight: isBold ? .bold : .regular)
    }

    static func color(_ color: Int) -> CGColor {
        CGColor(srgbRed: Double(color >> 16 & 255) / 255, green: Double(color >> 8 & 255) / 255, blue: Double(color & 255) / 255, alpha: 1)
    }
    static func number(_ color: CGColor) -> Int? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let parts = color.converted(to: space, intent: .relativeColorimetric, options: nil)?.components,
              parts.count >= 3 else { return nil }
        return parts.prefix(3).reduce(0) { $0 << 8 | Int((min(max($1, 0), 1) * 255).rounded()) }
    }
}

extension Watermark.Stamp {
    /// For a preview. It takes the pixels.
    func image() -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let data = CGDataProvider(dataInfo: nil, data: pixels, size: 4 * width * height, releaseData: { _, data, _ in free(UnsafeMutableRawPointer(mutating: data)) })
        else { free(pixels); return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * width, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

extension Watermark {
    /// Watermarks from an older version of the app do not have everything.
    init(from decoder: Swift.Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func take<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws { value = try values.decodeIfPresent(T.self, forKey: key) ?? value }
        self.init()
        try take(.id, &id); try take(.name, &name); try take(.kind, &kind); try take(.text, &text); try take(.font, &font); try take(.isBold, &isBold)
        try take(.color, &color); try take(.place, &place); try take(.size, &size); try take(.margin, &margin); try take(.opacity, &opacity)
        file = try values.decodeIfPresent(String.self, forKey: .file)
    }
}
