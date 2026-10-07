import SwiftUI
import UIKit

/// Newsreader, the reader's serif, for titles and headings around the app, so
/// the library reads like the page. It grows with the phone's text size.
extension Font {
    static func serif(_ size: CGFloat, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(Newsreader.name(for: weight), size: size, relativeTo: style)
    }

    static func serifItalic(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("Newsreader16pt-Italic", size: size, relativeTo: style)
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
            .font(.system(size: 11.5, weight: .semibold))
            .tracking(0.9)
            .textCase(.uppercase)
            .foregroundStyle(palette.ink3)
    }
}

extension View {
    func kicker() -> some View { modifier(KickerStyle()) }
}
