/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import SwiftUI

/// Previous and next, and how much of the photos to see.
private struct PictureBar<Extra: View>: View {
    @ObservedObject var library: Library
    @ObservedObject var zoom: Zoom
    var hasSteps = true
    @ViewBuilder var extra: Extra

    var body: some View {
        // in two rows if a small window has no room for all the words
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { steps; Spacer(); looks }.frame(height: 44)
            VStack(spacing: 8) {
                HStack(spacing: 8) { steps; Spacer() }
                HStack(spacing: 8) { looks; Spacer() }
            }.padding(.vertical, 9)
        }
        .focusable(false)
        .padding(.horizontal, 12)
        .background(Color.bar)
    }

    @ViewBuilder private var steps: some View {
        if hasSteps {
            Button("Previous") { library.move(by: -1) }.buttonStyle(SmallButton())
            Button("Next") { library.move(by: 1) }.buttonStyle(SmallButton())
        }
        extra
    }

    @ViewBuilder private var looks: some View {
        Button("Fit") { zoom.set(nil) }.buttonStyle(SmallButton(isOn: zoom.isFit)).help("The whole photo (Z)")
        Button("100%") { zoom.set(1) }.buttonStyle(SmallButton(isOn: !zoom.isFit)).help("Every pixel of the photo (Z)")
        Button("Focus peaking") { library.showsPeaking.toggle() }
            .buttonStyle(SmallButton(isOn: library.showsPeaking)).help("Paint green what is sharp (P)").padding(.leading, 8)
        ClippingSwitch(clipping: library.editor.clipping)
        Button("Show original") { library.showsOriginal.toggle() }
            .buttonStyle(SmallButton(isOn: library.showsOriginal)).help("The photo as the camera made it, without your changes (O)")
    }
}

/// Says so if the arrow keys only go through some of the photos.
private struct ScopeNote: View {
    @ObservedObject var library: Library

    var body: some View {
        if let position = library.position {
            Text("\(position.place.formatted()) of \(position.count.formatted())\(library.scope == nil ? "" : " selected")")
                .monospacedDigit().foregroundStyle(Color.secondaryText).padding(.leading, 6)
        }
        if library.scope != nil { Button("Go through all photos") { library.leaveScope() }.buttonStyle(SmallButton()) }
    }
}

/// The name and the marks, to look at and to click.
private struct Caption: View {
    let library: Library, photo: Photo

    var body: some View {
        HStack(spacing: 5) {
            Text(photo.fullName).lineLimit(1).truncationMode(.middle).padding(.trailing, 4)
            ForEach(1...5, id: \.self) { stars in
                Button { library.mark(.stars(photo.marks.stars == stars ? 0 : stars), clicked: photo.id) } label: {
                    StarShape().fill(stars <= photo.marks.stars ? Color(nsColor: Look.star) : .clear)
                        .overlay(StarShape().stroke(Color(nsColor: stars <= photo.marks.stars ? Look.star : Look.color(0x7a7a7a))))
                        .frame(width: 13, height: 13).padding(.vertical, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(stars == 1 ? "1 star" : "\(stars) stars")
                .accessibilityLabel(stars == 1 ? "1 star" : "\(stars) stars")
            }
            if photo.marks.label != .none {
                Image(nsImage: photo.marks.label.picture).accessibilityLabel(library.words(for: photo.marks.label)).help(library.words(for: photo.marks.label)).padding(.leading, 3)
            }
            if photo.marks.rejected { Text("Rejected").foregroundStyle(Color.secondaryText).padding(.leading, 3) }
        }
        .focusable(false)
    }
}

/// A photo with a line around it if marks go to it.
private struct Pane: View {
    let library: Library, photo: Photo, isActive: Bool

    var body: some View {
        PictureBox(library: library, photo: photo, isActive: isActive)
            .padding(3)
            .overlay { if isActive { Rectangle().strokeBorder(Color.accent, lineWidth: 2) } }
    }
}

struct SingleView: View {
    @ObservedObject var library: Library

    var body: some View {
        VStack(spacing: 0) {
            if let photo = library.current { PictureBox(library: library, photo: photo, isActive: true) } else { Spacer() }
            PictureBar(library: library, zoom: library.zoom) { ScopeNote(library: library) }
        }
        .background(Color.window)
    }
}

struct CompareView: View {
    @ObservedObject var library: Library

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                side("Favorite, stays in place", library.favorite)
                side("Challenger", library.challenger)
            }
            .padding(6)
            PictureBar(library: library, zoom: library.zoom) {
                Button("Make favorite") { library.makeFavorite() }.buttonStyle(MainButton()).disabled(library.challenger == nil)
                    .help("Put the challenger on the left (F)")
                ScopeNote(library: library)
            }
        }
        .background(Color.window)
    }

    @ViewBuilder private func side(_ title: String, _ photo: Photo?) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer()
            }
            .padding(.horizontal, 4).frame(height: 24)
            if let photo {
                Pane(library: library, photo: photo, isActive: library.selection.contains(photo.id))
                Caption(library: library, photo: photo).frame(height: 26)
            } else {
                Text("Compare needs a second photo").foregroundStyle(Color.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SurveyView: View {
    @ObservedObject var library: Library
    private static let caption = 52.0, gap = 8.0

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { space in
                let photos = library.survey, columns = columns(photos, space.size)
                let rows = (photos.count + columns - 1) / max(columns, 1)
                VStack(spacing: Self.gap) {
                    ForEach(0..<rows, id: \.self) { row in
                        HStack(spacing: Self.gap) {
                            ForEach(photos[row * columns..<min((row + 1) * columns, photos.count)]) { one($0) }
                        }
                    }
                }
                .frame(width: space.size.width, height: space.size.height)
            }
            .padding(8)
            PictureBar(library: library, zoom: library.zoom, hasSteps: false) {
                let all = library.position?.count ?? library.survey.count
                Text(all > library.survey.count ? "The first \(library.survey.count) of \(all.formatted()) selected photos"
                     : library.survey.count == 1 ? "1 photo" : "\(library.survey.count) photos").foregroundStyle(Color.secondaryText)
                if library.survey.count < 2 {
                    Text("Select several in the Grid to see them side by side.").foregroundStyle(Color.secondaryText)
                }
            }
        }
        .background(Color.window)
    }

    private func one(_ photo: Photo) -> some View {
        VStack(spacing: 2) {
            Pane(library: library, photo: photo, isActive: library.selection.contains(photo.id))
            Caption(library: library, photo: photo).frame(height: 22)
            Button("Remove from survey") { library.removeFromSurvey(photo.id) }.buttonStyle(.plain).focusable(false)
                .foregroundStyle(Color.secondaryText).underline().frame(height: 22)
                .help("Takes it out of this view only")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The number of columns that shows the photos largest.
    private func columns(_ photos: [Photo], _ size: CGSize) -> Int {
        func area(_ columns: Int) -> Double {
            let rows = (photos.count + columns - 1) / columns
            let width = (size.width - Double(columns - 1) * Self.gap) / Double(columns)
            let height = (size.height - Double(rows - 1) * Self.gap) / Double(rows) - Self.caption
            guard width > 0, height > 0 else { return 0 }
            return photos.reduce(0) { sum, photo in
                let shape = library.shape(of: photo), w = shape.width, h = shape.height, scale = min(width / w, height / h)
                return sum + w * h * scale * scale
            }
        }
        return photos.isEmpty ? 1 : (1...photos.count).max { area($0) < area($1) } ?? 1
    }
}
