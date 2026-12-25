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
import TimorBridge

struct ToneCurvesPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let curve = editor.toneCurve
        if !editor.isGray {
            Choice(values: Curve.tones.map { ($0, $0.rawValue) }, selected: curve, isTight: true, changed: editor.changedCurves) { editor.toneTab = $0 }
        }
        CurveEditor(editor: editor, panel: .toneCurves, curve: curve)
        if curve == .rgb, !editor.isGray {
            HStack {
                Text("Preserve color").opacity(editor.opened == nil ? 0.45 : 1)
                Spacer()
                Choice(values: [(true, "On"), (false, "Off")], selected: editor.adjust[TT_PRESERVE_COLOR] != 0, width: 44) {
                    editor.set(TT_PRESERVE_COLOR, to: $0 ? Float(TT_PRESERVE_BY_BRIGHTEST.rawValue) : 0)
                }
                .disabled(editor.opened == nil)
                .help("On: the RGB curve only changes brightness. Off: more contrast also makes colors stronger, as with film.")
            }
        }
    }
}

struct ColorCurvesPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let curve = editor.colorCurve
        ForEach(editor.isGray ? [[.hueLum, .satLum]] : [Array(Curve.colors[0..<3]), Array(Curve.colors[3..<6])], id: \.self) { row in
            Choice(values: row.map { ($0, $0.rawValue) }, selected: curve, isTight: true, changed: editor.changedCurves) { editor.colorTab = $0 }
        }
        CurveEditor(editor: editor, panel: .colorCurves, curve: curve)
        if curve == .lumSat, editor.isHDR {
            note("In HDR, everything brighter than normal white follows the right end of this curve.")
        }
        ControlSlider(editor: editor, name: "Softness", control: TT_SOFTNESS,
                      help: "Makes the changes of all color curves wider, with softer borders between the colors.")
    }
}

/// A curve with everything that belongs to it, the same for all of them.
private struct CurveEditor: View {
    @ObservedObject var editor: Editor
    let panel: Editor.Panel, curve: Curve

    var body: some View {
        let isReady = editor.opened != nil, isLarge = editor.largePanel == panel
        note(curve.help)
        GraphHolder(editor: editor, curve: curve)
            .frame(height: isLarge ? 400 : curve.isDiagonal ? 220 : 170)
            .opacity(isReady ? 1 : 0.45)
        HStack(spacing: 6) {
            if let k = editor.selectedPoint(of: curve) {
                let point = curve.shown(editor.adjust[curve.raw])[k], units = curve.units
                Text(units.x.name).foregroundStyle(Color.secondaryText)
                NumberField(value: point.x * units.x.scale, format: units.x.format, name: "\(curve.rawValue) point: \(units.x.name)") {
                    editor.setPoint(k, of: curve, x: $0 / units.x.scale)
                }
                .frame(width: 46, height: 18)
                Text(units.y.name).foregroundStyle(Color.secondaryText).padding(.leading, 4)
                NumberField(value: point.y * units.y.scale, format: units.y.format, name: "\(curve.rawValue) point: \(units.y.name), new") {
                    editor.setPoint(k, of: curve, y: $0 / units.y.scale)
                }
                .frame(width: 52, height: 18)
                Spacer(minLength: 0)
                Button("Remove") { editor.removePoint(k, of: curve) }.buttonStyle(SmallButton()).help("Remove this point (Delete)")
            } else {
                note("Click the curve to add a point.").opacity(isReady ? 1 : 0.45)
            }
        }
        .lineLimit(1).frame(height: 24)
        HStack(spacing: 6) {
            Button("Pick from photo") { editor.pick(.curve(curve)) }.buttonStyle(SmallButton(isOn: editor.picking == .curve(curve)))
                .help("Then click something in the photo to get a point for it")
            Button(isLarge ? "Smaller" : "Larger") { editor.largePanel = isLarge ? nil : panel }.buttonStyle(SmallButton())
            Spacer(minLength: 0)
            Button("Reset curve") { editor.reset(curve) }.buttonStyle(SmallButton()).disabled(!editor.isChanged(curve))
        }
        .disabled(!isReady)
    }
}

struct PointColorPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let colors = editor.colors, isReady = editor.opened != nil
        if editor.opened?.isMonochrome ?? false {
            note("This camera records no colors, so there are none to change.")
        } else {
            HStack(spacing: 8) {
                Button("Pick a color") { editor.pick(.color) }.buttonStyle(SmallButton(isOn: editor.picking == .color))
                    .disabled(!isReady || colors.count == Adjust.mostColors)
                    .help("Then click the color in the photo that you want to change")
                if colors.count == Adjust.mostColors { note("\(colors.count) colors are as many as a photo can have.") }
                else if colors.isEmpty { note("Then change only that color.").opacity(isReady ? 1 : 0.45) }
                Spacer(minLength: 0)
            }
            if let k = editor.selectedColor {
                let names = Self.names(colors)
                VStack(spacing: 6) {
                    ForEach([0, 4].filter { $0 < colors.count }, id: \.self) { first in
                        HStack(spacing: 6) {
                            ForEach(first..<first + 4, id: \.self) { number in
                                if number < colors.count {
                                    Swatch(point: colors[number], name: names[number], isSelected: number == k) { editor.selectColor(number) }
                                } else {
                                    Color.clear.frame(maxWidth: .infinity).frame(height: 1)
                                }
                            }
                        }
                    }
                }
                ColorSliders(editor: editor, number: k, point: colors[k], name: names[k])
            }
        }
    }

    /// "Orange", and "Orange 2" for another one.
    private static func names(_ colors: [tt_point]) -> [String] {
        var seen: [String: Int] = [:]
        return colors.map { point in
            let name = point.name
            seen[name, default: 0] += 1
            return seen[name] == 1 ? name : "\(name) \(seen[name]!)"
        }
    }
}

extension tt_point {
    var rgb: [Float] {
        var point = self, rgb: [Float] = [0, 0, 0]
        tt_point_color(&point, &rgb)
        return rgb
    }
    var name: String { String(cString: tt_color_name(rgb)) }
    var isOn: Bool { state == Int32(TT_POINT_ON.rawValue) }
}

private struct Swatch: View {
    let point: tt_point, name: String, isSelected: Bool
    let choose: () -> Void

    var body: some View {
        let rgb = point.rgb
        Button(action: choose) {
            VStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(.sRGB, red: Double(rgb[0]), green: Double(rgb[1]), blue: Double(rgb[2])))
                    .frame(height: 26).opacity(point.isOn ? 1 : 0.35)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(isSelected ? Color.accent : .border, lineWidth: isSelected ? 2 : 1))
                Text(point.isOn ? name : "\(name), off").font(.system(size: 11)).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(isSelected ? Color.primaryText : .secondaryText)
            }
            .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ColorSliders: View {
    @ObservedObject var editor: Editor
    let number: Int, point: tt_point, name: String

    var body: some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 0)
            Choice(values: [(true, "On"), (false, "Off")], selected: point.isOn, width: 34) { editor.turnColor(number, on: $0) }
                .help("Off shows the photo without the changes to this color. They are kept.")
            Button("Remove") { editor.removeColor(number) }.buttonStyle(SmallButton()).help("Forget this color and its changes")
        }
        .padding(.top, 2)
        Group {
            if !editor.isGray {
                slider("Hue", \.turn, -180...180, .exactDegrees, "Turns this color into another one.")
                slider("Saturation", \.saturation, -100...100, .signed, "Makes this color paler or stronger.")
            }
            slider("Lightness", \.light, -100...100, .signed, "Makes this color darker or brighter.")
            slider("Range", \.range, 0...100, .plain, "How much a color may differ from the picked one and still change. "
                   + "While the mouse is here, everything that does not change is shown gray.", standard: 50)
                .contentShape(Rectangle())
                .onHover { editor.hoverRange($0 ? number : nil) }
        }
        .opacity(point.isOn ? 1 : 0.5)
        .id(number) // sliders of their own for each color
    }

    private func slider(_ title: String, _ value: WritableKeyPath<tt_point, Float>, _ range: ClosedRange<Float>, _ format: NumberFormat,
                        _ help: String, standard: Float = 0) -> some View {
        func change(_ new: Float) { editor.setColor(number, value, to: min(max(new, range.lowerBound), range.upperBound)) }
        func once(_ new: Float) { editor.end(); editor.begin(); change(new); editor.end() }
        return ValueSlider(editor: editor, name: title, value: point[keyPath: value], range: range, format: format, help: help,
                           spoken: "\(name): \(title)", drag: change, type: once, reset: { once(standard) },
                           hover: { editor.focus(value == \.range ? .range(number) : .point(number)) })
    }
}
