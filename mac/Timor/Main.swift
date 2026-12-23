/*
    Timor: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import SwiftUI

/// Timor                        opens the window
/// Timor --self-test OUT_DIR …  see SelfTest.swift
@main
enum Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.appearance = NSAppearance(named: .darkAqua)
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// Shows the plain keys for marks but leaves them to the grid. A menu would take
/// them from dialogs and text fields too, even while its items are off.
final class MenuBar: NSMenu {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        event.modifierFlags.contains(.command) && super.performKeyEquivalent(with: event)
    }
}

/// Gives keys that nothing else wanted to the grid, wherever the focus is.
final class Window: NSWindow {
    weak var grid: GridView?
    private var isForwarding = false

    override func keyDown(with event: NSEvent) {
        guard let grid, !isForwarding, firstResponder !== grid else { return super.keyDown(with: event) }
        isForwarding = true
        grid.keyDown(with: event)
        isForwarding = false
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let library = Library()
    private var window: NSWindow?
    private var test: SelfTest?

    func applicationDidFinishLaunching(_ note: Notification) {
        makeMenu()
        let grid = GridView(library: library)
        library.grid = grid
        let window = Window(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 860),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Timor"
        window.grid = grid
        window.isReleasedWhenClosed = false
        window.isRestorable = false // leaves nothing behind outside the data folder
        window.backgroundColor = Look.window
        let content = NSHostingView(rootView: AppView(library: library, grid: grid))
        content.sizingOptions = .minSize // the window may be as large as the screen
        window.contentView = content
        window.center()
        self.window = window

        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--self-test" {
            test = SelfTest(library: library, grid: grid, window: window, arguments: Array(arguments.dropFirst()))
        }
        library.start(folders())
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        test?.start()
    }

    /// The build script writes these into Info.plist; the environment wins.
    private func folders() -> Engine.Folders {
        func value(_ key: String, _ variable: String) -> String {
            ProcessInfo.processInfo.environment[variable] ?? Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
        }
        let data = value("TimorDataDir", "TIMOR_DATA_DIR")
        return .init(engine: value("TimorEngineDir", "TIMOR_ENGINE_DIR"), data: data,
                     library: data.isEmpty ? "" : data + "/library.db")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ note: Notification) {
        window?.orderOut(nil)
        library.engine.stop() // stores the last marks first
    }

    // MARK: menu

    private func makeMenu() {
        let bar = MenuBar()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem(), menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            item.submenu = menu
            bar.addItem(item)
        }
        func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command,
                  tag: Int = 0, mine: Bool = true) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.tag = tag
            if mine { item.target = self }
            return item
        }
        menu("Timor", [item("Hide Timor", #selector(NSApplication.hide(_:)), "h", mine: false), .separator(),
                       item("Quit Timor", #selector(NSApplication.terminate(_:)), "q", mine: false)])
        menu("File", [item("Import folder…", #selector(importFolder), "i"), .separator(),
                      item("Close window", #selector(NSWindow.performClose(_:)), "w", mine: false)])
        menu("Edit", [item("Undo", #selector(undoMark), "z"), item("Redo", #selector(redoMark), "Z"),
                      .separator(), item("Copy", #selector(NSText.copy(_:)), "c", mine: false),
                      item("Select all photos", #selector(selectAllPhotos), "a")])
        menu("Photo", (0...5).map { item($0 == 0 ? "No stars" : $0 == 1 ? "1 star" : "\($0) stars", #selector(setStars), "\($0)", [], tag: $0) }
             + [.separator(), item("Reject", #selector(reject), "x", []), .separator()]
             + Photo.Label.allCases.map { label in
                 let label = item(label == .none ? "No color label" : "\(label.name) label", #selector(setLabel), tag: label.rawValue)
                 label.image = Photo.Label(rawValue: label.tag)?.picture
                 return label
             })
        menu("View", [item("Show rejected", #selector(toggleRejected)), item("Move on after marking", #selector(toggleMovesOn))])
        menu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", mine: false)])
        NSApp.mainMenu = bar
    }


    @objc private func importFolder() { library.chooseFolder() }
    @objc private func undoMark() { library.undo() }
    @objc private func redoMark() { library.redo() }
    @objc private func selectAllPhotos() { library.selectAll() }
    @objc private func setStars(_ item: NSMenuItem) { library.mark(.stars(item.tag)) }
    @objc private func reject() { library.mark(.reject) }
    @objc private func setLabel(_ item: NSMenuItem) { Photo.Label(rawValue: item.tag).map { library.mark(.label($0)) } }
    @objc private func toggleRejected() { library.showsRejected.toggle() }
    @objc private func toggleMovesOn() { library.movesOn.toggle() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let marks = library.current?.marks
        // in another tab nobody would see what changes
        let culling = library.tab == .culling && NSApp.modalWindow == nil
        switch item.action {
        case #selector(importFolder): return library.isReady && NSApp.modalWindow == nil
        case #selector(undoMark): return culling && library.canUndo
        case #selector(redoMark): return culling && library.canRedo
        case #selector(setStars):
            item.state = marks?.stars == item.tag ? .on : .off
            return culling && !library.selection.isEmpty
        case #selector(setLabel):
            item.state = marks?.label.rawValue == item.tag ? .on : .off
            return culling && !library.selection.isEmpty
        case #selector(reject):
            item.title = marks?.rejected == true ? "Take back" : "Reject"
            return culling && !library.selection.isEmpty
        case #selector(toggleRejected): item.state = library.showsRejected ? .on : .off
        case #selector(toggleMovesOn): item.state = library.movesOn ? .on : .off
        default: break
        }
        return true
    }
}
