/*
    Timor test app: one photo, one slider.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation
import TimorBridge

/// A finished picture from the engine. Gives its memory back when nobody uses it.
final class Frame {
    let raw: UnsafeMutablePointer<tt_frame>
    var info: tt_frame { raw.pointee }

    init(_ raw: UnsafeMutablePointer<tt_frame>) { self.raw = raw }
    deinit { tt_frame_release(raw) }

    func brightness() -> (highest: Float, shareAboveWhite: Double) {
        var highest: Float = 0, share = 0.0
        tt_frame_brightness(raw, &highest, &share)
        return (highest, share)
    }
}

/// The bridge for Swift. Call it from the main thread; answers arrive there too.
final class Engine {
    struct Folders {
        var engine: String
        var data: String
        var library: String
    }

    var onStarted: (String?) -> Void = { _ in }
    var onOpened: (_ camera: String?, _ error: String?) -> Void = { _, _ in }
    var onFrame: (Frame) -> Void = { _ in }
    var onSaved: (_ path: String, _ error: String?) -> Void = { _, _ in }

    private var handle: OpaquePointer?

    func start(_ folders: Folders) -> Bool {
        let config = folders.data + "/config", cache = folders.data + "/cache"
        for folder in [config, cache] {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        var callbacks = tt_callbacks()
        callbacks.started = { context, error in
            let error = error.map { String(cString: $0) }
            Engine.main(context) { $0.onStarted(error) }
        }
        callbacks.opened = { context, photo, error in
            let camera = photo.map { String(cString: $0.pointee.camera) }
            let error = error.map { String(cString: $0) }
            Engine.main(context) { $0.onOpened(camera, error) }
        }
        callbacks.frame = { context, raw in
            guard let raw else { return }
            let frame = Frame(raw)
            Engine.main(context) { $0.onFrame(frame) }
        }
        callbacks.saved = { context, path, error in
            let path = path.map { String(cString: $0) } ?? ""
            let error = error.map { String(cString: $0) }
            Engine.main(context) { $0.onSaved(path, error) }
        }
        handle = folders.engine.withCString { engine in
            config.withCString { config in
                cache.withCString { cache in
                    folders.library.withCString { library in
                        var settings = tt_config()
                        settings.engine_dir = engine
                        settings.config_dir = config
                        settings.cache_dir = cache
                        settings.library = library
                        return tt_start(&settings, &callbacks, Unmanaged.passUnretained(self).toOpaque())
                    }
                }
            }
        }
        return handle != nil
    }

    private static func main(_ context: UnsafeMutableRawPointer?, _ work: @escaping (Engine) -> Void) {
        guard let context else { return }
        let engine = Unmanaged<Engine>.fromOpaque(context).takeUnretainedValue()
        DispatchQueue.main.async { work(engine) }
    }

    func stop() {
        tt_stop(handle)
        handle = nil
    }

    func open(_ path: String) { handle.map { tt_open($0, path) } }
    func export(to path: String) { handle.map { tt_export($0, path) } }
    func saveSettings(to path: String) { handle.map { tt_save_settings($0, path) } }
    func focus(_ module: String) { handle.map { tt_focus($0, module) } }
    func setHeadroom(_ headroom: Float) { handle.map { tt_set_headroom($0, headroom) } }
    func dragBegan() { handle.map { tt_drag_began($0) } }
    func dragEnded() { handle.map { tt_drag_ended($0) } }

    /// Show the whole photo in this many screen pixels.
    func fit(width: Int, height: Int) {
        var view = tt_view(width: Int32(width), height: Int32(height), zoom: 0, center_x: 0.5, center_y: 0.5)
        handle.map { tt_set_view($0, &view) }
    }

    @discardableResult
    func set(_ module: String, _ parameter: String, _ value: Double) -> UInt64 {
        handle.map { tt_set($0, module, parameter, value) } ?? 0
    }

    @discardableResult
    func setEnabled(_ module: String, _ enabled: Bool) -> UInt64 {
        handle.map { tt_set_enabled($0, module, enabled) } ?? 0
    }

    func get(_ module: String, _ parameter: String) -> Double? {
        var value = 0.0
        guard let handle, tt_get(handle, module, parameter, &value) else { return nil }
        return value
    }
}
