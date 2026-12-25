/*
    Metus Obscura: the engine for the Mac apps.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit

/// How much brighter than normal white the window's screen can go right now.
///
/// macOS only says so once HDR content is on screen, and the value moves with
/// the screen's brightness. The engine renders again for every new value, so
/// it only gets one that has settled, in steps of 1/8 stop, as in darktable.
final class Headroom {
    var onChange: (Float) -> Void = { _ in }
    private(set) var target: Float = 1
    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var settling: Timer?

    func watch(_ window: NSWindow) {
        self.window = window
        let center = NotificationCenter.default
        for (name, object) in [(NSApplication.didChangeScreenParametersNotification, nil),
                               (NSWindow.didChangeScreenNotification, window)] as [(Notification.Name, NSWindow?)] {
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in self?.changed() })
        }
    }

    /// Something was drawn, so the screen's value counts from now on.
    func pictureShown() {
        if target == 1 && settling == nil { changed() }
    }

    static func now(_ screen: NSScreen?) -> (current: Double, potential: Double, reference: Double) {
        guard let screen else { return (1, 1, 0) }
        return (screen.maximumExtendedDynamicRangeColorComponentValue,
                screen.maximumPotentialExtendedDynamicRangeColorComponentValue,
                screen.maximumReferenceExtendedDynamicRangeColorComponentValue)
    }

    private func changed() {
        settling?.invalidate()
        // the first value is wanted soon, later ones when the brightness stands still
        let timer = Timer(timeInterval: target == 1 ? 0.3 : 1, repeats: false) { [weak self] _ in self?.settled() }
        RunLoop.main.add(timer, forMode: .common)
        settling = timer
    }

    private func settled() {
        settling = nil
        let now = Headroom.now(window?.screen)
        let value = now.reference > 0 ? now.reference : min(now.current, now.potential)
        let steps = (log2(max(1, value)) * 8).rounded(.down) / 8
        let new = Float(pow(2, steps))
        guard new != target else { return }
        target = new
        onChange(new)
    }
}
