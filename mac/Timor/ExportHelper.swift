/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation
import ImageIO
import TimorBridge

/// Exports run in a second process: the same program, started with an option, without a
/// window. What it needs of memory is given back when it ends, and if a photo makes it
/// fail, the app and the queue go on. It gets one line of JSON for each file and answers
/// with one. It ends when the app does.
struct ExportOrder: Codable {
    /// The settings are the photo's edits as Engine.freeze() has written them.
    var photo: String, settings: String, path: String
    var recipe: Recipe
}

struct ExportAnswer: Codable {
    /// Only in the first one, which comes when the engine has started.
    var isStarted = false
    /// Why there is no file, or why the engine did not start.
    var problem: String?
    var width = 0, height = 0
}

enum ExportHelper {
    static let option = "--export-helper"
    static func watermarks(in data: String) -> String { data + "/export/watermarks" }
    /// Our end of the line to the app. The engine writes to the usual one.
    nonisolated(unsafe) private static var out: Int32 = 1

    /// Arguments: the engine's folder, the app's data folder.
    static func run(_ arguments: [String]) -> Never {
        guard arguments.count == 2 else { exit(2) }
        out = dup(1)
        dup2(2, 1)
        signal(SIGPIPE, SIG_IGN)
        let engineFolder = arguments[0], data = arguments[1], config = data + "/export/config", cache = data + "/cache"
        for folder in [config, cache] { try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }

        var callbacks = tt_callbacks()
        callbacks.started = { _, error in
            ExportHelper.answer(ExportAnswer(isStarted: error == nil, problem: error.map { String(cString: $0) }))
            if error != nil { _exit(1) }
        }
        // the photos' LUTs are in the app's own folder; a later option wins
        let texts: [UnsafePointer<CChar>?] = ["--conf", "plugins/darkroom/lut3d/def_path=\(data)/config/luts"].map { (text: String) -> UnsafePointer<CChar>? in UnsafePointer(strdup(text)) } + [nil]
        let engine: OpaquePointer? = texts.withUnsafeBufferPointer { options in
            engineFolder.withCString { engineFolder in
                config.withCString { config in
                    cache.withCString { cache in
                        ":memory:".withCString { library in
                            var settings = tt_config()
                            settings.engine_dir = engineFolder
                            settings.config_dir = config
                            settings.cache_dir = cache
                            settings.library = library
                            settings.options = options.baseAddress
                            return tt_start(&settings, &callbacks, nil)
                        }
                    }
                }
            }
        }
        guard let engine else {
            answer(ExportAnswer(problem: "a folder is missing"))
            _exit(1)
        }
        while let line = readLine() {
            guard let order = try? JSONDecoder().decode(ExportOrder.self, from: Data(line.utf8)) else {
                answer(ExportAnswer(problem: "the recipe can’t be read"))
                continue
            }
            deliver(order, engine, watermarks(in: data))
        }
        _exit(0) // the app is gone, or does not need this any more: also in the middle of a photo
    }

    private static func deliver(_ order: ExportOrder, _ engine: OpaquePointer, _ watermarks: String) {
        final class Box {
            let type: Recipe.FileType, watermark: Watermark?, folder: String
            init(_ recipe: Recipe, _ folder: String) { type = recipe.type; watermark = recipe.watermark; self.folder = folder }
        }
        // a photo without the name on it must not go out
        if let problem = order.recipe.watermark?.problem(in: watermarks) { return answer(ExportAnswer(problem: problem)) }
        order.recipe.copyright.withCString { copyright in
            var recipe = tt_recipe(order.recipe)
            recipe.copyright = copyright
            let box = Unmanaged.passRetained(Box(order.recipe, watermarks))
            if order.recipe.watermark?.isEmpty == false {
                recipe.watermark_context = box.toOpaque() // done comes after it
                recipe.watermark = { context, width, height, stamp in
                    let box = Unmanaged<Box>.fromOpaque(context!).takeUnretainedValue()
                    autoreleasepool {
                        guard let made = box.watermark?.stamp(width: Int(width), height: Int(height), folder: box.folder) else { return }
                        stamp!.pointee = tt_stamp(pixels: made.pixels, width: Int32(made.width), height: Int32(made.height), x: Int32(made.x), y: Int32(made.y))
                    }
                }
            }
            let isTaken = tt_deliver(engine, order.photo, order.settings, &recipe, order.path, { context, result in
                let type = Unmanaged<Box>.fromOpaque(context!).takeRetainedValue().type, result = result!.pointee
                let path = String(cString: result.path), width = Int(result.width), height = Int(result.height)
                var problem = result.problem.map { String(cString: $0) }
                if problem == nil, !ExportHelper.isWhole(path, type, width, height) {
                    unlink(path)
                    problem = "the file came out damaged"
                }
                ExportHelper.answer(ExportAnswer(problem: problem, width: width, height: height))
            }, box.toOpaque())
            if !isTaken { box.release(); answer(ExportAnswer(problem: "the engine is not running")) }
        }
    }

    private static func answer(_ answer: ExportAnswer) {
        guard var line = try? JSONEncoder().encode(answer) else { return }
        line.append(10)
        line.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let n = write(out, bytes.baseAddress! + sent, bytes.count - sent)
                if n <= 0 { return }
                sent += n
            }
        }
    }

    /// The finished file as other programs see it: it opens, has this size, and ends where it
    /// should. Then it is on the disk, too, in case the power goes.
    static func isWhole(_ path: String, _ type: Recipe.FileType, _ width: Int, _ height: Int) -> Bool {
        guard let file = FileHandle(forUpdatingAtPath: path), let length = try? file.seekToEnd(), length > 32 else { return false }
        defer { try? file.close() }
        try? file.seek(toOffset: length - 12)
        let end = (try? file.read(upToCount: 12)) ?? Data()
        switch type {
        case .jpeg: if !end.suffix(2).elementsEqual([0xff, 0xd9]) { return false }
        case .png: if !end[(end.startIndex + 4)...].starts(with: "IEND".utf8) { return false }
        default: break
        }
        try? file.synchronize()
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), CGImageSourceGetType(source) != nil
        else { return type == .avif || type == .jpegxl } // which not every macOS can open
        guard CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) > 0,
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return false }
        return facts[kCGImagePropertyPixelWidth] as? Int == width && facts[kCGImagePropertyPixelHeight] as? Int == height
    }
}

extension tt_recipe {
    init(_ r: Recipe) {
        self.init()
        type = tt_file_type(r.type)
        bits = Int32(r.bits)
        quality = Int32(r.quality)
        size = switch r.size {
        case .full: TT_FULL_SIZE
        case .longEdge: TT_LONG_EDGE
        case .shortEdge: TT_SHORT_EDGE
        case .within: TT_FIT_WITHIN
        case .percent: TT_PERCENT
        }
        width = Int32(r.size == .within ? r.width : r.edge)
        height = Int32(r.height)
        percent = Float(r.percent)
        enlarge = r.enlarges
        color = switch r.realSpace {
        case .displayP3: TT_DISPLAY_P3
        case .adobeRGB: TT_ADOBE_RGB
        case .proPhoto: TT_PROPHOTO_RGB
        case .hdr: TT_HDR_COLOR
        default: TT_SRGB
        }
        metadata = switch r.metadata {
        case .all: TT_METADATA_ALL
        case .copyright: TT_METADATA_COPYRIGHT
        case .none: TT_METADATA_NONE
        }
        location = r.hasLocation
        border = switch r.border {
        case .none: TT_NO_BORDER
        case .even: TT_EVEN_BORDER
        case .shape: TT_SHAPED_BORDER
        }
        border_width = Float(r.borderWidth)
        (shape_width, shape_height, turn) = (Float(r.shapeWidth), Float(r.shapeHeight), r.turnsShape)
        border_color = (Float(r.borderColor >> 16 & 255) / 255, Float(r.borderColor >> 8 & 255) / 255, Float(r.borderColor & 255) / 255)
    }
}

extension tt_file_type {
    init(_ type: Recipe.FileType) {
        self = switch type {
        case .jpeg: TT_JPEG
        case .tiff: TT_TIFF
        case .png: TT_PNG
        case .avif: TT_AVIF
        case .heif: TT_HEIF
        case .jpegxl: TT_JPEG_XL
        }
    }
}

/// The app's end of it: starts the second process, and gives it one file at a time.
@MainActor
final class ExportWorker {
    var onStarted: () -> Void = {}
    var onAnswer: (ExportAnswer) -> Void = { _ in }
    /// It ended by itself, with what it said before if it could not start.
    var onEnded: (String?) -> Void = { _ in }

    private(set) var isReady = false
    var isRunning: Bool { process != nil }
    /// For the measurements.
    var number: Int32? { process?.processIdentifier }

    private var process: Process?, input: FileHandle?, output: FileHandle?
    private var line = Data(), problem: String?

    func start(_ folders: Engine.Folders) {
        guard process == nil, let program = Bundle.main.executableURL else { return }
        let place = folders.data + "/export"
        try? FileManager.default.createDirectory(atPath: place + "/config", withIntermediateDirectories: true)
        // darktable leaves these if it ends in the middle of something, and nobody else uses this folder
        for name in (try? FileManager.default.contentsOfDirectory(atPath: place + "/config")) ?? [] where name.hasSuffix(".lock") {
            unlink(place + "/config/" + name)
        }
        let new = Process(), toHelper = Pipe(), fromHelper = Pipe()
        new.executableURL = program
        new.arguments = [ExportHelper.option, folders.engine, folders.data]
        new.environment = ProcessInfo.processInfo.environment.merging(["MallocSpaceEfficient": "1"]) { $1 }
        new.standardInput = toHelper
        new.standardOutput = fromHelper
        let log = place + "/helper.log"
        FileManager.default.createFile(atPath: log, contents: nil) // only of the last one
        new.standardError = FileHandle(forWritingAtPath: log) ?? FileHandle.nullDevice
        do { try new.run() } catch { return onEnded("the program for exports can’t be started") }

        // a line to a helper that has just ended must not end the app
        _ = fcntl(toHelper.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process = new
        input = toHelper.fileHandleForWriting
        output = fromHelper.fileHandleForReading
        line = Data()
        problem = nil
        fromHelper.fileHandleForReading.readabilityHandler = { [weak self] file in
            let data = file.availableData
            if data.isEmpty { file.readabilityHandler = nil } // the helper has ended
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(data, from: new) } }
        }
    }

    func send(_ order: ExportOrder) {
        guard let input, var line = try? JSONEncoder().encode(order) else { return }
        line.append(10)
        try? input.write(contentsOf: line) // if that fails, received() will hear of the end
    }

    /// Nothing is told about this one any more. It ends at once, also in the middle of a file.
    func stop() {
        guard let process else { return }
        forget()
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    private func forget() {
        output?.readabilityHandler = nil
        try? input?.close()
        (process, input, output, isReady) = (nil, nil, nil, false)
    }

    private func received(_ data: Data, from sender: Process) {
        guard sender === process else { return }
        if data.isEmpty {
            forget()
            return onEnded(problem)
        }
        line.append(data)
        while let end = line.firstIndex(of: 10) {
            let one = line[line.startIndex..<end]
            line = Data(line[line.index(after: end)...])
            guard let answer = try? JSONDecoder().decode(ExportAnswer.self, from: Data(one)) else { continue }
            if isReady { onAnswer(answer) }
            else if answer.isStarted { isReady = true; onStarted() }
            else { problem = answer.problem }
        }
    }
}
