/*
    Metus Obscura: the engine for the Mac apps.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Accelerate
import CoreGraphics
import Foundation
import IOSurface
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

    /// How much of it is too bright and too dark to have any detail.
    func clipped() -> (bright: Double, dark: Double) {
        var bright = 0.0, dark = 0.0
        tt_frame_clipped(raw, &bright, &dark)
        return (bright, dark)
    }
}

/// A photo in the library.
struct Photo: Identifiable {
    struct Marks: Equatable {
        var stars = 0
        var label = Label.none
        var rejected = false
        /// Not in the library any more. The file is still there.
        var removed = false
        var tags: [String] = []
        /// What the user calls this version of the photo.
        var version = ""
        /// The number of the photo on top of its stack, or 0. See Stacks.swift.
        var stack: Int32 = 0
    }

    enum Label: Int, CaseIterable {
        case none, red, yellow, green, blue, purple
    }

    let id: Int32
    var path: String, name: String
    let folder: String
    let isRaw: Bool
    /// As in EXIF: 1 is upright, from 5 on width and height change places.
    let orientation: Int
    let width: Int, height: Int
    let taken: Date?
    let exposure: Double, aperture: Double, iso: Double, focalLength: Double
    let camera: String, lens: String
    /// The part of camera before the model.
    let maker: String
    /// The first name, if the photo was renamed.
    var original: String
    let title: String, text: String
    /// Where it was taken, or "": country, state and town with "/" between them. See Filter.Field.town.
    var place = ""
    var edited: Bool
    var exported: Bool
    let imported: Date
    var marks: Marks
    /// Several photos of the library can have the same file, each with its own edits and
    /// marks. This is 0 for the first one.
    var version = 0
    /// Whether there are others.
    var hasVersions = false
    /// A JPEG or HEIF that belongs to a raw file which is in the library too: they are one photo, and this
    /// one is not shown. It is only here so that it goes where the raw file goes.
    var isPaired = false
    /// The other way round: the ending of the JPEG or HEIF that belongs to this
    /// raw file, "HIF + JPG" if it has both, or "".
    var pairedWith = ""
    /// Whether nobody sees it, whatever the filters are.
    var isHidden: Bool { marks.removed || isPaired }

    /// Which version this is, in words, or nil if there is nothing to tell apart.
    var versionWords: String? { marks.version.isEmpty ? (hasVersions ? "Version \(version + 1)" : nil) : marks.version }
    /// With the version, for places that only have one line.
    var fullName: String { versionWords.map { "\(name), \($0)" } ?? name }
}

extension Photo {
    init(_ item: tt_item) {
        id = item.marks.id
        path = String(cString: item.path)
        name = (path as NSString).lastPathComponent
        folder = (path as NSString).deletingLastPathComponent
        isRaw = item.raw
        orientation = Int(item.orientation)
        width = Int(item.width)
        height = Int(item.height)
        taken = item.taken == 0 ? nil : Date(timeIntervalSince1970: Double(item.taken))
        exposure = Double(item.exposure)
        aperture = Double(item.aperture)
        iso = Double(item.iso)
        focalLength = Double(item.focal_length)
        camera = String(cString: item.camera)
        lens = String(cString: item.lens)
        maker = String(cString: item.maker)
        original = String(cString: item.original)
        title = String(cString: item.title)
        text = String(cString: item.description)
        if item.place.pointee != 0 { place = [item.country, item.region, item.place].map { String(cString: $0) }.joined(separator: "/") }
        edited = item.edited
        exported = item.exported
        imported = Date(timeIntervalSince1970: Double(item.imported))
        marks = Marks(item.marks)
        version = Int(item.version)
        isPaired = item.paired
    }
}

extension Photo.Marks {
    init(_ marks: tt_marks) {
        self.init(stars: Int(marks.stars), label: Photo.Label(rawValue: Int(marks.label)) ?? .none,
                  rejected: marks.rejected, removed: marks.removed,
                  tags: marks.tags.map { String(cString: $0).split(separator: "\n").map(String.init) } ?? [],
                  version: marks.version.map { String(cString: $0) } ?? "", stack: marks.stack)
    }
}

/// What the user has set for a photo, one number for each control.
struct Adjust: Equatable {
    var raw = tt_adjust()

    subscript(_ control: tt_control) -> Float {
        get { withUnsafeBytes(of: raw) { $0.load(fromByteOffset: Int(control.rawValue) * 4, as: Float.self) } }
        set { withUnsafeMutableBytes(of: &raw) { $0.storeBytes(of: newValue, toByteOffset: Int(control.rawValue) * 4, as: Float.self) } }
    }

    /// A curve's points, from left to right. None if it changes nothing.
    subscript(_ curve: tt_curve) -> [SIMD2<Float>] {
        get {
            withUnsafeBytes(of: raw) { bytes in
                let at = Self.curves + Int(curve.rawValue) * MemoryLayout<tt_shape>.stride
                let count = min(max(Int(bytes.load(fromByteOffset: at, as: Int32.self)), 0), Self.mostPoints)
                return (0..<count).map { k in
                    SIMD2(bytes.load(fromByteOffset: at + 4 + 4 * k, as: Float.self),
                          bytes.load(fromByteOffset: at + 4 + 4 * (Self.mostPoints + k), as: Float.self))
                }
            }
        }
        set {
            withUnsafeMutableBytes(of: &raw) { bytes in
                let at = Self.curves + Int(curve.rawValue) * MemoryLayout<tt_shape>.stride
                bytes.storeBytes(of: Int32(min(newValue.count, Self.mostPoints)), toByteOffset: at, as: Int32.self)
                for k in 0..<Self.mostPoints {
                    let point = k < newValue.count ? newValue[k] : .zero
                    bytes.storeBytes(of: point.x, toByteOffset: at + 4 + 4 * k, as: Float.self)
                    bytes.storeBytes(of: point.y, toByteOffset: at + 4 + 4 * (Self.mostPoints + k), as: Float.self)
                }
            }
        }
    }

    /// Point colors, as many as there can be.
    subscript(point k: Int) -> tt_point {
        get { withUnsafeBytes(of: raw) { $0.load(fromByteOffset: Self.points + k * MemoryLayout<tt_point>.stride, as: tt_point.self) } }
        set { withUnsafeMutableBytes(of: &raw) { $0.storeBytes(of: newValue, toByteOffset: Self.points + k * MemoryLayout<tt_point>.stride, as: tt_point.self) } }
    }

    /// The engine's name for a look from a file, or "" for none.
    var lut: String {
        get { text(raw.lut) }
        set { write(newValue, to: &raw.lut) }
    }
    /// The film's and the paper's id, or "" for none and for the film's usual paper.
    var film: String {
        get { text(raw.film) }
        set { write(newValue, to: &raw.film) }
    }
    var paper: String {
        get { text(raw.paper) }
        set { write(newValue, to: &raw.paper) }
    }
    /// The id of the lens that was chosen, or "" for what the file says.
    var lens: String {
        get { text(raw.lens) }
        set { write(newValue, to: &raw.lens) }
    }

    static let mostPoints = Int(TT_CURVE_POINTS), mostColors = Int(TT_POINTS)
    private static let curves = MemoryLayout<tt_adjust>.offset(of: \.curves)!, points = MemoryLayout<tt_adjust>.offset(of: \.points)!

    static func == (a: Adjust, b: Adjust) -> Bool {
        (0..<TT_CONTROLS.rawValue).allSatisfy { a[tt_control($0)] == b[tt_control($0)] }
            && (0..<TT_CURVES.rawValue).allSatisfy { a[tt_curve($0)] == b[tt_curve($0)] }
            && (0..<mostColors).allSatisfy { a[point: $0] == b[point: $0] } && a.lut == b.lut && a.film == b.film && a.paper == b.paper && a.lens == b.lens
    }

    static func range(_ control: tt_control) -> ClosedRange<Float> {
        var low: Float = 0, high: Float = 0
        _ = tt_control_name(control, &low, &high)
        return low...high
    }
}

/// C keeps a text as a row of bytes that ends with 0.
func text<Bytes>(_ bytes: Bytes) -> String {
    withUnsafeBytes(of: bytes) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
}
func write<Bytes>(_ text: String, to bytes: inout Bytes) {
    withUnsafeMutableBytes(of: &bytes) { bytes in
        bytes.initializeMemory(as: UInt8.self, repeating: 0)
        bytes.copyBytes(from: text.utf8.prefix(bytes.count - 1))
    }
}

/// A film, or a paper that films are printed on.
struct Stock: Equatable {
    let id: String, name: String
    let isPaper: Bool, isSlide: Bool, isGray: Bool

    fileprivate init(_ raw: tt_stock) {
        (id, name) = (text(raw.id), text(raw.name))
        (isPaper, isSlide, isGray) = (raw.paper, raw.slide, raw.gray)
    }
}

extension tt_point: @retroactive Equatable {
    public static func == (a: tt_point, b: tt_point) -> Bool {
        a.state == b.state && a.hue == b.hue && a.chroma == b.chroma && a.lightness == b.lightness
            && a.turn == b.turn && a.saturation == b.saturation && a.light == b.light && a.range == b.range
    }
}

/// Where on a curve everything in the open photo is.
struct CurvePhoto {
    let photo: Int32, curve: tt_curve
    /// Whose curve it is, if it is an area's.
    let area: Int32?
    /// The first and last place of the histogram.
    let from: Float, to: Float
    let histogram: [Float]
    /// One for each pixel of a small picture, or -1 if it has none.
    let places: [Float], width: Int, height: Int

    /// The place on the curve of a place in the photo, from 0 to 1.
    func place(at point: CGPoint) -> Float? {
        guard width > 0, height > 0 else { return nil }
        let x = min(max(Int(point.x * Double(width)), 0), width - 1), y = min(max(Int(point.y * Double(height)), 0), height - 1)
        let place = places[y * width + x]
        return place < 0 ? nil : place
    }
}

/// The photo that is open for editing.
struct OpenPhoto {
    let id: Int32
    /// Of the finished photo, before any crop.
    let width: Int, height: Int
    let camera: String
    let isRaw: Bool, isMonochrome: Bool
    let sheet: tt_sheet
    let lens: tt_lens_state, lensName: String
    /// As the file tells them, in mm and as f-number, or 0.
    let focalLength: Float, aperture: Float
    /// As it was stored, and without any changes.
    let adjust: Adjust, start: Adjust
    let areas: [Area]
    let retouch: Retouch
}

/// One that can be chosen if the file does not say which it was.
struct Lens: Identifiable, Equatable {
    let id: String, maker: String, model: String
    /// In mm.
    let lengths: ClosedRange<Float>
    let needsAdapter: Bool
    var zooms: Bool { lengths.lowerBound < lengths.upperBound }

    init(_ lens: tt_lens) {
        id = String(cString: lens.id)
        maker = String(cString: lens.maker)
        model = String(cString: lens.model)
        lengths = lens.shortest...max(lens.shortest, lens.longest)
        needsAdapter = lens.adapter
    }

    /// Without the maker, if the model begins with it.
    var name: String {
        guard model.lowercased().hasPrefix(maker.lowercased() + " ") else { return model }
        return String(model.dropFirst(maker.count + 1))
    }

    /// Whether all these words are in its name; "35mm f1.4" finds "35 mm f/1.4", too.
    func matches(_ words: String) -> Bool {
        let own = Self.plain("\(maker) \(model)").filter { $0 != " " }
        return Self.plain(words).split(separator: " ").allSatisfy { own.contains($0) }
    }
    private static func plain(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).replacingOccurrences(of: "/", with: "")
    }
}

/// What is kept of the photo, in its own pixels.
struct Outline: Equatable {
    /// The whole photo after it was straightened, with its empty corners.
    let whole: CGSize
    let box: CGRect

    init(_ sheet: tt_sheet, _ adjust: Adjust) {
        var sheet = sheet, raw = adjust.raw, outline = tt_outline()
        tt_outline_of(&sheet, &raw, &outline)
        whole = CGSize(width: Int(outline.whole_width), height: Int(outline.whole_height))
        box = CGRect(x: Int(outline.left), y: Int(outline.top), width: Int(outline.width), height: Int(outline.height))
    }
}

extension Adjust {
    /// The crop after a side, a corner or all of it (0) was dragged this far, in the photo's pixels.
    func draggingCrop(_ handle: tt_handles, by way: CGSize, _ sheet: tt_sheet) -> Adjust {
        var sheet = sheet, from = raw, to = tt_adjust()
        tt_drag_crop(&sheet, &from, Int32(handle.rawValue), Float(way.width), Float(way.height), &to)
        return Adjust(raw: to)
    }
    mutating func shapeCrop(_ shape: tt_crop_shape, _ width: Float, _ height: Float, _ sheet: tt_sheet) {
        var sheet = sheet
        tt_shape_crop(&sheet, &raw, shape, width, height)
    }
    mutating func swapCrop() { tt_swap_crop(&raw) }
    mutating func turn(_ how: tt_turning) { tt_turn(&raw, how) }
    /// What Straighten has to be for a line between these places of the whole photo to be level or upright.
    func leveling(_ from: CGPoint, _ to: CGPoint, _ sheet: tt_sheet) -> Float {
        var sheet = sheet, now = raw
        return tt_level(&sheet, &now, [Float(from.x), Float(from.y)], [Float(to.x), Float(to.y)])
    }
}

/// What came in since the last report of an import.
struct ImportNews {
    var folder = ""
    /// The first two are files, the others photos: a raw file and its JPEG or HEIF are one.
    var done = 0, total = 0, added = 0, skipped = 0
    var photos: [Photo] = []
    /// The file could not be read, or was added although a part of it is missing.
    var problems: [(path: String, reason: String, isAdded: Bool)] = []
    var finished = false
}

/// How far looks are that go to many photos.
struct Pasting {
    let step: Int32, photo: Int32
    /// Its adjustments now, if it is the open photo and they have changed.
    let open: Adjust?
    let problem: String?
    let done: Int, total: Int, changed: Int
    let finished: Bool
}

/// The bridge for Swift. Call it from the main thread; answers arrive there too.
/// between() can be called from any thread.
final class Engine: @unchecked Sendable {
    struct Folders {
        var engine: String
        var data: String
        var library: String
    }

    var onStarted: (String?) -> Void = { _ in }
    var onOpened: (OpenPhoto?, _ error: String?) -> Void = { _, _ in }
    var onFrame: (Frame) -> Void = { _ in }
    var onSaved: (_ path: String, _ error: String?) -> Void = { _, _ in }
    var onImport: (ImportNews) -> Void = { _ in }
    var onThumbnail: (_ photo: Int32, CGImage?) -> Void = { _, _ in }
    /// What renderFull() asked for.
    var onFull: (_ photo: Int32, IOSurfaceRef?) -> Void = { _, _ in }
    var onUnsaved: (_ photo: Int32) -> Void = { _ in }
    /// The adjustments are in the library, or an error says why not.
    var onAdjusted: (_ photo: Int32, _ isEdited: Bool, _ error: String?) -> Void = { _, _, _ in }
    /// New scopes, on a thread of their own. The data is only there during the call.
    var onScopes: ((UnsafePointer<tt_scopes>) -> Void)?
    /// What findWhite() asked for; nil if the place or the photo has no answer.
    var onWhite: (_ photo: Int32, (temperature: Float, tint: Float)?) -> Void = { _, _ in }
    /// The answer to findUpright(), or nil if there are no lines to go by.
    var onUpright: (_ photo: Int32, (straighten: Float, vertical: Float, horizontal: Float)?) -> Void = { _, _ in }

    var onPasting: (Pasting) -> Void = { _ in }
    var onCurve: (CurvePhoto) -> Void = { _ in }
    /// What findColor() asked for.
    var onColor: (_ photo: Int32, (hue: Float, chroma: Float, lightness: Float)?) -> Void = { _, _ in }

    /// Where the photo that is shown comes from.
    var onPlaces: (PhotoPlaces) -> Void = { _ in }
    var onMask: (MaskPicture) -> Void = { _ in }
    /// What findObject() asked for. If it was asked more than once, only the last one counts.
    var onObject: (FoundObject) -> Void = { _ in }

    private(set) var handle: OpaquePointer?
    private let lock = NSLock()
    private var news: ImportNews? // on its way to the main thread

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
            let photo = photo.map { p in
                OpenPhoto(id: p.pointee.id, width: Int(p.pointee.width), height: Int(p.pointee.height),
                          camera: String(cString: p.pointee.camera), isRaw: p.pointee.raw, isMonochrome: p.pointee.monochrome,
                          sheet: p.pointee.sheet, lens: p.pointee.lens, lensName: String(cString: p.pointee.lens_name),
                          focalLength: p.pointee.focal_length, aperture: p.pointee.aperture,
                          adjust: Adjust(raw: p.pointee.adjust), start: Adjust(raw: p.pointee.start),
                          areas: UnsafeBufferPointer(start: p.pointee.areas, count: Int(p.pointee.area_count)).map(Area.init),
                          retouch: Retouch(p.pointee.retouch))
            }
            let error = error.map { String(cString: $0) }
            Engine.main(context) { $0.onOpened(photo, error) }
        }
        callbacks.adjusted = { context, id, isEdited, error in
            let error = error.map { String(cString: $0) }
            Engine.main(context) { $0.onAdjusted(id, isEdited, error) }
        }
        callbacks.white = { context, id, isFound, temperature, tint in
            Engine.main(context) { $0.onWhite(id, isFound ? (temperature, tint) : nil) }
        }
        callbacks.upright = { context, id, isFound, straighten, vertical, horizontal in
            Engine.main(context) { $0.onUpright(id, isFound ? (straighten, vertical, horizontal) : nil) }
        }
        callbacks.curve = { context, curve in
            guard let c = curve?.pointee, let histogram = c.histogram, let places = c.places else { return }
            let news = CurvePhoto(photo: c.photo, curve: c.curve, area: c.area == 0 ? nil : c.area, from: c.from, to: c.to,
                                  histogram: Array(UnsafeBufferPointer(start: histogram, count: Int(TT_CURVE_STEPS))),
                                  places: Array(UnsafeBufferPointer(start: places, count: Int(c.width) * Int(c.height))),
                                  width: Int(c.width), height: Int(c.height))
            Engine.main(context) { $0.onCurve(news) }
        }
        callbacks.pasting = { context, news in
            guard let n = news?.pointee else { return }
            let pasting = Pasting(step: n.step, photo: n.photo, open: n.open.map { Adjust(raw: $0.pointee) }, problem: n.problem.map { String(cString: $0) },
                                  done: Int(n.done), total: Int(n.total), changed: Int(n.photos_changed), finished: n.finished)
            Engine.main(context) { $0.onPasting(pasting) }
        }
        callbacks.color = { context, id, isFound, hue, chroma, lightness in
            Engine.main(context) { $0.onColor(id, isFound ? (hue, chroma, lightness) : nil) }
        }
        Engine.listen(&callbacks)
        if onScopes != nil {
            callbacks.scopes = { context, scopes in
                guard let context, let scopes else { return }
                Unmanaged<Engine>.fromOpaque(context).takeUnretainedValue().onScopes?(scopes)
            }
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
        callbacks.importing = { context, step in
            guard let context, let step else { return }
            Unmanaged<Engine>.fromOpaque(context).takeUnretainedValue().gather(step.pointee)
        }
        callbacks.thumbnail = { context, thumbnail in
            guard let thumbnail else { return }
            let id = thumbnail.pointee.id
            if thumbnail.pointee.full {
                let surface = Engine.surface(thumbnail.pointee)
                Engine.main(context) { $0.onFull(id, surface) }
            } else {
                let image = Engine.image(thumbnail.pointee)
                Engine.main(context) { $0.onThumbnail(id, image) }
            }
        }
        callbacks.unsaved = { context, id in
            Engine.main(context) { $0.onUnsaved(id) }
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

    static func main(_ context: UnsafeMutableRawPointer?, _ work: @escaping (Engine) -> Void) {
        guard let context else { return }
        let engine = Unmanaged<Engine>.fromOpaque(context).takeUnretainedValue()
        DispatchQueue.main.async { work(engine) }
    }

    func stop() {
        tt_stop(handle)
        handle = nil
    }

    func open(_ path: String) { handle.map { tt_open($0, path) } }
    func open(_ photo: Int32) { handle.map { tt_open_photo($0, photo) } }
    /// Without this the engine has the photo's file open.
    func close() { handle.map { tt_close($0) } }
    /// Nothing happens if another photo is open by now.
    @discardableResult
    func set(_ adjust: Adjust, of photo: Int32) -> UInt64 {
        var raw = adjust.raw
        return handle.map { tt_set_adjust($0, photo, &raw) } ?? 0
    }
    /// Keep a copy of a .cube or .png file. Returns its name for Adjust, or why it can't be used.
    func addLUT(_ file: String) -> (name: String, problem: String?) {
        var adjust = Adjust()
        guard let handle else { return ("", nil) }
        let problem = withUnsafeMutableBytes(of: &adjust.raw.lut) { tt_add_lut(handle, file, $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
        return (adjust.lut, problem.map { String(cString: $0) })
    }
    func hasLUT(_ name: String) -> Bool { handle.map { tt_has_lut($0, name) } ?? false }
    /// All the copies.
    var luts: [String] {
        guard let handle else { return [] }
        var adjust = Adjust(), names: [String] = []
        while withUnsafeMutableBytes(of: &adjust.raw.lut, { tt_lut(handle, Int32(names.count), $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }) {
            names.append(adjust.lut)
        }
        return names
    }
    /// The films and papers that there is data for, in the order to show them in.
    var stocks: [Stock] {
        guard let handle else { return [] }
        return (0...).lazy.map { tt_film(handle, $0) }.prefix { $0 != nil }.map { Stock($0!.pointee) }
    }
    /// What this film is printed on if nothing else is chosen.
    func usualPaper(of film: String) -> Stock? { handle.flatMap { tt_film_paper($0, film) }.map { Stock($0.pointee) } }
    /// The lenses that can be chosen for this photo. This takes up to a second.
    func lenses(for photo: Int32) -> [Lens] {
        guard let handle else { return [] }
        final class All { var lenses: [Lens] = [] }
        let all = All()
        withExtendedLifetime(all) {
            tt_lenses(handle, photo, { context, lens in
                guard let context, let lens = lens?.pointee else { return }
                Unmanaged<All>.fromOpaque(context).takeUnretainedValue().lenses.append(Lens(lens))
            }, Unmanaged.passUnretained(all).toOpaque())
        }
        return all.lenses.sorted {
            let order = $0.maker.localizedStandardCompare($1.maker)
            return order == .orderedSame ? $0.model.localizedStandardCompare($1.model) == .orderedAscending : order == .orderedAscending
        }
    }
    /// What will probably move next.
    func focus(_ part: Part) { handle.map { tt_focus_control($0, part.number) } }
    enum Part {
        case control(tt_control), curve(tt_curve)
        case point(Int) // what a point color does
        case range(Int) // and to which colors
        case lut, film, paper, lens

        var number: Int32 {
            let curves = Int32(TT_CONTROLS.rawValue), points = curves + Int32(TT_CURVES.rawValue)
            return switch self {
            case .control(let control): Int32(control.rawValue)
            case .curve(let curve): curves + Int32(curve.rawValue)
            case .point(let k): points + Int32(k)
            case .range(let k): points + TT_POINTS + Int32(k)
            case .lut: points + 2 * TT_POINTS
            case .film: points + 2 * TT_POINTS + 1
            case .paper: points + 2 * TT_POINTS + 2
            case .lens: points + 2 * TT_POINTS + 3
            }
        }
    }
    /// The curves to hear about in onCurve.
    func watch(_ curves: [tt_curve]) { handle.map { tt_watch_curves($0, curves.reduce(0) { $0 | 1 << $1.rawValue }) } }
    func findColor(at place: CGPoint) { handle.map { tt_find_color($0, Float(place.x), Float(place.y)) } }
    /// Everything but what this point color reaches turns gray.
    func showRange(of point: Int?) { handle.map { tt_show_range($0, Int32(point ?? -1)) } }
    func setScopes(_ kinds: Int) { handle.map { tt_set_scopes($0, Int32(kinds)) } }
    func showOriginal(_ original: Bool) { handle.map { tt_show_original($0, original) } }
    /// The photo as it is before the crop.
    func showWhole(_ whole: Bool) { handle.map { tt_show_whole($0, whole) } }
    /// The light in which this place would be gray, from 0 to 1, or the whole photo.
    func findWhite(at place: CGPoint?) { handle.map { tt_find_white($0, Float(place?.x ?? -1), Float(place?.y ?? -1)) } }
    /// Lines in the photo that should be upright or level.
    func findUpright() { handle.map { tt_find_upright($0) } }
    func export(to path: String) { handle.map { tt_export($0, path) } }
    func saveSettings(to path: String) { handle.map { tt_save_settings($0, path) } }
    func focus(_ module: String) { handle.map { tt_focus($0, module) } }
    func setHeadroom(_ headroom: Float) { handle.map { tt_set_headroom($0, headroom) } }
    func dragBegan() { handle.map { tt_drag_began($0) } }
    func dragEnded() { handle.map { tt_drag_ended($0) } }

    /// Show the whole photo in this many screen pixels.
    func fit(width: Int, height: Int) { show(width: width, height: height, zoom: 0, center: CGPoint(x: 0.5, y: 0.5)) }

    /// zoom is screen pixels for one pixel of the photo, or 0 for the whole photo.
    func show(width: Int, height: Int, zoom: Float, center: CGPoint) {
        var view = tt_view(width: Int32(width), height: Int32(height), zoom: zoom, center_x: Float(center.x), center_y: Float(center.y))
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

    // MARK: the look of many photos

    /// What was changed in a photo, for pasteLook().
    func copyLook(of photo: Int32) -> String {
        guard let handle, let text = tt_copy_look(handle, photo) else { return "" }
        defer { free(text) }
        return String(cString: text)
    }
    /// One bit for each panel that has changes in it.
    static func panels(of look: String) -> UInt32 { tt_look_panels(look) }
    /// Returns the number of the step that restoreLooks() takes back. What happens comes to onPasting.
    func pasteLook(_ look: String, _ panels: UInt32, to photos: [Int32]) -> Int32 {
        handle.map { tt_paste_look($0, photos, Int32(photos.count), look, panels) } ?? 0
    }
    func stopPasting() { handle.map { tt_stop_pasting($0) } }
    func restoreLooks(_ step: Int32, after: Bool) { handle.map { tt_restore_looks($0, step, after) } }
    func forgetLooks(_ step: Int32) { handle.map { tt_forget_looks($0, step) } }

    // MARK: the library

    func library() -> [Photo] {
        var count: Int32 = 0
        guard let handle, let items = tt_library(handle, &count) else { return [] }
        defer { tt_items_free(items, count) }
        return (0..<Int(count)).map { Photo(items[$0]) }
    }

    func importFolder(_ path: String) { handle.map { tt_import($0, path) } }
    func stopImport() { handle.map { tt_import_stop($0) } }

    typealias Changes = [(id: Int32, marks: Photo.Marks)]

    func setStars(_ stars: Int, of photos: [Int32]) -> Changes { mark(photos, TT_STARS, stars) }
    func setLabel(_ label: Photo.Label, of photos: [Int32]) -> Changes { mark(photos, TT_LABEL, label.rawValue) }
    func setRejected(_ rejected: Bool, of photos: [Int32]) -> Changes { mark(photos, TT_REJECTED, rejected ? 1 : 0) }
    func setTag(_ tag: String, _ on: Bool, of photos: [Int32]) -> Changes {
        changes { tt_tag($0, photos, Int32(photos.count), tag, on, $1) }
    }
    /// The stack that each photo goes to, see Stacks.swift.
    func setStacks(_ stacks: [Int32: Int32]) -> Changes {
        let photos = stacks.keys.sorted()
        return changes { tt_stack($0, photos, photos.map { stacks[$0]! }, Int32(photos.count), $1) }
    }
    /// From the library only, never from the disk.
    func remove(_ photos: [Int32]) -> Changes { changes { tt_remove($0, photos, Int32(photos.count), $1) } }
    func undo() -> Changes { changes { tt_undo($0, $1) } }
    func redo() -> Changes { changes { tt_redo($0, $1) } }

    private func mark(_ photos: [Int32], _ kind: tt_mark_kind, _ value: Int) -> Changes {
        changes { tt_mark($0, photos, Int32(photos.count), kind, Int32(value), $1) }
    }

    private func changes(_ call: (OpaquePointer, UnsafeMutablePointer<Int32>) -> UnsafeMutablePointer<tt_marks>?) -> Changes {
        var count: Int32 = 0
        guard let handle, let marks = call(handle, &count) else { return [] }
        defer { free(marks) }
        return (0..<Int(count)).map { (marks[$0].id, Photo.Marks(marks[$0])) }
    }

    /// One more version of each of these photos, which begins as the photo is now. `done` comes to the
    /// main thread with those that could be stored, in the same order. One step for undo().
    func newVersions(of photos: [Int32], _ done: @escaping ([Photo]) -> Void) {
        final class Box { let done: ([Photo]) -> Void; init(_ done: @escaping ([Photo]) -> Void) { self.done = done } }
        let box = Unmanaged.passRetained(Box(done))
        let isAccepted = handle.map {
            tt_new_versions($0, photos, Int32(photos.count), { context, items, count in
                let box = Unmanaged<Box>.fromOpaque(context!).takeRetainedValue()
                let all = items.map { items in (0..<Int(count)).map { Photo(items[$0]) } } ?? []
                DispatchQueue.main.async { box.done(all) }
            }, box.toOpaque())
        } ?? false
        if !isAccepted { DispatchQueue.main.async { box.takeRetainedValue().done([]) } }
    }
    func nameVersion(_ name: String, of photo: Int32) -> Changes { changes { tt_name_version($0, photo, name, $1) } }

    /// Threads that are reading a file. The program must not end under them: that takes away what they use.
    private static let readers = DispatchGroup(), readersLock = NSLock()
    nonisolated(unsafe) private static var isEnding = false

    private static func reading<Result>(_ read: () -> Result?) -> Result? {
        readersLock.lock()
        let goesOn = !isEnding
        if goesOn { readers.enter() }
        readersLock.unlock()
        guard goesOn else { return nil }
        defer { readers.leave() }
        return read()
    }

    /// Before the program ends: preview() and look() find nothing from now on, and those that are at it finish.
    /// A disk that doesn't answer is not waited for much longer than this. False if one is still reading.
    @discardableResult
    static func endReading(within seconds: Double = 5) -> Bool {
        readersLock.lock()
        isEnding = true
        readersLock.unlock()
        return readers.wait(timeout: .now() + seconds) == .success
    }

    /// The camera's own picture in a raw file, on any thread.
    static func preview(_ path: String, atLeast pixels: Int) -> Data? {
        var bytes: UnsafeMutableRawPointer?, length = 0, width: Int32 = 0, height: Int32 = 0
        guard reading({ tt_preview(path, Int32(pixels), &bytes, &length, &width, &height) }) == true, let bytes else { return nil }
        return Data(bytesNoCopy: bytes, count: length, deallocator: .free)
    }

    /// Have the engine make a picture; it comes to onThumbnail.
    func renderThumbnail(_ photo: Int32, atLeast pixels: Int) {
        handle.map { tt_render_thumbnail($0, photo, Int32(pixels)) }
    }

    /// The same at full size, in this order. Replaces what was asked for before.
    func renderFull(_ photos: [Int32]) { handle.map { tt_render_full($0, photos, Int32(photos.count)) } }

    /// If the end of a raw file is missing. On any thread.
    static func isCutOff(_ path: String) -> Bool { tt_is_cut_off(path) }

    /// The endings of files that can be photos, in small letters.
    static let photoEndings: [String] = {
        var all: [String] = [], next = tt_photo_endings()
        while let ending = next?.pointee { all.append(String(cString: ending).lowercased()); next = next?.advanced(by: 1) }
        return all
    }()

    static func isDocument(_ folder: String) -> Bool { tt_is_document(folder) }

    /// When and with what the photo in a file was taken that is not in the library. The
    /// rest is empty. On any thread.
    static func look(_ path: String) -> Photo? {
        guard let item = reading({ tt_look(path) }) else { return nil }
        defer { tt_items_free(item, 1) }
        return Photo(item.pointee)
    }

    /// Add one photo that got here a moment ago, with the name it had before. Comes back with
    /// it, unless it is there already or can't be read. Only inside between().
    func add(_ path: String, original: String, imported: Date) -> (photos: [Photo], problem: String?) {
        guard let handle else { return ([], nil) }
        var count: Int32 = 0, problem: UnsafePointer<CChar>?
        let items = tt_add(handle, path, original, Int64(imported.timeIntervalSince1970), &count, &problem)
        defer { if let items { tt_items_free(items, count) } }
        return (items.map { items in (0..<Int(count)).map { Photo(items[$0]) } } ?? [], problem.map { String(cString: $0) })
    }

    /// Do this while the engine reads no photo, on a thread of the library's own.
    /// Comes back at once.
    func between(_ work: @escaping () -> Void) {
        final class Box { let work: () -> Void; init(_ work: @escaping () -> Void) { self.work = work } }
        let box = Unmanaged.passRetained(Box(work))
        let isAccepted = handle.map { tt_between($0, { Unmanaged<Box>.fromOpaque($0!).takeRetainedValue().work() }, box.toOpaque()) } ?? false
        if !isAccepted { box.release() }
    }

    /// Photos whose files have other names now, with all their versions. All are stored or
    /// none. Only inside between().
    func setNames(_ names: [(id: Int32, name: String)]) -> Bool {
        guard let handle else { return false }
        guard !names.isEmpty else { return true }
        let texts = names.map { strdup($0.name) }
        defer { texts.forEach { free($0) } }
        let list = zip(names, texts).map { tt_name(id: $0.id, name: UnsafePointer($1)) }
        return tt_set_names(handle, list, Int32(list.count))
    }

    // MARK: export

    /// Whether the engine can write this kind of file.
    func canWrite(_ type: tt_file_type) -> Bool { handle.map { tt_can_write($0, type) } ?? false }

    /// Write down the photos' edits as they are now, one file for each photo in this folder.
    /// `done` comes to the main thread. If there is no file afterwards, it did not work.
    func freeze(_ photos: Set<Int32>, into folder: String, _ done: @escaping () -> Void) {
        final class Box { let done: () -> Void; init(_ done: @escaping () -> Void) { self.done = done } }
        let box = Unmanaged.passRetained(Box(done)), ids = photos.sorted()
        let isAccepted = !ids.isEmpty && handle.map {
            tt_freeze($0, ids, Int32(ids.count), folder, { context, _ in
                let box = Unmanaged<Box>.fromOpaque(context!).takeRetainedValue()
                DispatchQueue.main.async { box.done() }
            }, box.toOpaque())
        } ?? false
        if !isAccepted { DispatchQueue.main.async { box.takeRetainedValue().done() } }
    }

    func setExported(_ photo: Int32) { handle.map { tt_set_exported($0, photo) } }

    /// Memory that the screen can show without a copy.
    static func surface(width: Int, height: Int, _ space: CGColorSpace) -> IOSurfaceRef? {
        let row = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, width * 4)
        let surface = IOSurfaceCreate([kIOSurfaceWidth: width, kIOSurfaceHeight: height, kIOSurfaceBytesPerElement: 4,
                                       kIOSurfaceBytesPerRow: row, kIOSurfacePixelFormat: 0x42475241] as CFDictionary) // BGRA
        if let surface, let profile = space.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, profile) }
        return surface
    }

    private static func surface(_ t: tt_thumbnail) -> IOSurfaceRef? {
        guard let pixels = t.pixels, let space = CGColorSpace(name: t.adobe_rgb ? CGColorSpace.adobeRGB1998 : CGColorSpace.sRGB),
              let surface = surface(width: Int(t.width), height: Int(t.height), space) else { return nil }
        IOSurfaceLock(surface, [], nil)
        defer { IOSurfaceUnlock(surface, [], nil) }
        var from = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: pixels), height: vImagePixelCount(t.height),
                                 width: vImagePixelCount(t.width), rowBytes: Int(t.width) * 4)
        var to = vImage_Buffer(data: IOSurfaceGetBaseAddress(surface), height: from.height, width: from.width,
                               rowBytes: IOSurfaceGetBytesPerRow(surface))
        vImagePermuteChannels_ARGB8888(&from, &to, [2, 1, 0, 3], vImage_Flags(kvImageNoFlags))
        return surface
    }

    private static func image(_ t: tt_thumbnail) -> CGImage? {
        guard let pixels = t.pixels, t.width > 0, t.height > 0,
              let space = CGColorSpace(name: t.adobe_rgb ? CGColorSpace.adobeRGB1998 : CGColorSpace.sRGB),
              let data = CGDataProvider(data: Data(bytes: pixels, count: Int(t.width * t.height) * 4) as CFData)
        else { return nil }
        return CGImage(width: Int(t.width), height: Int(t.height), bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: Int(t.width) * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .relativeColorimetric)
    }

    /// Photos can come in faster than the screen changes: put them together.
    private func gather(_ step: tt_import_step) {
        lock.lock()
        defer { lock.unlock() }
        let waiting = news != nil
        var all = news ?? ImportNews()
        all.folder = String(cString: step.folder)
        (all.done, all.total) = (Int(step.done), Int(step.total))
        (all.added, all.skipped) = (Int(step.added), Int(step.skipped))
        if let item = step.item { all.photos.append(Photo(item.pointee)) }
        if let path = step.problem_path, let problem = step.problem {
            all.problems.append((String(cString: path), String(cString: problem), step.item != nil))
        }
        all.finished = step.finished
        news = all
        // an end is told by itself, so that the next import does not hide it
        if step.finished || !waiting {
            DispatchQueue.main.asyncAfter(deadline: .now() + (step.finished ? 0 : 0.05)) { [weak self] in self?.tell() }
        }
        if step.finished {
            ended.append(all)
            news = nil
        }
    }

    private var ended: [ImportNews] = []

    private func tell() {
        lock.lock()
        let all = ended + (news.map { [$0] } ?? [])
        ended = []
        news = nil
        lock.unlock()
        all.forEach(onImport)
    }
}
