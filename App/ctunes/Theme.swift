import SwiftUI

/// The "Parchment" palette: white ground with a breath of cream at the
/// foot, white glass, violet only where it acts and on the mixes, rose for
/// hearts and a teal for the playlists. Every token carries its own light and dark
/// value, so views read `Color.ink` and never branch on the color scheme.
extension Color {
    /// Primary text, icons and filled controls.
    static let ink = dynamic(light: 0x2B211B, dark: 0xF5EAD6)
    /// Screen background gradient, top and bottom.
    static let parchmentTop = dynamic(light: 0xFFFFFF, dark: 0x1E1814)
    static let parchmentBottom = dynamic(light: 0xF9F5EE, dark: 0x151110)
    /// Cards, circular buttons and chips.
    static let glass = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.07)
            : UIColor(white: 1, alpha: 0.85)
    })
    /// The 1pt stroke on a glass surface. A hint of ink by day: on a white
    /// ground a white stroke is invisible and the card is only its shadow.
    static let glassBorder = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.10)
            : UIColor(red: 0x2B / 255, green: 0x21 / 255, blue: 0x1B / 255, alpha: 0.08)
    })
    /// Hearts: the favorites disc, the heart glyphs and the favorite swipe.
    static let heart = dynamic(light: 0xD9486E, dark: 0xF07A96)
    /// The glyph on top of a heart fill.
    static let heartInk = Color.white
    /// Quick Mix is the accent's violet (a blue of its own until
    /// 2026-12-22); the playlists have a color of their own.
    static let mix = accentText
    static let playlist = dynamic(light: 0x2E8A7F, dark: 0x7FC9BE)
    /// The accent as a fill: progress, the buttons that act. The violet
    /// of the icon's label. Amber until 2026-12-21: amber on near-black is
    /// Plex's own pairing (`notes/launch.md`).
    static let accentFill = Color(hex: 0x8460C6)
    /// The accent as text or an icon: darker on the cream ground, lighter
    /// on the night one, where the fill's own violet is too dim to read.
    /// The asset catalogs' `AccentColor` is this pair, for what the system
    /// tints itself (alerts, plain buttons, the text cursor), so a filled
    /// button sets `accentFill` by hand.
    static let accentText = dynamic(light: 0x6B47AE, dark: 0xBFA4F0)
    /// The glyph on top of an accent fill.
    static let accentInk = Color(hex: 0xFBF6EA)
    /// The glyph on a lighter fill that is the same in both appearances:
    /// the caution, a listener's avatar.
    static let fillInk = Color(hex: 0x2B211B)
    /// A warning that isn't an error: the ear on a clash of key.
    static let caution = Color(hex: 0xF2B33D)
    /// The soft accent circle behind the mix icons, and the icon inside it.
    static let chip = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0xBF / 255, green: 0xA4 / 255, blue: 0xF0 / 255, alpha: 0.16)
            : UIColor(hex: 0xE9DFF8)
    })
    static let chipInk = accentText
    /// Selected filter pills and the text on them.
    static let pill = dynamic(light: 0x2B211B, dark: 0xF5EAD6)
    static let pillInk = dynamic(light: 0xF8EFDD, dark: 0x1E1814)
    /// Hairlines.
    static let divider = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0xF5 / 255, green: 0xEA / 255, blue: 0xD6 / 255, alpha: 0.10)
            : UIColor(red: 0x2B / 255, green: 0x21 / 255, blue: 0x1B / 255, alpha: 0.12)
    })
    /// Where the Now Playing column meets the browser: the head of a
    /// shadow that fades out over the browser's edge, in place of a
    /// hairline. Darker than one, since it is spread thin.
    static let columnEdge = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0, alpha: 0.35)
            : UIColor(red: 0x2B / 255, green: 0x21 / 255, blue: 0x1B / 255, alpha: 0.10)
    })
    /// The band behind the Music screen's row of mixes: the ground a
    /// shade deeper, so the white cards stand off it.
    static let band = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0, alpha: 0.22)
            : UIColor(red: 0x2B / 255, green: 0x21 / 255, blue: 0x1B / 255, alpha: 0.06)
    })
    /// The shadow inside the band's edge, which sinks it into the page.
    /// A blurred line half of which falls outside the band, so what shows
    /// at the edge is about half this.
    static let bandShade = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0, alpha: 0.55)
            : UIColor(red: 0x2B / 255, green: 0x21 / 255, blue: 0x1B / 255, alpha: 0.22)
    })
    /// The trial's last days, on its ring: past the accent, short of an error.
    static let closing = dynamic(light: 0xC2410C, dark: 0xF28B50)
    /// The play cache on the Storage page's bar, beside the downloads'
    /// accent.
    static let cached = dynamic(light: 0x4E6FA8, dark: 0x93ADDD)
    /// The Sound Analysis page's findings, a color each beside the
    /// accent of how far along it is: tempo, key, starts and endings.
    /// Dark by day and bright by night as `accentText` is, so `pillInk`
    /// reads on any of them.
    static let analysisTempo = dynamic(light: 0x3A68AD, dark: 0x8FB4EE)
    static let analysisKey = dynamic(light: 0x9A5F0F, dark: 0xF2B33D)
    static let analysisShape = dynamic(light: 0x23786A, dark: 0x7CD0BC)
    /// The accent as a glyph on a filled pill, which is ink by day and
    /// cream by night: the reverse of `accentText`.
    static let pillAccent = dynamic(light: 0xBFA4F0, dark: 0x6B47AE)
    /// The Now Playing pause/play disc: ink by day, the accent by night.
    static let bigButton = dynamic(light: 0x2B211B, dark: 0xBFA4F0)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    init(hex: UInt32) {
        self.init(uiColor: UIColor(hex: hex))
    }
}

private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// The cream gradient behind every screen.
struct ParchmentBackground: View {
    var body: some View {
        LinearGradient(colors: [.parchmentTop, .parchmentBottom], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}

extension View {
    /// Puts the gradient behind a list and lets the rows show it.
    func parchment() -> some View {
        scrollContentBackground(.hidden)
            .background(ParchmentBackground())
            .listRowSeparatorTint(.divider)
    }

    /// The system's grouped ground for Settings and its pages: the rows
    /// need the contrast against their cards, which the parchment doesn't
    /// give them.
    func settingsBackground() -> some View {
        scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
    }

    /// The same, washed at the top with the art's own color: the album and
    /// Now Playing screens take their ground from the cover on show.
    /// `mapped` takes the whole sleeve's colors, not its one.
    /// `scrollsAway` moves the wash off with the top of the page.
    func artworkBackground(_ url: URL?, mapped: Bool = false, scrollsAway: Bool = false) -> some View {
        scrollContentBackground(.hidden)
            .modifier(ArtworkGround(url: url, mapped: mapped, scrollsAway: scrollsAway))
            .listRowSeparatorTint(.divider)
    }

    /// The white-glass card surface the hero cards share.
    func glassCard(cornerRadius: CGFloat = 22) -> some View {
        background(Color.glass, in: .rect(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Color.glassBorder, lineWidth: 1))
            .cardShadow()
    }
}
