/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import SwiftUI
@preconcurrency import Vision // what it finds in a picture never changes, so any thread may read it

/// Looks for shots that were taken one after the other and look alike. Nothing changes before somebody agrees.
@MainActor
final class StackFinder: ObservableObject {
    /// How many photos it is about, and whether these are the selected ones.
    let asked: Int, isPart: Bool
    @Published var pause = StackFinder.lastPause { didSet { if pause != oldValue { Self.lastPause = pause; look() } } }
    @Published var mustLookAlike = StackFinder.lastMust { didSet { if mustLookAlike != oldValue { Self.lastMust = mustLookAlike; look() } } }
    @Published private(set) var found: [[Stacks.Shot]] = [] { didSet { onFound() } }
    var onFound: () -> Void = {}
    @Published private(set) var isLooking = false
    /// While pictures have to be read for that.
    @Published private(set) var progress: (done: Int, total: Int)?
    let knowsNoTimes: Bool

    static let pauses: [(seconds: Double, words: String)] = [(1, "1 second"), (3, "3 seconds"), (10, "10 seconds"), (30, "30 seconds"), (60, "1 minute"), (300, "5 minutes")]
    private static var lastPause = 10.0, lastMust = true
    /// How different two pictures may be, as Vision measures it: 0 is the same picture, and about 1 has nothing in common.
    /// The same subject from the same side is up to about 0.55, and another one begins at about 0.63.
    nonisolated static let limit: Float = 0.58

    private let shots: [Stacks.Shot], queue = WorkQueue()
    private var missing: Set<Int32> = [], turn = 0
    /// What Vision sees in the camera's picture of each photo, or nil if there is none. That never changes.
    private static var prints: [Int32: VNFeaturePrintObservation?] = [:]

    init(_ photos: [Photo], isPart: Bool, in all: [Photo]) {
        asked = photos.count
        self.isPart = isPart
        shots = Stacks.shots(of: photos, in: all)
        knowsNoTimes = !photos.contains { $0.taken != nil }
        look()
    }

    func stop() {
        turn += 1
        queue.want([], limit: 1) { _ in } done: { _, _ in }
    }

    private func look() {
        turn += 1
        let series = Stacks.series(shots, within: pause)
        let wanted = mustLookAlike ? series.joined().map(\.photo).filter { Self.prints[$0.id] == nil } : []
        missing = Set(wanted.map(\.id))
        isLooking = true
        progress = wanted.isEmpty ? nil : (0, wanted.count)
        // some cores stay free for the window
        queue.want(wanted, limit: max(2, ProcessInfo.processInfo.activeProcessorCount - 4)) { Self.print(of: $0) } done: { [weak self] photo, print in
            Self.prints[photo.id] = .some(print)
            self?.compared(photo.id)
        }
        if wanted.isEmpty { put(series) }
    }

    private func compared(_ id: Int32) {
        guard missing.remove(id) != nil, let total = progress?.total else { return }
        progress = (total - missing.count, total)
        if missing.isEmpty { put(Stacks.series(shots, within: pause)) }
    }

    /// Everything that is needed is there.
    private func put(_ series: [[Stacks.Shot]]) {
        guard mustLookAlike else {
            (found, isLooking) = (series, false)
            return
        }
        let turn = turn, pause = pause, prints = Self.prints
        DispatchQueue.global(qos: .userInitiated).async {
            let groups = series.flatMap { Stacks.alike($0, within: pause) { Self.difference(prints[$0.photo.id] ?? nil, prints[$1.photo.id] ?? nil) } }
            DispatchQueue.main.async {
                guard self.turn == turn else { return }
                (self.found, self.isLooking, self.progress) = (groups, false, nil)
            }
        }
    }

    nonisolated static func print(of photo: Photo) -> VNFeaturePrintObservation? {
        guard case .image(let image) = Decoder.picture(of: photo, pixels: 320) else { return nil }
        let request = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return request.results?.first
    }

    nonisolated static func difference(_ a: VNFeaturePrintObservation?, _ b: VNFeaturePrintObservation?, limit: Float = StackFinder.limit) -> Float? {
        var value: Float = 0
        guard let a, let b, (try? a.computeDistance(&value, to: b)) != nil, value < limit else { return nil }
        return value
    }
}

/// What to look for, and what was found.
struct StackStrip: View {
    @ObservedObject var library: Library
    @ObservedObject var finder: StackFinder

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Text("Stack similar shots among the \(finder.asked.formatted()) photos that are \(finder.isPart ? "selected" : "shown")").fontWeight(.semibold)
                Spacer()
                if let progress = finder.progress {
                    Text("Comparing pictures: \(progress.done.formatted()) of \(progress.total.formatted())").foregroundStyle(Color.secondaryText)
                    ProgressView(value: Double(progress.done), total: Double(progress.total)).progressViewStyle(.linear).tint(.accent).frame(width: 120)
                } else if !finder.isLooking {
                    Text(result)
                }
                Button("Cancel") { library.closeStacking() }.buttonStyle(SmallButton())
                Button("Stack them") { library.stackFound() }.buttonStyle(MainButton()).disabled(finder.isLooking || finder.found.isEmpty)
            }
            HStack(spacing: 8) {
                Text("Taken at most").foregroundStyle(Color.secondaryText)
                Pick(title: StackFinder.pauses.first { $0.seconds == finder.pause }?.words ?? "", items: StackFinder.pauses.map { pause in (pause.words, { finder.pause = pause.seconds }) })
                    .frame(width: 120)
                Text("apart").foregroundStyle(Color.secondaryText)
                Toggle("Only if they look alike", isOn: $finder.mustLookAlike).toggleStyle(.checkbox).tint(.accent).padding(.leading, 12)
                Text("Photos that are in a stack already stay there.").foregroundStyle(Color.secondaryText).padding(.leading, 12)
            }
        }
        .monospacedDigit().focusable(false)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.raised)
    }

    private var result: String {
        let stacks = finder.found.count, photos = finder.found.joined().reduce(0) { $0 + $1.photos.count }
        if stacks == 0 { return finder.knowsNoTimes ? "These photos don’t say when they were taken." : "No similar shots found." }
        return "\(stacks == 1 ? "1 stack" : "\(stacks.formatted()) stacks") with \(photos.formatted()) photos"
    }
}

/// In the sidebar, for a photo that is in a stack, or several photos that could be one.
struct StackButtons: View {
    @ObservedObject var library: Library

    var body: some View {
        let place = library.stackPlace
        if place != nil || library.canStack {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Stack")
                    Spacer()
                    if let place { Text(place.words).foregroundStyle(Color.secondaryText) }
                }
                Flow {
                    if library.canStack { Button("Stack the selected photos") { library.stackSelected() }.help("They take one place in the grid (Cmd+G)") }
                    if let place { Button(place.isOpen ? "Close" : "Open") { library.toggleStacks() }.help("Show all photos of the stack, or only the one on top (S)") }
                    if library.canPutOnTop { Button("Put on top") { library.putOnTop() }.help("This photo stands for the stack while it is closed (T)") }
                    if library.canTakeOut { Button("Take out") { library.takeOut() }.help("Out of the stack, not out of the library") }
                    if library.canUnstack { Button("Unstack") { library.unstack() }.help("No stack any more. All photos stay (Shift+Cmd+G)") }
                }
                .buttonStyle(SmallButton()).focusable(false)
                if let place, !place.isOpen {
                    Text("Marks, tags and adjustments go to this photo only. The others are inside.")
                        .foregroundStyle(Color.secondaryText).fixedSize(horizontal: false, vertical: true)
                }
            }
            Rectangle().fill(Color.border).frame(height: 1)
        }
    }
}

extension Stacks.Place {
    /// "Stack of 5" while it is closed; "Top of 5" and "2 of 5" for the photos of an open one.
    var words: String { !isOpen ? "Stack of \(count)" : isTop ? "Top of \(count)" : "\(number) of \(count)" }
}

/// The colors, each with a line for what it means to the user.
struct LabelNames: View {
    @ObservedObject var library: Library
    @State private var names: [Int: String] = [:]
    @FocusState private var typing: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach([.red, .yellow, .green, .blue, .purple] as [Photo.Label], id: \.self) { label in
                HStack(spacing: 8) {
                    Image(nsImage: label.picture)
                    Entry(words: label.name, text: Binding { names[label.rawValue] ?? "" } set: { names[label.rawValue] = $0 }, commit: done, cancel: close)
                        .focused($typing, equals: label.rawValue).accessibilityLabel("What \(label.name.lowercased()) means")
                }
            }
            HStack(spacing: 6) {
                Button("Done", action: done).buttonStyle(SmallButton())
                Button("Cancel", action: close).buttonStyle(SmallButton())
            }
            Text("Such as To the client. An empty line keeps the name of the color.").foregroundStyle(Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { names = library.labelNames; typing = Photo.Label.red.rawValue }
    }

    private func done() {
        library.setLabelNames(names)
        close()
    }

    private func close() {
        library.isNamingLabels = false
        library.takeKeys()
    }
}
