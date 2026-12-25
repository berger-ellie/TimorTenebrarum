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

/// All four scopes in a window of their own, for example on a second screen. Closing it
/// brings them back to the sidebar.
@MainActor
final class ScopesWindow: NSObject, NSWindowDelegate {
    private let scopes: Scopes
    private weak var main: NSWindow?
    private var window: NSWindow?
    private var keeping: DispatchWorkItem?

    init(scopes: Scopes, main: NSWindow, grid: GridView) {
        self.scopes = scopes
        self.main = main
        super.init()
        scopes.onApart = { [weak self, weak grid] isApart in
            if isApart { self?.open(grid) } else { self?.window?.close() }
        }
        // the app ends with its main window, so this one can't stay without it. But the main one
        // comes back if somebody goes on exporting
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: main, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.leave() }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: main, queue: .main) { [weak self, weak grid] _ in
            MainActor.assumeIsolated { if self?.scopes.isApart == true { self?.open(grid) } }
        }
        if scopes.isApart { open(grid) }
    }

    private func open(_ grid: GridView?) {
        guard window == nil else { return }
        let new = Window(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        new.title = "Scopes"
        new.grid = grid // the keys do the same as in the main window
        new.isReleasedWhenClosed = false
        new.isRestorable = false
        new.backgroundColor = Look.window
        let content = NSHostingView(rootView: ApartScopes(scopes: scopes))
        content.sizingOptions = .minSize
        new.contentView = content
        new.delegate = self
        window = new
        if let frame = scopes.frame, NSScreen.screens.contains(where: { $0.visibleFrame.contains(NSPoint(x: frame.midX, y: frame.maxY - 10)) }) {
            new.setFrame(frame, display: false)
        } else { new.center() }
        new.orderFront(nil) // the main window keeps the keys
    }

    /// The app is about to end; next time the window is there again.
    private func leave() {
        guard let window else { return }
        window.delegate = nil
        window.close()
        self.window = nil
    }

    func windowDidMove(_ note: Notification) { keepFrame() }
    func windowDidResize(_ note: Notification) { keepFrame() }
    /// Once it stays where it is.
    private func keepFrame() {
        keeping?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { if let self, let window = self.window, window.isVisible { self.scopes.frame = window.frame } }
        }
        keeping = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func windowWillClose(_ note: Notification) {
        window?.delegate = nil
        window = nil
        scopes.setApart(false)
    }
}

private struct ApartScopes: View {
    @ObservedObject var scopes: Scopes

    var body: some View {
        Grid(horizontalSpacing: 14, verticalSpacing: 14) {
            GridRow { one(.histogram); one(.waveform) }
            GridRow { one(.parade); one(.vectorscope) }
        }
        .padding(14)
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 380, maxHeight: .infinity)
        .background(Color.window).foregroundStyle(Color.primaryText).font(.system(size: 13))
    }

    private func one(_ kind: Scopes.Kind) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(kind.rawValue).help(kind.line)
            ScopeView(scopes: scopes, kind: kind)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.18))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .accessibilityElement(children: .ignore).accessibilityLabel(kind.rawValue)
        }
    }
}
