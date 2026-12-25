/*
    Metus Obscura test app: one photo, one slider.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import Metal
import SwiftUI

/// [photo]            opens the window, with a photo if given
/// --self-test …      see SelfTest.swift
@main
enum Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = Model()
    private var window: NSWindow?
    private var test: SelfTest?

    func applicationDidFinishLaunching(_ note: Notification) {
        guard let photo = PhotoView(device: MTLCreateSystemDefaultDevice()) else { fatalError("no Metal") }
        model.view = photo
        makeMenu()

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 860),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Metus Obscura test"
        window.isReleasedWhenClosed = false
        window.isRestorable = false // leaves nothing behind outside the data folder
        let content = NSHostingView(rootView: ContentView(model: model, photo: photo))
        content.sizingOptions = .minSize // the window may be as large as the screen
        window.contentView = content
        window.center()
        self.window = window

        let arguments = Array(CommandLine.arguments.dropFirst())
        let testing = arguments.first == "--self-test"
        model.start(folders(inMemory: testing))
        model.headroom.watch(window)
        if testing {
            test = SelfTest(model: model, view: photo, window: window, arguments: Array(arguments.dropFirst()))
            test?.start()
        } else if let file = arguments.first(where: { !$0.hasPrefix("-") }) {
            model.open(URL(fileURLWithPath: file))
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The build script writes these into Info.plist; the environment wins.
    private func folders(inMemory: Bool) -> Engine.Folders {
        func value(_ key: String, _ variable: String) -> String {
            ProcessInfo.processInfo.environment[variable] ?? Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
        }
        let data = value("TimorDataDir", "TIMOR_DATA_DIR")
        return .init(engine: value("TimorEngineDir", "TIMOR_ENGINE_DIR"), data: data,
                     library: inMemory ? ":memory:" : data.isEmpty ? "" : data + "/library.db")
    }

    private func makeMenu() {
        let bar = NSMenu(), item = NSMenuItem(), menu = NSMenu()
        menu.addItem(withTitle: "Quit Metus Obscura test", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = menu
        bar.addItem(item)
        NSApp.mainMenu = bar
    }

    func application(_ app: NSApplication, open urls: [URL]) {
        if let url = urls.first { model.open(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ note: Notification) {
        window?.orderOut(nil)
        model.engine.stop()
    }
}
