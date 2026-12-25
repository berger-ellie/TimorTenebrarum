/*
    Metus Obscura: a photo editor for the Mac, on darktable's engine.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

import Foundation

/// The rule for files that other programs keep beside a photo, with their edits.
/// This is the only place that knows them, so that the rule is easy to change:
/// when a photo gets a new name, they get it too.
///
/// darktable finds its edits by their names: IMG_1.CR3 has IMG_1.CR3.xmp, and
/// IMG_1_01.CR3.xmp for a second version. Newer versions keep masks in files that
/// end with .dtdata instead of .xmp. Lightroom and others write IMG_1.xmp.
///
/// Only names are looked at. None of these files is ever opened.
enum Sidecar {
    /// What a name says about the photo.
    struct Owner {
        /// Names of the photo with its ending: the likely one first.
        var photos: [String] = []
        /// Its name without an ending, for programs that leave it out.
        var stem: String?
    }

    /// nil if this is not such a file.
    static func owner(_ name: String) -> Owner? {
        let base = RenameSource.stem(name)
        return switch RenameSource.ending(name).lowercased() {
        case "xmp": Owner(photos: versions(base), stem: base)
        case "dtdata": Owner(photos: versions(base))
        case "pp3", "arp", "dop": Owner(photos: [base]) // RawTherapee, ART, DxO
        case "on1": Owner(stem: base)
        default: nil
        }
    }

    /// IMG_1_01.CR3 can be a photo, or the second version of IMG_1.CR3.
    private static func versions(_ base: String) -> [String] {
        let stem = RenameSource.stem(base), number = stem.reversed().prefix { $0.isASCII && $0.isNumber }.count
        let rest = stem.dropLast(number)
        guard number > 0, rest.hasSuffix("_"), rest.count > 1 else { return [base] }
        return [base, String(rest.dropLast()) + String(base.dropFirst(stem.count))]
    }
}
