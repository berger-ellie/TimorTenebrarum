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

/// No arguments:              opens the window
/// --self-test OUT_DIR …      see SelfTest.swift
/// --export-helper …          exports for the app, see ExportHelper.swift
@main
enum Main {
    static func main() {
        if CommandLine.arguments.dropFirst().first == ExportHelper.option { ExportHelper.run(Array(CommandLine.arguments.dropFirst(2))) }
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

    /// From a text field to the photos.
    func giveKeysBack() { if let grid, firstResponder !== grid { makeFirstResponder(grid) } }

    override func keyDown(with event: NSEvent) {
        guard let grid, !isForwarding, firstResponder !== grid, !(firstResponder is NSText) else { return super.keyDown(with: event) }
        isForwarding = true
        grid.keyDown(with: event)
        isForwarding = false
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private let library = Library()
    private var window: NSWindow?
    private var scopesWindow: ScopesWindow?
    private var test: SelfTest?

    func applicationDidFinishLaunching(_ note: Notification) {
        makeMenu()
        let grid = GridView(library: library)
        library.grid = grid
        let window = Window(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 860),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Metus Obscura"
        window.grid = grid
        window.isReleasedWhenClosed = false
        window.isRestorable = false // leaves nothing behind outside the data folder
        window.backgroundColor = Look.window
        let content = NSHostingView(rootView: AppView(library: library, grid: grid))
        content.sizingOptions = .minSize // the window may be as large as the screen
        window.contentView = content
        window.center()
        self.window = window
        library.editor.watch(window)

        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--self-test" {
            test = SelfTest(library: library, grid: grid, window: window, arguments: Array(arguments.dropFirst()))
        }
        library.start(folders())
        window.makeKeyAndOrderFront(nil)
        scopesWindow = ScopesWindow(scopes: library.editor.scopes, main: window, grid: grid)
        NSApp.activate(ignoringOtherApps: true)
        test?.start()
    }

    /// The build script writes these into Info.plist; the environment wins. An app that runs on its own
    /// (mac/package.sh) has the engine inside, and its data in the user's own folder.
    private func folders() -> Engine.Folders {
        func value(_ key: String, _ variable: String) -> String {
            ProcessInfo.processInfo.environment[variable] ?? Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
        }
        var engine = value("TimorEngineDir", "TIMOR_ENGINE_DIR")
        if !engine.isEmpty, !engine.hasPrefix("/"), let inside = Bundle.main.resourceURL {
            engine = inside.appendingPathComponent(engine).path
        }
        let data = (value("TimorDataDir", "TIMOR_DATA_DIR") as NSString).expandingTildeInPath
        return .init(engine: engine, data: data,
                     library: data.isEmpty ? "" : data + "/library.db")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    /// Nothing is lost, but nothing is copied or exported either while the app is not there.
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        let left = library.queue.waiting
        guard left > 0 || library.isCopying, test == nil else { return .terminateNow }
        let question = NSAlert()
        if let news = library.copying, library.isCopying {
            question.messageText = "Photos are still being copied from “\(news.card)”"
            question.informativeText = "\(news.done.formatted()) of \(news.total.formatted()) are here. If you quit now, the others stay on the card. Import it again to go on."
            question.addButton(withTitle: "Keep copying")
        } else {
            question.messageText = left == 1 ? "1 photo is not exported yet" : "\(left.formatted()) photos are not exported yet"
            question.informativeText = "If you quit now, the export goes on when you open Metus Obscura again."
            question.addButton(withTitle: "Keep exporting")
        }
        question.addButton(withTitle: "Quit")
        if question.runModal() == .alertSecondButtonReturn { return .terminateNow }
        window?.makeKeyAndOrderFront(nil) // it may have been closed
        return .terminateCancel
    }

    func applicationWillTerminate(_ note: Notification) {
        window?.orderOut(nil)
        library.queue.stop()
        library.endCopying()
        Engine.endReading()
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
        menu("Metus Obscura", [item("About Metus Obscura", #selector(showAbout)), .separator(),
                               item("Hide Metus Obscura", #selector(NSApplication.hide(_:)), "h", mine: false), .separator(),
                               item("Quit Metus Obscura", #selector(NSApplication.terminate(_:)), "q", mine: false)])
        menu("File", [item("Import folder or card…", #selector(importFolder), "i"), .separator(),
                      item("Rename…", #selector(renamePhotos), "r"), item("Undo the last rename", #selector(undoRename)), .separator(),
                      item("Close window", #selector(NSWindow.performClose(_:)), "w", mine: false)])
        let looks = item("Apply saved look", #selector(applyLook)), list = NSMenu()
        list.delegate = self
        looks.submenu = list
        menu("Edit", [item("Undo", #selector(undoMark), "z"), item("Redo", #selector(redoMark), "Z"),
                      .separator(), item("Copy look", #selector(copyLook), "C"), item("Paste look", #selector(pasteLook), "V"),
                      item("Reset all", #selector(resetLooks), "R"), item("Save look…", #selector(saveLook)), looks,
                      .separator(), item("Cut", #selector(NSText.cut(_:)), "x", mine: false),
                      item("Copy", #selector(NSText.copy(_:)), "c", mine: false),
                      item("Paste", #selector(NSText.paste(_:)), "v", mine: false),
                      item("Select all", #selector(selectAllPhotos), "a"), .separator(),
                      item("Search for photos", #selector(find), "f")])
        let stacks = NSMenuItem(title: "Stacks", action: nil, keyEquivalent: ""), actions = NSMenu()
        for entry in [item("Stack the selected photos", #selector(stackPhotos), "g"), item("Stack similar shots…", #selector(stackSimilar)), .separator(),
                      item("Open the stack", #selector(toggleStack), "s", []), item("Put on top", #selector(putOnTop), "t", []),
                      item("Take out of the stack", #selector(takeOut)), item("Unstack", #selector(unstack), "G"), .separator(),
                      item("Open all stacks", #selector(openStacks)), item("Close all stacks", #selector(closeStacks))] { actions.addItem(entry) }
        stacks.submenu = actions
        menu("Photo", (0...5).map { item($0 == 0 ? "No stars" : $0 == 1 ? "1 star" : "\($0) stars", #selector(setStars), "\($0)", [], tag: $0) }
             + [.separator(), item("Reject", #selector(reject), "x", []), .separator()]
             + Photo.Label.allCases.map { label in
                 let label = item(library.words(for: label), #selector(setLabel), tag: label.rawValue)
                 label.image = Photo.Label(rawValue: label.tag)?.picture
                 return label
             }
             + [.separator(), item("New version", #selector(newVersion), "d"), item("Name this version…", #selector(nameVersion)),
                .separator(), stacks, .separator(), item("Add a tag", #selector(typeTag), "t"),
                item("Make favorite", #selector(makeFavorite), "f", []), .separator(),
                item("Remove from library", #selector(removePhotos), "\u{8}", []), item("Remove with all versions", #selector(removeVersions))])
        menu("View", Library.Mode.allCases.enumerated().map { k, mode in item(mode.rawValue, #selector(setMode), "\(k + 1)", tag: k) }
             + [.separator(), item("100%", #selector(toggleZoom), "z", []), item("Focus peaking", #selector(togglePeaking), "p", []),
                item("Show clipping", #selector(toggleClipping), "j", []),
                item("Show original", #selector(toggleOriginal), "o", []), item("Crop", #selector(toggleCrop), "c", []),
                item("Row of photos", #selector(toggleStrip)), item("Scopes in a window", #selector(toggleScopesWindow)),
                .separator(), item("Show rejected", #selector(toggleRejected)), item("Move on after marking", #selector(toggleMovesOn))])
        menu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", mine: false)])
        NSApp.mainMenu = bar
    }


    @objc private func importFolder() { library.chooseFolder() }
    @objc private func renamePhotos() { library.startRenaming() }
    @objc private func undoRename() { library.undoRename() }
    /// While somebody types, these are about the text.
    private var typing: NSTextView? {
        // a name is typed into a window of its own next to the button
        let open = window?.childWindows?.first { $0.isKeyWindow }
        return (window?.attachedSheet ?? open ?? window)?.firstResponder as? NSTextView
    }
    private var hasDialog: Bool { NSApp.modalWindow != nil || window?.attachedSheet != nil }

    @objc private func undoMark() { if let typing { typing.undoManager?.undo() } else { library.undo() } }
    @objc private func redoMark() { if let typing { typing.undoManager?.redo() } else { library.redo() } }
    @objc private func copyLook() { library.copyLook() }
    @objc private func pasteLook() { library.pasteLook() }
    @objc private func resetLooks() { library.resetLooks() }
    @objc private func saveLook() { library.startSavingLook() }
    @objc private func applyLook(_ item: NSMenuItem) { (item.representedObject as? String).map(library.applyLook) }
    @objc private func newVersion() { library.newVersion() }
    @objc private func nameVersion() { library.isNamingVersion = true }
    @objc private func removeVersions() { library.removeSelected(allVersions: true) }
    @objc private func stackPhotos() { library.stackSelected() }
    @objc private func stackSimilar() { library.startStacking() }
    @objc private func toggleStack() { library.toggleStacks() }
    @objc private func putOnTop() { library.putOnTop() }
    @objc private func takeOut() { library.takeOut() }
    @objc private func unstack() { library.unstack() }
    @objc private func openStacks() { library.openAllStacks(true) }
    @objc private func closeStacks() { library.openAllStacks(false) }

    /// The saved looks, as they are when the menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items = library.savedLooks.names.map { name in
            let item = NSMenuItem(title: name, action: #selector(applyLook), keyEquivalent: "")
            item.target = self
            item.representedObject = name
            return item
        }
        if menu.items.isEmpty { menu.addItem(NSMenuItem(title: "No saved looks yet", action: nil, keyEquivalent: "")) }
    }
    @objc private func selectAllPhotos() { if let typing { typing.selectAll(nil) } else { library.selectAll() } }
    @objc private func find() { library.find() }
    @objc private func typeTag() { library.typeTag() }
    @objc private func makeFavorite() { library.makeFavorite() }
    @objc private func removePhotos() { library.removeSelected() }
    /// With what the licenses ask for: who made the film data, the lens data, the names of places and the model for objects, and the terms.
    @objc private func showAbout() {
        let text = NSMutableAttributedString(), style = NSMutableParagraphStyle()
        style.alignment = .center
        for (words, link) in [("The engine is ", nil), ("darktable", "https://www.darktable.org"), (", under the GNU GPL 3.\n\nFilm looks: ", nil),
                              ("spektrafilm by Andrea Volpato", "https://github.com/andreavolpato/spektrafilm"), ("\n", nil),
                              ("Licensed CC BY-SA 4.0", "https://creativecommons.org/licenses/by-sa/4.0/"), ("\n\nLens data: ", nil),
                              ("Lensfun", "https://lensfun.github.io"), ("\n", nil),
                              ("Licensed CC BY-SA 3.0", "https://creativecommons.org/licenses/by-sa/3.0/"), ("\n\nNames of places: ", nil),
                              ("GeoNames", "https://www.geonames.org"), ("\n", nil),
                              ("Licensed CC BY 4.0", "https://creativecommons.org/licenses/by/4.0/"), ("\n\nObjects: ", nil),
                              ("Segment Anything 2.1 by Meta", "https://github.com/facebookresearch/sam2"), ("\n", nil),
                              ("Licensed Apache 2.0", "https://www.apache.org/licenses/LICENSE-2.0")] as [(String, String?)] {
            var look: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
            look[.link] = link.flatMap(URL.init(string:))
            text.append(NSAttributedString(string: words, attributes: look))
        }
        NSApp.orderFrontStandardAboutPanel(options: [.credits: text])
    }

    @objc private func setMode(_ item: NSMenuItem) { library.show(Library.Mode.allCases[item.tag]) }
    @objc private func toggleZoom() { if library.isEditing { library.editor.toggleZoom() } else { library.zoom.toggle() } }
    @objc private func toggleOriginal() {
        if library.isEditing { library.editor.setOriginal(!library.editor.showsOriginal) } else { library.showsOriginal.toggle() }
    }
    @objc private func toggleCrop() { library.editor.setCropping(!library.editor.isCropping) }
    @objc private func toggleStrip() { library.editor.showsStrip.toggle() }
    @objc private func togglePeaking() { library.showsPeaking.toggle() }
    @objc private func toggleScopesWindow() { library.editor.scopes.setApart(!library.editor.scopes.isApart) }
    @objc private func toggleClipping() { library.editor.clipping.toggle() }
    @objc private func setStars(_ item: NSMenuItem) { library.mark(.stars(item.tag)) }
    @objc private func reject() { library.mark(.reject) }
    @objc private func setLabel(_ item: NSMenuItem) { Photo.Label(rawValue: item.tag).map { library.mark(.label($0)) } }
    @objc private func toggleRejected() { library.filter.showsRejected.toggle() }
    @objc private func toggleMovesOn() { library.movesOn.toggle() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let marks = library.current?.marks
        // in another tab nobody would see what changes
        let culling = library.tab == .culling && !hasDialog, adjusting = library.isEditing && !hasDialog
        let editor = library.editor
        switch item.action {
        case #selector(importFolder): return library.isReady && !hasDialog && !library.isRenaming
        case #selector(renamePhotos): return culling && library.canRename
        case #selector(undoRename):
            item.title = library.lastRename.map {
                "Undo the rename of \($0.photos == 1 ? "1 photo" : "\($0.photos.formatted()) photos") (\($0.date.formatted(date: .abbreviated, time: .shortened)))"
            } ?? "Undo the last rename"
            return culling && library.lastRename != nil && !library.isRenaming
        case #selector(undoMark): return typing.map { $0.undoManager?.canUndo ?? false } ?? ((culling || adjusting) && library.canUndo)
        case #selector(redoMark): return typing.map { $0.undoManager?.canRedo ?? false } ?? ((culling || adjusting) && library.canRedo)
        case #selector(copyLook): return (culling || adjusting) && library.current != nil
        case #selector(pasteLook): return (culling || adjusting) && library.canPaste
        case #selector(resetLooks): return (culling || adjusting) && library.canReset
        case #selector(saveLook): return (culling || adjusting && library.tab == .adjust) && library.current != nil
        case #selector(applyLook): return (culling || adjusting) && (item.submenu != nil || library.canApply)
        case #selector(newVersion):
            let count = library.counts.selected
            item.title = count > 1 ? "New version of \(count.formatted()) photos" : "New version"
            return (culling || adjusting) && library.canMakeVersion
        case #selector(nameVersion): return (culling || adjusting) && library.current != nil
        case #selector(removeVersions): return culling && library.leavesVersions
        case #selector(setStars):
            item.state = marks?.stars == item.tag ? .on : .off
            return culling && !library.selection.isEmpty
        case #selector(stackPhotos): return culling && library.canStack
        case #selector(stackSimilar): return culling && library.counts.shown > 0 && !library.isRenaming
        case #selector(toggleStack):
            item.title = library.stackPlace?.isOpen ?? false ? "Close the stack" : "Open the stack"
            return culling && library.stackPlace != nil && (library.mode == .grid || library.mode == .single && library.scope == nil)
        case #selector(putOnTop): return culling && library.canPutOnTop
        case #selector(takeOut): return culling && library.canTakeOut
        case #selector(unstack): return culling && library.canUnstack
        case #selector(openStacks): return culling && library.mode == .grid && library.hasClosedStacks
        case #selector(closeStacks): return culling && library.mode == .grid && library.hasOpenStacks
        case #selector(setLabel):
            item.title = Photo.Label(rawValue: item.tag).map(library.words) ?? ""
            item.state = marks?.label.rawValue == item.tag ? .on : .off
            return culling && !library.selection.isEmpty
        case #selector(reject):
            item.title = marks?.rejected == true ? "Take back" : "Reject"
            return culling && !library.selection.isEmpty
        case #selector(toggleRejected): item.state = library.filter.showsRejected ? .on : .off
        case #selector(toggleMovesOn): item.state = library.movesOn ? .on : .off
        case #selector(find): return culling && library.counts.all > 0
        case #selector(typeTag), #selector(removePhotos): return culling && !library.selection.isEmpty
        case #selector(makeFavorite): return culling && library.mode == .compare && library.challenger != nil
        case #selector(setMode):
            item.state = library.mode == Library.Mode.allCases[item.tag] ? .on : .off
            return culling && library.counts.shown > 0
        case #selector(toggleOriginal) where culling:
            item.state = library.showsOriginal ? .on : .off
            return library.mode != .grid
        case #selector(toggleOriginal):
            item.state = editor.showsOriginal && adjusting ? .on : .off
            return adjusting && editor.opened != nil
        case #selector(toggleCrop):
            item.state = editor.isCropping && adjusting ? .on : .off
            return adjusting && library.tab == .adjust && editor.opened != nil
        case #selector(toggleScopesWindow):
            item.state = editor.scopes.isApart ? .on : .off
            return adjusting || editor.scopes.isApart
        case #selector(toggleStrip):
            item.state = editor.showsStrip ? .on : .off
            return adjusting
        case #selector(toggleZoom) where adjusting:
            item.state = editor.isFit ? .off : .on
            return editor.opened != nil && !editor.isCropping
        case #selector(toggleZoom):
            item.state = library.zoom.isFit ? .off : .on
            return culling && library.mode != .grid
        case #selector(toggleClipping):
            item.state = editor.clipping.isShown ? .on : .off
            return adjusting || culling && library.mode != .grid
        case #selector(togglePeaking):
            item.state = library.showsPeaking ? .on : .off
            return culling && library.mode != .grid
        default: break
        }
        return true
    }
}
