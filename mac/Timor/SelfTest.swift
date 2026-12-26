/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import QuartzCore

/// Measures the app in its own window and quits.
///
///   --self-test OUT_DIR [--import FOLDER] [--scroll] [--keys N] [--check]
///                             [--views] [--filters] [--speed] [--cull MINUTES]
///                             [--rename] [--stage] [--undo-rename] [--resize]
///                             [--pictures] [--compare FILE] [--kill]
///                             [--adjust] [--adjust-speed] [--adjust-looks PHOTOS [--edges X/Y,X/Y]]
///                             [--adjust-many N] [--adjusted FILE] [--adjust-files]
///                             [--finish] [--finish-speed] [--frame] [--frame-speed] [--lens] [--looks] [--looks-many N]
///                             [--saved-looks] [--versions]
///                             [--stacks] [--stacked FILE] [--similar] [--pairs] [--import-rename FOLDER]
///                             [--import-card FOLDER | --leave-copying FOLDER | --go-on-copying FOLDER] [--copy-to FOLDER]
///                             [--camera-speed] [--mask-speed] [--light-speed] [--more-speed [--photos NAME,NAME]]
///                             [--shoot] [--edit] [--panels]
///                             [--export] [--export-leave N] [--exported N]
///
/// Keys are events that only this app gets, so it needs no permission from
/// macOS. OUT_DIR gets report.txt, marks.txt with all marks at the end, and
/// pictures of the window's content. --compare checks the marks at the start
/// against such a file. --kill ends the app the hard way right after the last
/// changes, without giving it a chance to store anything. --rename, --stage, --pairs and
/// --import-rename give files new names: only for copies. --import-card and the two after it
/// take a folder with DCIM in it for a card, and copy its photos to the folder of --copy-to.
@MainActor
final class SelfTest: NSObject {
    /// What the last measured drag took in the engine, and how late the app was for each event.
    var rendering: [Double] = [], holding: [Double] = [], queued: [Double] = [], showing: [Double] = [], modules: [Double] = []

    let library: Library, grid: GridView, window: NSWindow
    let out: String
    var options: [String: String] = [:]
    var log = "", failures = 0
    var link: CADisplayLink?, observer: CFRunLoopObserver?

    // every frame the screen could show
    struct Frame { var time: CFTimeInterval, length: CFTimeInterval, blank: Int }
    var frames: [Frame] = [], lastTime = 0.0, recording = false
    var perFrame: ((CADisplayLink) -> Void)?

    // a mark on its way to the screen
    var marked: CFTimeInterval?, committed: (start: CFTimeInterval, at: CFTimeInterval)?
    var drawn: [Double] = [], onScreen: [Double] = []

    // something else on its way, and how long it took
    var awaited: (start: CFTimeInterval, isThere: () -> Bool)?
    var arrived: (start: CFTimeInterval, at: CFTimeInterval)?
    var result: Double?

    init(library: Library, grid: GridView, window: NSWindow, arguments: [String]) {
        self.library = library
        self.grid = grid
        self.window = window
        out = arguments.first ?? NSTemporaryDirectory()
        var k = 1
        while k < arguments.count {
            let value = k + 1 < arguments.count && !arguments[k + 1].hasPrefix("--") ? arguments[k + 1] : ""
            options[arguments[k]] = value
            k += value.isEmpty ? 1 : 2
        }
        super.init()
    }

    /// Whether `--only NAME,NAME` leaves this part in.
    func wants(_ name: String) -> Bool {
        guard let only = options["--only"]?.split(separator: ",").map(String.init) else { return true }
        return only.contains(name)
    }

    func start() {
        let link = window.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        // runs after Core Animation has handed the changes over to the screen
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 3_000_000) { [weak self] _, _ in
            MainActor.assumeIsolated {
                if let self, let (begin, isThere) = self.awaited, isThere() {
                    self.awaited = nil
                    self.arrived = (begin, CACurrentMediaTime())
                }
                guard let self, let start = self.marked else { return }
                self.marked = nil
                self.committed = (start, CACurrentMediaTime())
                self.drawn.append((CACurrentMediaTime() - start) * 1000)
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
        Task { await run(); finish() }
    }

    @objc private func tick(_ link: CADisplayLink) {
        if let mark = committed, link.timestamp >= mark.at {
            onScreen.append((link.targetTimestamp - mark.start) * 1000)
            committed = nil
        }
        if let shown = arrived, link.timestamp >= shown.at {
            arrived = nil
            result = (link.targetTimestamp - shown.start) * 1000
        }
        if recording {
            if lastTime > 0 { frames.append(Frame(time: link.timestamp - lastTime, length: link.duration, blank: grid.missing)) }
            lastTime = link.timestamp
        }
        perFrame?(link)
    }

    // MARK: helpers

    func say(_ line: String) {
        print(line)
        fflush(stdout)
        log += line + "\n"
    }

    func check(_ what: String, _ ok: Bool) {
        if !ok { failures += 1 }
        say((ok ? "ok      " : "FAILED  ") + what)
    }

    func finish() {
        say(failures == 0 ? "all checks passed" : "\(failures) checks failed")
        try? log.write(toFile: out + "/report.txt", atomically: true, encoding: .utf8)
        try? marks().write(toFile: out + "/marks.txt", atomically: true, encoding: .utf8)
        if options["--kill"] != nil { kill(getpid(), SIGKILL) }
        // a check that gave up can leave a sheet open, and macOS does not quit under one
        window.attachedSheet?.preventsApplicationTerminationWhenModal = false
        NSApp.terminate(nil)
    }

    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
        let end = CACurrentMediaTime() + seconds
        while !done() {
            if CACurrentMediaTime() > end { return false }
            await pause(0.002)
        }
        return true
    }

    func marks() -> String {
        library.photos.filter { !$0.marks.removed }.map {
            "\($0.path) \($0.version > 0 || !$0.marks.version.isEmpty ? "version \($0.version + 1) “\($0.marks.version)” " : "")\($0.marks.stars) \($0.marks.label) \($0.marks.rejected) \($0.marks.tags.sorted().joined(separator: ", "))\n"
        }.joined() + library.albums.names.map { name in
            "smart album \(name): " + library.albums[name]!.parts { "\($0)" }.map(\.words).joined(separator: ", ") + "\n"
        }.joined() + "last tags: \(library.recentTags.joined(separator: ", "))\n"
    }

    func text(_ v: Double, _ digits: Int = 0) -> String { String(format: "%.\(digits)f", v) }

    func spread(_ values: [Double]) -> String {
        let v = values.sorted()
        guard !v.isEmpty else { return "nothing measured" }
        return "median \(text(v[v.count / 2])), 95 % under \(text(v[Int((Double(v.count) * 0.95).rounded(.up)) - 1])), worst \(text(v.last!)) ms (\(v.count))"
    }

    static func sinceLaunch() -> Double {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&name, 4, &info, &size, nil, 0)
        let start = info.kp_proc.p_starttime
        return Date().timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1e6
    }

    func memory() -> String {
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        // what it is made of
        var vm = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        var heap = malloc_statistics_t()
        malloc_zone_statistics(nil, &heap)
        func mb(_ bytes: some BinaryInteger) -> String { text(Double(bytes) / 1048576) }
        return "\(mb(info.ri_phys_footprint)) MB now, \(mb(info.ri_lifetime_max_phys_footprint)) MB at most "
            + "(large pictures \(mb(library.pictures.bytes)), thumbnails \(mb(library.thumbnails.bytes)), graphics in all \(mb(vm.ledger_tag_graphics_footprint)) + \(mb(vm.ledger_tag_media_footprint)), "
            + "heap \(mb(heap.size_in_use)) used of \(mb(heap.size_allocated)))"
    }

    /// The small window at a button, while it is open.
    var popover: NSWindow? { window.childWindows?.first { $0.isVisible && $0.canBecomeKey } }

    func press(_ key: String, _ modifiers: NSEvent.ModifierFlags = [], code: UInt16 = 0) {
        let window = window.attachedSheet ?? popover ?? window
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, characters: key, charactersIgnoringModifiers: key,
                                            isARepeat: false, keyCode: code) { NSApp.postEvent(event, atStart: false) }
        }
    }

    func arrow(_ key: Int, _ modifiers: NSEvent.ModifierFlags = []) {
        press(String(UnicodeScalar(key)!), modifiers.union([.function, .numericPad]))
    }

    func click(_ part: NSPoint, in cell: Cell, _ modifiers: NSEvent.ModifierFlags = []) {
        let place = cell.convert(part, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: modifiers,
                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                              context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
                NSApp.postEvent(event, atStart: false)
            }
        }
    }

    // MARK: the run

    var filled: Bool { grid.onScreen > 0 && grid.missing == 0 }

    func run() async {
        library.onMarked = { [weak self] in
            // the key's own time, on the same clock
            if let event = NSApp.currentEvent, event.type == .keyDown { self?.marked = event.timestamp }
        }
        await pause(0.02)
        if let screen = window.screen { window.setFrame(screen.visibleFrame, display: true) }
        _ = await wait(30) { library.isReady || library.problem != nil }
        say("library open \(text(Self.sinceLaunch(), 2)) s after launch, \(library.photos.count) photos" + (library.problem.map { ": " + $0 } ?? ""))
        if !library.photos.isEmpty {
            let done = await wait(20) { filled }
            say("first screen of \(grid.onScreen) thumbnails \(text(Self.sinceLaunch(), 2)) s after launch" + (done ? "" : " (NOT ALL)"))
        }
        if let file = options["--compare"] {
            check("all \(library.photos.count) photos have the marks and tags from before the restart, and the smart albums are there",
                  (try? String(contentsOfFile: file, encoding: .utf8)) == marks() && !library.photos.isEmpty)
        }
        await pause(0.6) // Stage Manager may move the window at first
        if let screen = window.screen { window.setFrame(screen.visibleFrame, display: true) }
        await pause(0.3)
        // nothing is drawn while the display is asleep, and its link has never ticked
        let length = link?.duration ?? 0, perSecond = length > 0 ? Int((1 / length).rounded()) : 0
        check("the display is awake", perSecond > 0)
        say("window \(Int(window.frame.width)) x \(Int(window.frame.height)), \(grid.onScreen) photos on screen, up to \(perSecond) frames a second")
        say("memory: \(memory())")
        if let folder = options["--import"] { await importing(folder) }
        if options["--pictures"] != nil { await picture("grid") }
        if options["--scroll"] != nil { await scrolling() }
        if let n = options["--keys"].flatMap({ Int($0) }) { await keys(n) }
        if options["--check"] != nil { await checks() }
        if options["--resize"] != nil { await resizing() }
        if options["--views"] != nil { await views() }
        if options["--filters"] != nil { await filters() }
        if options["--undo-rename"] != nil { await undoAfterRestart() }
        if options["--rename"] != nil { await renaming() }
        if options["--stage"] != nil { await stage() }
        if let file = options["--adjusted"] { await afterRestart(file) }
        if options["--panels"] != nil { await panels() }
        if options["--adjust"] != nil { await adjusting() }
        if options["--clipping"] != nil { await clipping() }
        if options["--adjust-files"] != nil { await odd() }
        if options["--curves"] != nil { await curving() }
        if options["--curves-speed"] != nil { await curveSpeed() }
        if options["--finish"] != nil { await finishing() }
        if options["--frame"] != nil { await framing() }
        if options["--lens"] != nil { await choosingLens() }
        if options["--looks"] != nil { await pastingLooks() }
        if options["--saved-looks"] != nil { await savingLooks() }
        if options["--versions"] != nil { await versioning() }
        if options["--stacks"] != nil { await stacking() }
        if let file = options["--stacked"] { await stackAfterRestart(file) }
        if options["--pairs"] != nil { await pairing() }
        if options["--similar"] != nil { await findingSimilar() }
        if let folder = options["--import-rename"] { await renamingImport(folder) }
        if let folder = options["--import-card"] { await importingCard(folder) }
        if let folder = options["--leave-copying"] { await leaveCopying(folder) }
        if let folder = options["--go-on-copying"] { await goOnCopying(folder) }
        if let n = options["--looks-many"].flatMap({ Int($0) }) { await pastingToMany(n) }
        if options["--finish-speed"] != nil { await finishSpeed() }
        if options["--edit"] != nil { await editing() }
        if options["--frame-speed"] != nil { await frameSpeed() }
        if options["--camera-speed"] != nil { await cameraSpeed() }
        if options["--mask-speed"] != nil { await maskSpeed() }
        if options["--light-speed"] != nil { await lightSpeed() }
        if options["--more-speed"] != nil { await moreSpeed() }
        if options["--shoot"] != nil { await wholeShoot() }
        if options["--adjust-speed"] != nil { await adjustSpeed() }
        if options["--export"] != nil { await exporting() }
        if let n = options["--export-leave"].flatMap({ Int($0) }) { await leaveExporting(n) }
        if let n = options["--exported"].flatMap({ Int($0) }) { await goOnExporting(n) }
        if let names = options["--adjust-looks"] { await looks(names) }
        if let n = options["--adjust-many"].flatMap({ Int($0) }) { await many(n) }
        if options["--speed"] != nil { await speed() }
        if let minutes = options["--cull"].flatMap({ Double($0) }) { await culling(minutes) }
        // the export's own shoot is too small for these
        if options["--kill"] != nil, options["--export-leave"] == nil { await lastChanges() }
        say("memory at the end: \(memory())")
    }

    func importing(_ folder: String) async {
        if options["--resize"] != nil { await makeSmall() }
        let start = CACurrentMediaTime(), before = library.photos.count
        frames = []; lastTime = 0; recording = true; drawn = []; onScreen = []
        library.importFolder(folder)
        _ = await wait(20) { library.photos.count > before }
        let first = CACurrentMediaTime() - start
        // a full screen: more photos than fit, all with pictures
        let done = await wait(60) { library.shown.count > grid.onScreen && filled || library.importing?.finished == true && filled }
        say("import: first photo after \(text(first * 1000)) ms, first screen of \(grid.onScreen) thumbnails after \(text((CACurrentMediaTime() - start) * 1000)) ms" + (done ? "" : " (NOT ALL)"))
        if options["--resize"] != nil { await maximize(while: library.importing?.finished == false ? "during the import" : "after the import") }
        if options["--pictures"] != nil { await picture("importing") }
        var pressed = 0
        while library.importing?.finished == false {
            if pressed < 40 { press(["3", "1", "5", "2"][pressed % 4]); pressed += 1 }
            await pause(0.1)
        }
        recording = false
        guard let end = library.importing else { return }
        let seconds = CACurrentMediaTime() - start
        say("import: \(end.added) added, \(end.skipped) skipped, \(library.troubles.count) not readable, in \(text(seconds, 1)) s (\(text(Double(end.done) / seconds)) files a second)")
        for file in library.troubles { say("  \((file.path as NSString).lastPathComponent): \(file.reason)") }
        say("keys during the import, to drawn: \(spread(drawn)); to the screen, about: \(spread(onScreen))")
        smoothness("window during the import")
        say("memory after the import: \(memory())")
    }

    func smoothness(_ name: String) {
        let ms = frames.map { $0.time * 1000 }, usual = (frames.map(\.length).min() ?? 0) * 1000
        guard !ms.isEmpty else { return }
        let blank = frames.filter { $0.blank > 0 }.count, cells = max(1, grid.onScreen)
        say("""
            \(name): \(ms.count) frames of \(text(usual, 1)) ms; \(ms.filter { $0 > usual * 1.5 }.count) took longer than that, \
            \(ms.filter { $0 > 16.7 * 1.2 }.count) longer than 16.7 ms, worst \(text(ms.max()!, 1)) ms; \
            photos still without a picture in \(text(100 * Double(blank) / Double(ms.count))) % of the frames, on average \
            \(text(100 * Double(frames.map(\.blank).reduce(0, +)) / Double(ms.count * cells), 1)) % of the photos on screen
            """)
    }

    func scrolling() async {
        guard let scroll = grid.enclosingScrollView else { return }
        let end = grid.frame.height - scroll.contentView.bounds.height
        for (name, speed) in [("scroll down at 2,000 points a second", 2000.0), ("up again at 6,000", -6000), ("down at 15,000", 15000)] {
            var y = speed > 0 ? 0 : end
            grid.scroll(NSPoint(x: 0, y: y))
            _ = await wait(5) { filled }
            frames = []; lastTime = 0
            await pause(0.3)
            var running = true, last = 0.0
            let stop = CACurrentMediaTime() + 6
            recording = true
            perFrame = { link in
                if last > 0 { y += speed * (link.timestamp - last) }
                last = link.timestamp
                scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(y, 0), end)))
                scroll.reflectScrolledClipView(scroll.contentView)
                if y < 0 || y > end || link.timestamp > stop { running = false }
            }
            _ = await wait(8) { !running }
            perFrame = nil
            recording = false
            smoothness(name)
            let asked = CACurrentMediaTime()
            _ = await wait(5) { filled }
            say("  all pictures there \(text((CACurrentMediaTime() - asked) * 1000)) ms after it stopped")
        }
        say("memory after scrolling: \(memory())")
        grid.scroll(.zero)
        _ = await wait(5) { filled }
    }

    /// Like a person who goes through the photos, five or six a second.
    func keys(_ n: Int) async {
        // after the last photo that has marks, so that each key changes something
        library.filter.showsRejected = true
        let first = (library.photos.lastIndex { $0.marks != .init() } ?? -1) + 1
        guard first + 2 * n < library.photos.count else { return check("enough photos without marks", false) }
        library.select(library.photos[first].id)
        await pause(0.3)
        for (name, hidden) in [("marks, rejected ones shown", false), ("marks, rejected ones hidden", true)] {
            library.filter.showsRejected = !hidden
            await pause(0.3)
            drawn = []; onScreen = []; frames = []; lastTime = 0; recording = true
            for k in 0..<n {
                press(["3", "5", "x", "1", "2", "4"][k % 6])
                await pause(0.17)
            }
            recording = false
            say("\(name): key to drawn: \(spread(drawn))\n  key to the screen, about: \(spread(onScreen))")
            check("each of \(n) keys made one mark", drawn.count == n)
        }
    }

    // MARK: what the keys do

    func settle() async { await pause(0.06) }

    func checks() async {
        library.filter.showsRejected = true
        library.movesOn = true
        let before = marks()
        guard library.shown.count > 60 else { return check("enough photos", false) }
        func photo(_ k: Int) -> Photo { library.photo(at: k) }
        var steps = 0
        library.select(photo(0).id)
        let old = (0..<60).map { photo($0).marks }

        for (k, key) in ["1", "2", "3", "4", "5", "0"].enumerated() {
            press(key); await settle()
            if old[k].stars != Int(key) { steps += 1 }
            check("key \(key) sets the stars and moves on", photo(k).marks.stars == Int(key) && library.current?.id == photo(k + 1).id)
        }
        let rejected = photo(6).marks.rejected
        press("x"); await settle(); steps += 1
        check("X rejects or takes back, moves on, and keeps the stars", photo(6).marks.rejected != rejected && photo(6).marks.stars == old[6].stars && library.current?.id == photo(7).id)
        arrow(NSLeftArrowFunctionKey); await settle()
        press("x"); await settle(); steps += 1
        check("X again takes it back", photo(6).marks.rejected == rejected)
        library.movesOn = false
        press("5"); await settle()
        if old[7].stars != 5 { steps += 1 }
        check("with moving on turned off the selection stays", photo(7).marks.stars == 5 && library.current?.id == photo(7).id)
        library.movesOn = true

        arrow(NSRightArrowFunctionKey); await settle()
        check("right arrow", library.current?.id == photo(8).id)
        arrow(NSDownArrowFunctionKey); await settle()
        let row = library.place(of: library.current!.id)! - 8
        check("down arrow goes one row down (\(row) photos)", row > 1)
        arrow(NSUpArrowFunctionKey); await settle()
        check("up arrow", library.current?.id == photo(8).id)
        for _ in 0..<4 { arrow(NSRightArrowFunctionKey, .shift); await settle() }
        check("Shift and arrows select five", library.selection.count == 5)
        press("4"); await settle(); steps += 1
        check("a key marks all five, and they stay selected", (8...12).allSatisfy { photo($0).marks.stars == 4 } && library.selection.count == 5)
        press("z", .command); await settle(); steps -= 1
        check("Cmd+Z brings back all five at once", (8...12).allSatisfy { photo($0).marks == old[$0] })
        press("Z", [.command, .shift]); await settle(); steps += 1
        check("Shift+Cmd+Z does it again", (8...12).allSatisfy { photo($0).marks.stars == 4 })

        library.select(photo(1).id); await settle()
        if let cell = grid.cellForTest {
            click(NSPoint(x: 6 + 2 * 16 + 8, y: cell.bounds.height - 14), in: cell); await settle()
            if old[1].stars != 3 { steps += 1 }
            check("a click on the third star, without moving on", photo(1).marks.stars == 3 && library.current?.id == photo(1).id)
            let was = photo(1).marks.rejected
            click(NSPoint(x: cell.bounds.width - 30, y: cell.bounds.height - 14), in: cell); await settle(); steps += 1
            check("a click on Reject", photo(1).marks.rejected != was)
        }
        library.mark(.label(.purple)); await settle(); steps += old[1].label == .purple ? 0 : 1
        check("a color label", photo(1).marks.label == .purple)

        press("a", .command); await settle()
        check("Cmd+A selects all \(library.shown.count)", library.selection.count == library.shown.count)
        let started = CACurrentMediaTime()
        press("2")
        _ = await wait(5) { library.photos.allSatisfy { $0.marks.stars == 2 } }
        say("one key for all \(library.photos.count) photos: \(text((CACurrentMediaTime() - started) * 1000)) ms"); steps += 1

        library.select(photo(30).id); await settle()
        let seen = marks()
        library.tab = .export; await settle()
        press("5"); press("x"); arrow(NSRightArrowFunctionKey); press("z", .command); await settle()
        check("keys do nothing while a tab without photos shows", marks() == seen && library.current?.id == photo(30).id)
        library.tab = .adjust; await settle()
        press("5"); press("x"); arrow(NSRightArrowFunctionKey); await settle()
        check("in Adjust the marking keys do nothing, and the arrows go to the next photo", marks() == seen && library.current?.id == photo(31).id)
        arrow(NSLeftArrowFunctionKey); await settle()
        library.tab = .culling; await settle()
        window.makeFirstResponder(nil)
        press("4"); await settle(); steps += 1
        check("keys work without the focus on the grid", photo(30).marks.stars == 4)
        window.makeFirstResponder(grid)

        // rejected ones hidden
        library.select(photo(20).id)
        if photo(20).marks.rejected { press("x"); await settle(); steps += 1; library.select(photo(20).id) }
        let gone = photo(20).id, next = (21..<60).first { !photo($0).marks.rejected }.map { photo($0).id }
        library.filter.showsRejected = false; await settle()
        press("x"); await settle(); steps += 1
        check("a rejected photo leaves the grid and the next one is selected", library.place(of: gone) == nil && library.current?.id == next)
        press("z", .command); await settle(); steps -= 1
        check("Cmd+Z brings it back and selects it", library.current?.id == gone && library.place(of: gone) != nil)
        library.filter.showsRejected = true
        if options["--pictures"] != nil {
            grid.scroll(.zero)
            library.select(photo(1).id); library.extend(to: photo(4).id); await pause(0.4)
            await picture("marked")
        }
        for _ in 0..<steps { press("z", .command); await settle() }
        check("Cmd+Z \(steps) times: every photo is as it was before", marks() == before)
        library.filter.showsRejected = false
    }

    /// The window's content without its frame. Needs no permission, unlike a
    /// picture of the screen.
    func picture(_ name: String, of other: NSWindow? = nil) async {
        await pause(0.2)
        guard let view = (other ?? window.attachedSheet ?? window).contentView else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let scale = window.backingScaleFactor, w = Int(view.bounds.width * scale), h = Int(view.bounds.height * scale)
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.scaleBy(x: scale, y: scale)
        if layer.contentsAreFlipped() || view.isFlipped {
            context.translateBy(x: 0, y: view.bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        layer.render(in: context)
        if let photo = library.editor.view, photo.window == view.window { // Metal draws it, not the layers
            context.concatenate(context.ctm.inverted())
            let place = photo.convert(photo.bounds, to: nil), base = view.convert(view.bounds, to: nil)
            if let drawn = await drawnPhoto() {
                let area = CGRect(x: (place.minX - base.minX) * scale, y: (place.minY - base.minY) * scale,
                                  width: place.width * scale, height: place.height * scale)
                context.draw(drawn, in: area)
                for layer in [photo.tool?.layer, library.editor.crop?.layer].compactMap({ $0 }) { // they lie above that
                    context.saveGState()
                    context.translateBy(x: area.minX, y: area.maxY)
                    context.scaleBy(x: scale, y: -scale)
                    layer.render(in: context)
                    context.restoreGState()
                }
            }
        }
        guard let image = context.makeImage(),
              let file = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out + "/\(name).png") as CFURL, "public.png" as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(file, image, nil)
        CGImageDestinationFinalize(file)
    }
}
