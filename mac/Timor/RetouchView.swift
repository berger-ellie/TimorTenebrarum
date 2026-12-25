/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import SwiftUI

/// The last one in the list of areas: everything that is healed or cloned.
struct RetouchRow: View {
    @ObservedObject var editor: Editor
    @ObservedObject var retouching: Retouching

    var body: some View {
        let retouch = editor.edits.retouch
        HStack(spacing: 10) {
            Button { if retouching.isOpen { retouching.close() } else { retouching.open() } } label: {
                HStack(spacing: 10) {
                    SpotsPicture(spots: retouching.dots, shape: retouching.shape)
                        .background(Color(nsColor: Look.color(0x0c0c0c))).clipShape(RoundedRectangle(cornerRadius: 3))
                        .aspectRatio(retouching.shape, contentMode: .fit).frame(width: 54, height: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Retouch").fontWeight(.semibold)
                        Text(retouching.summary).foregroundStyle(Color.secondaryText)
                    }
                    .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .opacity(retouch.isOn ? 1 : 0.5).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove dust, marks and small things")
            .accessibilityLabel("Retouch, \(retouching.summary)")
            .accessibilityAddTraits(retouching.isOpen ? .isSelected : [])
            if !retouch.spots.isEmpty {
                Choice(values: [(true, "On"), (false, "Off")], selected: retouch.isOn, width: 34) { retouching.setOn($0) }
                    .help("Off shows the photo as it was before. What is healed and cloned is kept.")
            }
        }
        .padding(.leading, 5).padding(.trailing, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(retouching.isOpen ? Color(nsColor: Look.color(0x444444)) : .clear))
    }
}

/// White dots where the spots are, as the areas show their masks.
private struct SpotsPicture: View {
    let spots: [(place: CGPoint, size: CGFloat)], shape: CGFloat

    var body: some View {
        Canvas { canvas, size in
            let width = min(size.width, size.height * shape), height = width / shape
            for spot in spots {
                let radius = max(spot.size * width, 1.2)
                let middle = CGPoint(x: (size.width - width) / 2 + spot.place.x * width, y: (size.height - height) / 2 + spot.place.y * height)
                canvas.fill(Path(ellipseIn: CGRect(x: middle.x - radius, y: middle.y - radius, width: 2 * radius, height: 2 * radius)),
                            with: .color(Color(nsColor: Look.color(0xececec))))
            }
        }
    }
}

/// Heal or clone, and what the next spot or the chosen one is like.
struct RetouchSettings: View {
    @ObservedObject var editor: Editor
    @ObservedObject var retouching: Retouching

    var body: some View {
        let spots = editor.edits.retouch.spots, isChosen = retouching.spot != nil
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Retouch").font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 0)
                if !spots.isEmpty {
                    Button("Show spots") { retouching.toggleSpots() }.buttonStyle(SmallButton(isOn: retouching.showsSpots))
                        .help("Where you have healed and cloned (M)")
                }
            }
            Choice(values: [(Spot.Kind.heal, "Heal"), (.clone, "Clone")], selected: retouching.brush.kind, width: 70) { retouching.choose($0) }
                .help("Heal takes over only the texture and keeps the light and the color. Clone copies everything.")
            note(retouching.hasRoom ? words(isChosen, spots.isEmpty) : "\(Retouch.most) spots are as many as a photo can have.")
            slider("Size", \.size, 35, "Keys: [ and ]")
            slider("Feather", \.feather, 50, "How soft the edge is.")
            slider("Opacity", \.opacity, 100, "Less than 100 lets what was there show through.")
            if !spots.isEmpty {
                HStack(spacing: 6) {
                    if isChosen {
                        Button("Another place") { retouching.findAnother() }.buttonStyle(SmallButton())
                            .help("Take the picture for this spot from somewhere else nearby")
                        Button("Remove spot") { retouching.remove() }.buttonStyle(SmallButton()).help("Remove the chosen spot (Delete)")
                    }
                    Button("Remove all") { retouching.removeAll() }.buttonStyle(SmallButton()).help("The photo as it was before you healed and cloned")
                }
            }
        }
        .focusable(false)
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    private func words(_ isChosen: Bool, _ isFirst: Bool) -> String {
        if isChosen { return "Drag the dashed outline to where the picture should come from, or the spot itself to move it." }
        return "Click on what you want gone, or paint over it." + (isFirst ? " Zoom in with Z to see dust." : " Click a spot to change it.")
    }

    private func slider(_ title: String, _ value: WritableKeyPath<Retouching.Brush, Float>, _ standard: Float, _ help: String) -> some View {
        func change(_ new: Float) { retouching.drag(value, to: new) }
        func once(_ new: Float) { editor.end(); change(new); editor.end() }
        return ValueSlider(editor: editor, name: title, value: retouching.brush[keyPath: value], range: 0...100, format: .plain, help: help,
                           spoken: "Retouch: \(title.lowercased())", drag: change, type: once, reset: { once(standard) }, hover: {})
    }
}
