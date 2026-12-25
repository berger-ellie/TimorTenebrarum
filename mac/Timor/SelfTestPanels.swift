/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import TimorBridge

/// Adjust's sidebar from top to bottom in many states, to be looked at: nothing may be cut off or overlap.
extension SelfTest {
    /// All that can be scrolled to, in one picture.
    private func column(_ name: String) async {
        guard let scroll = all(Track.self).first?.enclosingScrollView, let page = scroll.documentView else { return check("the sidebar is there", false) }
        await pause(0.4)
        let scale = window.backingScaleFactor, seen = scroll.contentView.bounds.size, height = page.frame.height, old = scroll.contentView.bounds.origin
        guard let context = CGContext(data: nil, width: Int(seen.width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        for top in stride(from: 0, to: height, by: seen.height) {
            let at = max(0, min(top, height - seen.height))
            scroll.contentView.scroll(to: NSPoint(x: 0, y: page.isFlipped ? at : height - seen.height - at))
            scroll.reflectScrolledClipView(scroll.contentView)
            await pause(0.25)
            guard let part = scroll.contentView.bitmapImageRepForCachingDisplay(in: scroll.contentView.bounds) else { continue }
            scroll.contentView.cacheDisplay(in: scroll.contentView.bounds, to: part)
            if let image = part.cgImage {
                context.draw(image, in: CGRect(x: 0, y: (height - at - seen.height) * scale, width: seen.width * scale, height: seen.height * scale))
            }
        }
        scroll.contentView.scroll(to: old)
        scroll.reflectScrolledClipView(scroll.contentView)
        guard let image = context.makeImage(),
              let file = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out + "/\(name).png") as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(file, image, nil)
        check("\(name): \(Int(seen.width)) x \(Int(height))", CGImageDestinationFinalize(file) && seen.width > 300 && seen.width <= 330)
    }

    func panels() async {
        await go(.culling)
        library.filter = Filter()
        library.show(.grid)
        library.select(library.photo(at: 2).id); await settle()
        await go(.adjust)
        guard await ready(), let start = editor.opened?.start else { return check("a photo is open", false) }
        await openEverything()
        await column("panels-start")
        // the longest numbers there are
        for (name, high) in [("panels-highest", true), ("panels-lowest", false)] {
            editor.change {
                $0[TT_WHITE_CHOSEN] = 1
                for control in Self.sliders.map(\.control) + Tones.allCases.flatMap({ [$0.texture, $0.clarity] }) + Editor.Panel.steps {
                    let range = Adjust.range(control)
                    $0[control] = high ? range.upperBound : range.lowerBound
                }
            }
            editor.end(); _ = await ready()
            await column(name)
        }
        editor.change { $0 = start }
        editor.end(); _ = await ready()

        editor.openPanels = [.presence]
        editor.openDetails = []
        editor.change { $0[Tones.highs.clarity] = 40; $0[Tones.lows.texture] = -30 }
        editor.end()
        for tones in Tones.allCases {
            editor.presenceTab = tones; _ = await ready()
            await column("panels-presence-\(tones.rawValue.lowercased())")
        }
        editor.presenceTab = .all

        editor.openPanels = [.light, .finish]
        editor.openDetails = [.film, .steps]
        // the longest names there are
        let films = editor.films.sorted { $0.name.count > $1.name.count }
        for (name, film) in [("negative", films.first { !$0.isSlide && !$0.isGray }), ("slide", films.first { $0.isSlide }), ("gray", films.first { $0.isGray })] {
            guard let film else { check("there is a film for \(name)", false); continue }
            editor.useFilm(film); await settle(); _ = await ready(10)
            await column("panels-film-\(name)")
        }
        editor.useFilm(nil); await settle(); _ = await ready(10)

        // the scopes stay above what scrolls, so these are pictures of the window
        for kind in Scopes.Kind.allCases where !editor.scopes.shown.contains(kind) { editor.scopes.toggle(kind) }
        editor.clipping.isShown = true
        await settle(); _ = await ready()
        await picture("panels-clipping")
        editor.scopes.setApart(true); await pause(0.5)
        await picture("panels-scopes-apart")
        await picture("panels-scopes-window", of: NSApp.windows.first { $0.title == "Scopes" && $0.isVisible })
        editor.scopes.setApart(false)
        editor.clipping.isShown = false
        editor.change { $0 = start }
        editor.end()
        await go(.culling)
    }
}
