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

/// Neutral greys only, so that nothing changes how the photos' colors look.
enum Look {
    static let window = color(0x1b1b1b), sidebar = color(0x272727), bar = color(0x232323)
    static let border = color(0x383838), text = color(0xececec), secondary = color(0xb9b9b9)
    static let star = color(0xffd9a0), accent = color(0xff6b57)
    static let raised = color(0x323232)
    /// Behind photos that could be one stack.
    static let found = color(0x4a4a4a)

    static func color(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

extension Color {
    static let window = Color(nsColor: Look.window), sidebar = Color(nsColor: Look.sidebar)
    static let bar = Color(nsColor: Look.bar), border = Color(nsColor: Look.border)
    static let primaryText = Color(nsColor: Look.text), secondaryText = Color(nsColor: Look.secondary)
    static let accent = Color(nsColor: Look.accent), raised = Color(nsColor: Look.raised)
}

extension Photo.Label {
    var name: String {
        switch self {
        case .none: "None"
        case .red: "Red"
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .purple: "Purple"
        }
    }

    var color: NSColor? {
        switch self {
        case .none: nil
        case .red: Look.color(0xe2403a)
        case .yellow: Look.color(0xeac435)
        case .green: Look.color(0x4db35e)
        case .blue: Look.color(0x4a90e2)
        case .purple: Look.color(0xa46be0)
        }
    }

    /// A ring if there is no label.
    func draw(in box: NSRect) {
        if let color {
            color.setFill()
            NSBezierPath(ovalIn: box).fill()
        } else {
            Look.secondary.setStroke()
            let ring = NSBezierPath(ovalIn: box.insetBy(dx: 0.75, dy: 0.75))
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }

    var picture: NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { draw(in: $0); return true }
    }
}

enum Star {
    static func path(in box: NSRect) -> NSBezierPath {
        let path = NSBezierPath(), center = NSPoint(x: box.midX, y: box.midY)
        for k in 0..<10 {
            let radius = box.width / 2 * (k % 2 == 0 ? 1 : 0.42), angle = CGFloat(k) * .pi / 5
            let point = NSPoint(x: center.x + radius * sin(angle), y: center.y - radius * cos(angle))
            k == 0 ? path.move(to: point) : path.line(to: point)
        }
        path.close()
        return path
    }

    /// In a flipped view, where y grows downwards.
    static func draw(_ on: Bool, in box: NSRect) {
        let star = path(in: box)
        if on {
            Look.star.setFill()
            star.fill()
        } else {
            Look.color(0x6a6a6a).setStroke()
            star.lineWidth = 1
            star.stroke()
        }
    }
}
