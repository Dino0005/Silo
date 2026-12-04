import SwiftUI

/// How a Library tile lays out its artwork, picked in the toolbar's filter menu (Tile Style). `.classic` is the
/// default. Persisted by raw value; an unknown one (a style tried out and dropped, like the 2026-11-06
/// `fullHeader`/`glassHeader` experiments) reads as the default.
enum TileStyle: String, CaseIterable, Identifiable {
    /// The whole header, at its own 460×215 ratio — nothing cropped. (Replaced the original tile, whose
    /// 92-pt band cropped the header top and bottom and cut UNCHARTED's title off.)
    case classic
    /// A row like Apple's Games app: the game's app icon, its title, and a Play capsule. No card.
    case icons
    /// Steam's portrait cover filling the tile, the info on a glass panel at its foot.
    case portrait
    /// Not a tile at all — the whole library becomes a console-style dashboard (`DashboardView`): one row of
    /// square tiles, the selected game's hero art behind it. Experimental (branch `stile-dashboard`).
    case dashboard

    var id: String { rawValue }

    static let storageKey = "libraryTileStyle"

    /// Steam's `header.jpg` is 460×215.
    static let headerAspect: CGFloat = 460.0 / 215.0
    /// The icon's side in the `.icons` layout — also the row's height, so the Play capsule sits level with the
    /// icon's foot in every row, as in the Games app.
    static let iconSize: CGFloat = 88
    /// What an icon fills inside that square, the same for every game (`IconTrim` removes each icon's own margin).
    static let iconArtSide: CGFloat = iconSize * 0.92

    /// A title as a tile shows it: a hyphen inside a word ("Spider-Man") becomes a non-breaking one, which looks the
    /// same. macOS avoids leaving one word alone on a text's last line, and for that it broke "Marvel's Spider-Man
    /// Remastered" after "Spider-", with room to spare for "Man" (measured 2026-12-01: the same title with a
    /// non-breaking hyphen wraps as "Marvel's Spider-Man / Remastered"). SwiftUI has no switch for that rule.
    static func displayTitle(_ title: String) -> String {
        let chars = Array(title)
        func wordChar(_ i: Int) -> Bool { chars.indices.contains(i) && (chars[i].isLetter || chars[i].isNumber) }
        return String(chars.indices.map { chars[$0] == "-" && wordChar($0 - 1) && wordChar($0 + 1) ? "\u{2011}" : chars[$0] })
    }
}

extension View {
    /// Liquid Glass where the system has it (macOS 26), a blurred material before that.
    @ViewBuilder
    func tileGlass(cornerRadius: CGFloat) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }
}
