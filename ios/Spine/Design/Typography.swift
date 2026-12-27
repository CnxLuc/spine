import SwiftUI
import UIKit

/// Spine uses two typefaces across the app: Newsreader (serif) for editorial
/// titles and reading prose, and SF Pro (system sans) for UI copy, subtitles,
/// labels and controls. Newsreader grows with the phone's text size.
extension Font {
    static func serif(_ size: CGFloat, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(Newsreader.name(for: weight), size: size, relativeTo: style)
    }

    static func serifItalic(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("Newsreader16pt-Italic", size: size, relativeTo: style)
    }

    /// Newsreader at one size whatever the phone's text size, for letters
    /// that are part of a picture, such as a theme's swatch.
    static func serif(fixed size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom(Newsreader.name(for: weight), fixedSize: size)
    }

    static func serifItalic(fixed size: CGFloat) -> Font {
        .custom("Newsreader16pt-Italic", fixedSize: size)
    }
}

enum Newsreader {
    static func name(for weight: Font.Weight) -> String {
        switch weight {
        case .medium: "NewsreaderRoman-Medium"
        case .semibold: "NewsreaderRoman-SemiBold"
        case .bold, .heavy, .black: "NewsreaderRoman-Bold"
        case .light, .thin, .ultraLight: "NewsreaderRoman-Light"
        default: "Newsreader16pt-Regular"
        }
    }

    static func uiFont(_ size: CGFloat, weight: Font.Weight = .regular) -> UIFont {
        UIFont(name: name(for: weight), size: size) ?? .systemFont(ofSize: size)
    }
}

/// Small caps-style labels above titles: the site, a section name.
struct KickerStyle: ViewModifier {
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content
            .font(.caption2.weight(.semibold))
            .tracking(0.9)
            .textCase(.uppercase)
            .foregroundStyle(palette.ink3)
    }
}

extension View {
    func kicker() -> some View { modifier(KickerStyle()) }

    /// A line limit at the usual text sizes, and none at the accessibility
    /// sizes, where a few lines hold only a few words.
    func lineLimit(usually limit: Int?) -> some View { modifier(UsualLineLimit(limit: limit)) }

    /// A separator between the views of an AdaptiveStack, such as a middle
    /// dot, left out at the accessibility sizes, where each view has its own
    /// line.
    func separatorInLine() -> some View { modifier(SeparatorInLine()) }
}

private struct UsualLineLimit: ViewModifier {
    let limit: Int?
    @Environment(\.dynamicTypeSize) private var type

    func body(content: Content) -> some View {
        content.lineLimit(type.isAccessibilitySize ? nil : limit)
    }
}

private struct SeparatorInLine: ViewModifier {
    @Environment(\.dynamicTypeSize) private var type

    func body(content: Content) -> some View {
        if !type.isAccessibilitySize { content }
    }
}

/// Its views side by side at the usual text sizes, and one above the other at
/// the accessibility sizes, where a row has no room for both and would break
/// its words.
struct AdaptiveStack<Content: View>: View {
    var alignment: VerticalAlignment = .center
    var spacing: CGFloat?
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
        layout { content }
    }
}
