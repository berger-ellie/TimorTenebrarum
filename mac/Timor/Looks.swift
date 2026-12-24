/*
    Timor: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import SwiftUI

/// Take the look of one photo to others. For all selected photos.
struct LookButtons: View {
    @ObservedObject var library: Library
    @State private var choosesPanels = false

    var body: some View {
        let count = library.counts.selected, many = count > 1 ? " (\(count.formatted()))" : ""
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Button("Copy look") { library.copyLook() }.buttonStyle(SmallButton()).disabled(library.current == nil)
                    .help("Everything that was changed in Adjust, for other photos (⇧⌘C)")
                Button("Paste look" + many) { library.pasteLook() }.buttonStyle(SmallButton()).disabled(!library.canPaste)
                    .help((count > 1 ? "To all \(count.formatted()) selected photos" : "To this photo") + " (⇧⌘V)")
                Button("Reset all" + many) { library.resetLooks() }.buttonStyle(SmallButton()).disabled(!library.canReset)
                    .help((count > 1 ? "The \(count.formatted()) selected photos" : "This photo") + " as before any changes in Adjust. Areas and retouching stay. It can be undone. (⇧⌘R)")
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            if let look = library.look {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(words(look)).font(.system(size: 12)).foregroundStyle(Color.secondaryText).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Choose panels") { choosesPanels.toggle() }.buttonStyle(SmallButton()).fixedSize()
                        .popover(isPresented: $choosesPanels, arrowEdge: .bottom) { PanelList(library: library) }
                }
            }
        }
        .focusable(false)
    }

    private func words(_ look: Library.CopiedLook) -> String {
        let panels = Editor.Panel.allCases.filter { look.panels & $0.bit != 0 }.map(\.rawValue)
        if look.changed == 0, panels.isEmpty { return "\(look.name) has no changes to paste." }
        return "From \(look.name): " + (panels.isEmpty ? "no panel is chosen" : panels.count == Editor.Panel.allCases.count ? "all panels" : panels.joined(separator: ", "))
    }
}

/// What to paste.
private struct PanelList: View {
    @ObservedObject var library: Library

    var body: some View {
        if let look = library.look {
            VStack(alignment: .leading, spacing: 9) {
                Text("Paste these panels").font(.system(size: 14, weight: .semibold))
                ForEach(Editor.Panel.allCases, id: \.self) { panel in
                    let isChanged = look.changed & panel.bit != 0
                    Toggle(isOn: Binding { look.panels & panel.bit != 0 } set: { on in library.look?.panels = on ? look.panels | panel.bit : look.panels & ~panel.bit }) {
                        HStack(spacing: 6) {
                            Text(panel.rawValue)
                            if !isChanged { Text(panel == .whiteBalance ? "as shot" : "no changes").foregroundStyle(Color.secondaryText) }
                        }
                    }
                }
                note("A panel without changes is set back in the other photos if you turn it on here.").frame(width: 250, alignment: .leading)
            }
            .toggleStyle(.checkbox).tint(.accent)
            .padding(16)
            .foregroundStyle(Color.primaryText).font(.system(size: 13))
        }
    }
}

/// Progress for many photos, and afterwards what was done.
struct LookStrip: View {
    let library: Library
    let news: Library.Applying

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if news.finished {
                    Text(result)
                    Spacer()
                    if news.changed > 0 { Button("Undo") { library.undo() }.buttonStyle(SmallButton()) }
                    Button("Close") { library.closeNotice() }.buttonStyle(SmallButton())
                } else if news.kind == .undo || news.kind == .redo {
                    Text(news.kind == .undo ? "Undoing…" : "Redoing…")
                    Spacer()
                } else {
                    Text("\(news.kind == .reset ? "Resetting" : "Pasting the look"): \(news.done.formatted()) of \(news.total.formatted())").monospacedDigit()
                    ProgressView(value: Double(news.done), total: Double(max(news.total, 1))).progressViewStyle(.linear).tint(.accent)
                    Button("Stop") { library.stopPasting() }.buttonStyle(SmallButton())
                }
            }
            if !news.problems.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(news.problems.indices, id: \.self) { k in
                            Text("\(news.problems[k].name): \(news.problems[k].reason)").foregroundStyle(Color.secondaryText)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(100, Double(news.problems.count) * 19))
            }
        }
        .focusable(false)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.raised)
    }

    private var result: String {
        func photos(_ n: Int) -> String { n == 1 ? "1 photo" : "\(n.formatted()) photos" }
        let isReset = news.kind == .reset, isStopped = news.done < news.total, same = news.done - news.changed - news.problems.count
        var parts = [news.kind == .undo ? "This could not be undone." : news.kind == .redo ? "This could not be done again."
                     : isStopped ? "Stopped after \(news.done.formatted()) of \(photos(news.total))." + (news.changed > 0 ? " Undo takes these back." : "")
                     : news.changed == 0 ? (news.problems.isEmpty ? (isReset ? "There was nothing to reset." : "\(news.total == 1 ? "This photo looks" : "These photos look") like that already.") : "Nothing was changed.")
                     : isReset ? "Reset \(photos(news.changed))." : "Pasted the look to \(photos(news.changed))."]
        if same > 0, news.changed > 0, !isStopped, !isReset { parts.append("\(photos(same)) looked like that already.") }
        if !news.problems.isEmpty { parts.append("\(photos(news.problems.count)) could not be changed:") }
        return parts.joined(separator: " ")
    }
}
