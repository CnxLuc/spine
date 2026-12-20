import SwiftUI

/// The reader's themes, with the same colours as the extension's
/// (src/content/styles.css), so a page looks the same on the phone. The whole
/// app wears the reader's theme: the library is the same sheet of paper.
enum Theme: String, CaseIterable, Identifiable, Codable {
    case paper, white, sepia, dusk, night

    var id: String { rawValue }

    var label: String {
        switch self {
        case .paper: "Paper"
        case .white: "White"
        case .sepia: "Sepia"
        case .dusk: "Dusk"
        case .night: "Night"
        }
    }

    var isDark: Bool { self == .dusk || self == .night }

    var palette: Palette {
        switch self {
        case .paper:
            Palette(bg: 0xf0eee6, surface: 0xf7f6f1, raised: 0xfdfcf9, ink: 0x1f1e1d, ink2: 0x5e5d59, ink3: 0x8b8982,
                    ink4: 0xb9b6ad, line: 0xdcd9cf, accent: 0x2e637a, solidAccent: 0x2e637a, secondaryFill: 0xe5e2d8,
                    note: 0xf8f7f3, shadow: 0x1f1e1d, isDark: false)
        case .white:
            Palette(bg: 0xffffff, surface: 0xf6f6f4, raised: 0xffffff, ink: 0x1b1b1a, ink2: 0x57564f, ink3: 0x8c8b84,
                    ink4: 0xc2c1ba, line: 0xe5e4df, accent: 0x2b6178, solidAccent: 0x2b6178, secondaryFill: 0xeeeeea,
                    note: 0xf6f6f3, shadow: 0x1f1e1d, isDark: false)
        case .sepia:
            Palette(bg: 0xf4ead6, surface: 0xf8f0df, raised: 0xfbf6eb, ink: 0x3a2d20, ink2: 0x6c5a45, ink3: 0x9b876f,
                    ink4: 0xc8b79c, line: 0xe2d3b7, accent: 0x8a4b21, solidAccent: 0x7c411b, secondaryFill: 0xe9dec8,
                    note: 0xf9f1e2, shadow: 0x3a2d20, isDark: false)
        case .dusk:
            Palette(bg: 0x1f1e1d, surface: 0x282725, raised: 0x302f2c, ink: 0xefede5, ink2: 0xb0aea5, ink3: 0x807e77,
                    ink4: 0x57554f, line: 0x3a3936, accent: 0xadd6e8, solidAccent: 0x29596e, secondaryFill: 0x383633,
                    note: 0x292826, shadow: 0x000000, isDark: true)
        case .night:
            Palette(bg: 0x000000, surface: 0x121212, raised: 0x1a1a1a, ink: 0xdbd9d2, ink2: 0x9b9991, ink3: 0x6c6a64,
                    ink4: 0x45443f, line: 0x262624, accent: 0x8fc3db, solidAccent: 0x265468, secondaryFill: 0x232321,
                    note: 0x111111, shadow: 0x000000, isDark: true)
        }
    }
}

/// The theme the reader chose: one of the themes, or Auto, which follows the
/// phone between Paper and Dusk.
enum ThemeChoice: String, CaseIterable, Identifiable, Codable {
    case auto, paper, white, sepia, dusk, night

    var id: String { rawValue }

    var label: String { self == .auto ? "Auto" : (Theme(rawValue: rawValue)?.label ?? rawValue) }

    func resolved(_ scheme: ColorScheme) -> Theme {
        if self == .auto { return scheme == .dark ? .dusk : .paper }
        return Theme(rawValue: rawValue) ?? .paper
    }
}

struct Palette: Equatable {
    let bg, surface, raised, ink, ink2, ink3, ink4, line, accent, solidAccent, secondaryFill, note, shadowColor: Color
    let isDark: Bool
    let bgHex: UInt32
    let inkHex: UInt32
    let solidAccentHex: UInt32
    let secondaryFillHex: UInt32

    init(bg: UInt32, surface: UInt32, raised: UInt32, ink: UInt32, ink2: UInt32, ink3: UInt32, ink4: UInt32,
         line: UInt32, accent: UInt32, solidAccent: UInt32, secondaryFill: UInt32, note: UInt32, shadow: UInt32, isDark: Bool) {
        self.bg = Color(hex: bg)
        self.surface = Color(hex: surface)
        self.raised = Color(hex: raised)
        self.ink = Color(hex: ink)
        self.ink2 = Color(hex: ink2)
        self.ink3 = Color(hex: ink3)
        self.ink4 = Color(hex: ink4)
        self.line = Color(hex: line)
        self.accent = Color(hex: accent)
        self.solidAccent = Color(hex: solidAccent)
        self.secondaryFill = Color(hex: secondaryFill)
        self.note = Color(hex: note)
        self.shadowColor = Color(hex: shadow)
        self.isDark = isDark
        self.bgHex = bg
        self.inkHex = ink
        self.solidAccentHex = solidAccent
        self.secondaryFillHex = secondaryFill
    }

    /// A faint wash of ink, for chips and pressed states.
    var chip: Color { ink.opacity(0.06) }
    var chip2: Color { ink.opacity(0.10) }
    /// Recessed surface and legible muted ink for inactive/disabled buttons.
    var disabledFill: Color { ink.opacity(isDark ? 0.08 : 0.06) }
    var disabledLabel: Color { ink2.opacity(isDark ? 0.72 : 0.65) }
    /// Top-lit hairline edge that gives dark-mode secondary buttons crisp definition.
    var buttonHairline: LinearGradient {
        LinearGradient(
            colors: isDark
                ? [ink.opacity(0.22), ink.opacity(0.08)]
                : [ink.opacity(0.07), ink.opacity(0.14)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
    var shadow: Color { shadowColor.opacity(isDark ? 0.5 : 0.13) }
    var softShadow: Color { shadowColor.opacity(isDark ? 0.3 : 0.07) }
    var uiBackground: UIColor { UIColor(hex: bgHex) }
    var colorScheme: ColorScheme { isDark ? .dark : .light }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xff) / 255,
            green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255,
            opacity: opacity
        )
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xff) / 255,
            green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255,
            alpha: 1
        )
    }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue: Palette = Theme.paper.palette
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}
