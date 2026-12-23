/*
    Timor test app: one photo, one slider.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import AppKit
import CoreImage
import TimorBridge

/// Measures the app in its own window and quits.
///
///   TimorTest --self-test PHOTO OUT_DIR [--edit FILE] [--drags N] [--seconds S]
///             [--export FILE] [--small]
///
/// It moves the real slider with mouse events that only this app gets, so it
/// needs no permission from macOS. Times run from the mouse event to the moment
/// the screen shows the picture, as Metal reports it.
@MainActor
final class SelfTest {
    private let model: Model, view: PhotoView, window: NSWindow
    private let photo: String, out: String
    private var options: [String: String] = [:]
    private var log = ""

    private var asked: [UInt64: CFTimeInterval] = [:]
    private var newest: UInt64 = 0, shownChange: UInt64 = 0, sharpChange: UInt64 = 0
    private var waits: [Double] = [], shownAt: [CFTimeInterval] = []
    private var sizes: [Int: Int] = [:], dropped = 0
    private var sharpAt: CFTimeInterval = 0
    private var recording = false
    private let meter = Meter()
    /// Stages of each picture: event to engine, engine to window, window to screen
    private var called: [UInt64: CFTimeInterval] = [:], arrived: [UInt64: CFTimeInterval] = [:]
    private var stages: [(Double, Double, Double, Double)] = []

    init(model: Model, view: PhotoView, window: NSWindow, arguments: [String]) {
        self.model = model
        self.view = view
        self.window = window
        photo = arguments.first ?? ""
        out = arguments.count > 1 ? arguments[1] : NSTemporaryDirectory()
        var k = 2
        while k < arguments.count {
            let value = k + 1 < arguments.count && !arguments[k + 1].hasPrefix("--") ? arguments[k + 1] : ""
            options[arguments[k]] = value
            k += value.isEmpty ? 1 : 2
        }
    }

    func start() {
        model.onChange = { [weak self] change in self?.changed(change) }
        model.onArrived = { [weak self] change in
            if self?.arrived[change] == nil { self?.arrived[change] = CACurrentMediaTime() }
        }
        view.onShown = { [weak self] frame, time in self?.shown(frame, at: time) }
        Task { await run(); finish() }
    }

    private func say(_ line: String) {
        print(line)
        fflush(stdout)
        log += line + "\n"
    }

    private func finish() {
        try? log.write(toFile: out + "/report.txt", atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
    }

    private func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
        let end = CACurrentMediaTime() + seconds
        while !done() {
            if CACurrentMediaTime() > end { return false }
            await pause(0.005)
        }
        return true
    }

    // MARK: what is recorded

    private func changed(_ change: UInt64) {
        let now = CACurrentMediaTime()
        var start = now
        // the mouse event's own time, on the same clock
        if let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type),
           event.timestamp > now - 1 { start = min(now, event.timestamp) }
        asked[change] = start
        called[change] = now
        newest = change
    }

    private func shown(_ frame: Frame, at time: CFTimeInterval) {
        let info = frame.info
        guard time > 0 else { dropped += recording ? 1 : 0; return }
        if !info.reduced { sharpAt = time; sharpChange = info.change }
        guard info.change > shownChange else { return }
        shownChange = info.change
        guard recording, let start = asked[info.change] else { return }
        waits.append((time - start) * 1000)
        if let call = called[info.change], let came = arrived[info.change] {
            stages.append(((call - start) * 1000, (came - call) * 1000, Double(info.render_ms), (time - came) * 1000))
        }
        shownAt.append(time)
        sizes[info.reduced ? Int((Double(info.shown_width) / Double(info.width)).rounded()) : 1, default: 0] += 1
    }

    private var settled: Bool {
        !model.isDragging && sharpChange >= newest
    }

    // MARK: the mouse

    /// Where to hold the slider for this value, in the window.
    private func point(_ value: Double) -> NSPoint {
        let part = (value - Model.range.lowerBound) / (Model.range.upperBound - Model.range.lowerBound)
        let box = model.sliderPlace, knob = 20.0
        // SwiftUI counts from the window's top left corner, with the title bar
        return NSPoint(x: box.minX + knob / 2 + part * (box.width - knob), y: window.frame.height - box.midY)
    }

    nonisolated private static func mouse(_ type: NSEvent.EventType, _ place: NSPoint, _ window: Int, _ number: Int) {
        if let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window,
                                          context: nil, eventNumber: number, clickCount: 1,
                                          pressure: type == .leftMouseUp ? 0 : 1) {
            nonisolated(unsafe) let event = event // nobody else has it
            DispatchQueue.main.async { NSApp.postEvent(event, atStart: false) }
        }
    }

    /// Drag the slider there and back between +0.2 and +1.7 EV, 120 events a second.
    private func drag(_ seconds: Double) async {
        let low = 0.2, high = 1.7
        let begin = max(0, min(1, (model.exposure - low) / (high - low)))
        let places = (0..<Int(seconds * 120)).map { i -> NSPoint in
            // a second from one end to the other, starting where the knob is
            let turn = (begin + Double(i) / 120).truncatingRemainder(dividingBy: 2)
            return point(low + (high - low) * (turn <= 1 ? turn : 2 - turn))
        }
        let number = window.windowNumber
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let thread = Thread {
                SelfTest.mouse(.leftMouseDown, places[0], number, 1)
                let start = CACurrentMediaTime()
                for (i, place) in places.enumerated().dropFirst() {
                    let left = start + Double(i) / 120 - CACurrentMediaTime()
                    if left > 0 { Thread.sleep(forTimeInterval: left) }
                    SelfTest.mouse(.leftMouseDragged, place, number, 1)
                }
                SelfTest.mouse(.leftMouseUp, places[places.count - 1], number, 1)
                done.resume()
            }
            thread.qualityOfService = .userInteractive
            thread.start()
        }
    }

    private func drags(_ name: String) async {
        let count = Int(options["--drags"] ?? "") ?? 3, seconds = Double(options["--seconds"] ?? "") ?? 2
        var all: [Double] = [], firsts: [Double] = [], sharp: [Double] = [], gaps: [Double] = []
        var lost = 0, values = 0
        sizes = [:]
        _ = meter.take()
        for _ in 0..<count {
            waits = []; shownAt = []; dropped = 0
            let before = newest
            recording = true
            await drag(seconds)
            let released = CACurrentMediaTime()
            _ = await wait(1) { !model.isDragging }
            if await !wait(5, until: { settled }) { say("  the picture did not settle") }
            recording = false
            sharp.append((sharpAt - released) * 1000)
            values += Int(newest - before)
            if let first = waits.first { firsts.append(first) }
            all += waits
            gaps += zip(shownAt.dropFirst(), shownAt).map { ($0 - $1) * 1000 }
            lost += dropped
            await pause(0.5) // as a person would between two drags
        }
        guard !all.isEmpty else { say("\(name): the slider did not move"); return }
        func middle(_ v: [Double]) -> String { v.isEmpty ? "-" : String(format: "%.0f", v.sorted()[v.count / 2]) }
        let parts = stages
        stages = []
        let measured = meter.take(), sorted = all.sorted(), info = view.picture!.info
        func text(_ v: Double) -> String { String(format: "%.0f", v) }
        say("""
            \(name): \(count) drags of \(text(seconds)) s, \(values) slider values, \(all.count) pictures shown \
            (\(sizes.sorted { $0.key < $1.key }.map { "\($0.value) at " + ["full", "half", "a third of the"][$0.key - 1] }.joined(separator: ", ")) size; \(lost) skipped by the screen), full size \(info.width)x\(info.height)
              slider to screen: median \(text(sorted[all.count / 2])), 95 % under \(text(sorted[Int((Double(all.count) * 0.95).rounded(.up)) - 1])), \
            worst \(text(sorted.last!)) ms; \(all.filter { $0 >= 100 }.count) at 100 ms or more
              of which, in the middle: slider to engine \(middle(parts.map { $0.0 })), waiting and rendering \(middle(parts.map { $0.1 })) (rendering \(middle(parts.map { $0.2 }))), engine to screen \(middle(parts.map { $0.3 })) ms
              first picture of each drag: \(firsts.map(text).joined(separator: ", ")) ms; sharp after letting go: \(sharp.map(text).joined(separator: ", ")) ms
              pictures per second: \(text(1000 * Double(gaps.count) / max(1, gaps.filter { $0 < 400 }.reduce(0, +)))); longest wait of the window itself: \(text(measured.wait)) ms
              memory: \(text(measured.memory)) MB now, highest \(text(measured.highest)) MB
            """)
    }

    // MARK: the test

    private func run() async {
        guard await wait(30, until: { model.ready && NSApp.isActive || model.message.contains("not") }), model.ready else {
            say("not started: \(model.message), active \(NSApp.isActive)")
            return
        }
        if options["--small"] == nil, let screen = window.screen {
            // once it is there: Stage Manager makes new windows narrower
            await pause(0.5)
            window.setFrame(screen.visibleFrame, display: true)
            await pause(0.3)
        }
        let scale = window.backingScaleFactor
        say("window \(Int(window.frame.width * scale))x\(Int(window.frame.height * scale)) pixels, picture area \(Int(view.bounds.width * scale))x\(Int(view.bounds.height * scale)), \(window.screen?.maximumFramesPerSecond ?? 0) Hz")
        let idle = Headroom.now(window.screen)
        _ = meter.take()
        let opened = CACurrentMediaTime()
        model.open(URL(fileURLWithPath: photo))
        guard await wait(30, until: { view.picture != nil && sharpAt > opened }) else { say("no picture: \(model.message)"); return }
        say(String(format: "%@: opened in %.0f ms, exposure %+.2f EV", (photo as NSString).lastPathComponent, (sharpAt - opened) * 1000, model.exposure))
        await pause(2.5) // the screen's brightness range settles and the engine prepares
        var memory = meter.take()
        say(String(format: "memory after opening: %.0f MB, highest %.0f MB", memory.memory, memory.highest))
        await hdr(idle)
        snapshot()

        await drags("light edit")
        if let file = options["--edit"], apply(file) {
            await pause(0.1)
            _ = await wait(10) { settled }
            await pause(1.5)
            await drags("heavy edit")
        }
        memory = meter.take()
        say(String(format: "after %.0f s of use: memory %.0f MB", CACurrentMediaTime() - opened, memory.memory))
        if let file = options["--export"] {
            let begin = CACurrentMediaTime()
            model.export(to: URL(fileURLWithPath: file))
            let done = await wait(60) { !model.message.hasPrefix("Exporting") }
            memory = meter.take()
            say(String(format: "%@ in %.1f s (%@), highest memory %.0f MB", model.message, CACurrentMediaTime() - begin, done ? "finished" : "timed out", memory.highest))
            model.engine.saveSettings(to: (file as NSString).deletingPathExtension + ".xmp")
            await pause(0.5)
        }
    }

    private func apply(_ path: String) -> Bool {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { say("cannot read \(path)"); return false }
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let words = line.split(separator: " ").map(String.init)
            let change = words.count == 3 ? model.engine.set(words[0], words[1], Double(words[2]) ?? 0)
                       : words.count == 2 ? model.engine.setEnabled(words[0], words[1] == "on") : 0
            if change == 0 { say("cannot set \(line)"); return false }
            newest = change
        }
        model.engine.focus("exposure")
        return true
    }

    // MARK: HDR

    /// The numbers behind the HDR picture: what macOS says the screen can do,
    /// and what is in the texture that went to the screen.
    private func hdr(_ idle: (current: Double, potential: Double, reference: Double)) async {
        let now = Headroom.now(window.screen)
        say(String(format: "HDR: the screen can go %.2f times above white at most, %.2f before the picture, %.2f with it; the engine uses up to %.2f",
                   now.potential, idle.current, now.current, view.picture?.info.headroom ?? 0))
        let frame = view.picture!
        let (highest, share) = frame.brightness()
        say(String(format: "  picture: brightest value %.3f, %.3f %% of pixels above 1.0", highest, share * 100))
        let result: String = await withCheckedContinuation { done in
            view.draw { buffer, width, height in
                let pixels = buffer.contents().bindMemory(to: Float16.self, capacity: width * height * 4)
                var top: Float16 = 0, above = 0
                for i in 0..<(width * height) {
                    let value = max(pixels[4 * i], pixels[4 * i + 1], pixels[4 * i + 2])
                    top = max(top, value)
                    above += value > 1 ? 1 : 0
                }
                self.save(buffer, width, height)
                done.resume(returning: String(format: "  sent to the screen, read back from Metal's %dx%d half float texture: brightest value %.3f, %d pixels above 1.0",
                                              width, height, Float(top), above))
            }
        }
        say(result)
    }

    /// What was drawn, as an ordinary picture; HDR parts are cut at white.
    private func save(_ buffer: MTLBuffer, _ width: Int, _ height: Int) {
        let data = Data(bytes: buffer.contents(), count: width * height * 8)
        let image = CIImage(bitmapData: data, bytesPerRow: width * 8, size: CGSize(width: width, height: height),
                            format: .RGBAh, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020))
        try? CIContext().writePNGRepresentation(of: image, to: URL(fileURLWithPath: out + "/picture.png"),
                                                format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }

    /// The window's controls. The photo is drawn by the GPU and stays black here.
    private func snapshot() {
        guard let content = window.contentView, let image = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out + "/window.png"))
    }
}

/// Watches memory and how long the main thread keeps others waiting.
private final class Meter: @unchecked Sendable {
    private let lock = NSLock()
    private var highest = 0.0, longest = 0.0

    init() {
        let memory = Thread { [weak self] in
            while let self {
                let used = Meter.footprint()
                lock.withLock { self.highest = max(self.highest, used) }
                Thread.sleep(forTimeInterval: 0.003)
            }
        }
        memory.start()
        let main = Thread { [weak self] in
            while let self {
                let asked = CACurrentMediaTime(), answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let wait = (CACurrentMediaTime() - asked) * 1000
                lock.withLock { self.longest = max(self.longest, wait) }
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
        main.qualityOfService = .userInteractive
        main.start()
    }

    /// Memory now, the highest and the longest wait since the last call.
    func take() -> (memory: Double, highest: Double, wait: Double) {
        let now = Meter.footprint()
        return lock.withLock {
            defer { highest = now; longest = 0 }
            return (now, max(highest, now), longest)
        }
    }

    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1048576 : 0
    }
}
