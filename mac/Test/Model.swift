/*
    Metus Obscura test app: one photo, one slider.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import AppKit
import SwiftUI
import TimorBridge
import UniformTypeIdentifiers

/// What the window shows and does.
final class Model: ObservableObject {
    static let range = -3.0...4.0

    @Published var ready = false
    @Published var photo: URL?
    @Published var message = "Starting…"
    @Published var exposure = 0.0 {
        didSet { if !loading { sendExposure() } }
    }

    let engine = Engine()
    let headroom = Headroom()
    var view: PhotoView?
    var onChange: ((UInt64) -> Void)?
    var onArrived: ((UInt64) -> Void)?
    /// Where the slider is in the window, for the self-test.
    var sliderPlace = CGRect.zero
    private(set) var isDragging = false
    private var loading = false
    private var waiting: URL?

    func start(_ folders: Engine.Folders) {
        engine.onStarted = { [weak self] error in
            guard let self else { return }
            ready = error == nil
            message = error ?? "Open a raw file"
            if let waiting { open(waiting) }
        }
        engine.onOpened = { [weak self] opened, error in
            guard let self else { return }
            message = error ?? opened?.camera ?? ""
            if let opened {
                // this app always shows a photo as bright as the screen can
                var adjust = opened.adjust
                adjust[TT_HDR] = 1
                engine.set(adjust, of: opened.id)
            }
            if error != nil { photo = nil }
            loading = true
            exposure = engine.get("exposure", "exposure") ?? 0
            loading = false
        }
        engine.onFrame = { [weak self] frame in
            self?.onArrived?(frame.info.change)
            self?.view?.show(frame)
            self?.headroom.pictureShown()
        }
        engine.onSaved = { [weak self] path, error in
            self?.message = error ?? "Exported \((path as NSString).lastPathComponent)"
        }
        headroom.onChange = { [weak self] in self?.engine.setHeadroom($0) }
        view?.onSize = { [weak self] in self?.engine.fit(width: $0, height: $1) }
        engine.focus("exposure")
        if !engine.start(folders) { message = "The engine's folders are not set" }
    }

    func open(_ url: URL) {
        guard ready else { waiting = url; return }
        waiting = nil
        photo = url
        message = "Opening…"
        view?.clear()
        engine.focus("exposure")
        engine.open(url.path)
    }

    private func sendExposure() {
        let change = engine.set("exposure", "exposure", exposure)
        if change > 0 { onChange?(change) }
    }

    func dragging(_ active: Bool) {
        isDragging = active
        if active { engine.dragBegan() } else { engine.dragEnded() }
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.message = "Choose a raw photo"
        panel.allowedContentTypes = [.rawImage]
        panel.begin { [weak self] in
            if $0 == .OK, let url = panel.url { self?.open(url) }
        }
    }

    func chooseExport() {
        guard let photo else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = photo.deletingPathExtension().lastPathComponent + ".jpg"
        panel.allowedContentTypes = [.jpeg, .tiff, .png]
        panel.begin { [weak self] in
            if $0 == .OK, let url = panel.url { self?.export(to: url) }
        }
    }

    func export(to url: URL) {
        message = "Exporting…"
        engine.export(to: url.path)
    }
}

struct PhotoArea: NSViewRepresentable {
    let view: PhotoView
    func makeNSView(context: Context) -> PhotoView { view }
    func updateNSView(_ view: PhotoView, context: Context) {}
}

struct ContentView: View {
    @ObservedObject var model: Model
    let photo: PhotoView

    var body: some View {
        VStack(spacing: 0) {
            PhotoArea(view: photo)
            HStack(spacing: 16) {
                Button("Open…") { model.chooseFile() }
                    .disabled(!model.ready)
                Text("Exposure")
                Slider(value: $model.exposure, in: Model.range) { model.dragging($0) }
                    .labelsHidden()
                    .accessibilityLabel("Exposure")
                    .disabled(model.photo == nil)
                    .background(GeometryReader { area in
                        Color.clear.onChange(of: area.frame(in: .global), initial: true) { model.sliderPlace = $1 }
                    })
                Text(String(format: "%+.2f EV", model.exposure))
                    .monospacedDigit()
                    .frame(width: 70, alignment: .trailing)
                Button("Export…") { model.chooseExport() }
                    .disabled(model.photo == nil)
                Text(model.message)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 220, alignment: .leading)
            }
            .padding(12)
        }
        .frame(minWidth: 800, minHeight: 500)
    }
}
