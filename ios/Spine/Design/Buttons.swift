import SwiftUI

/// Spine's button hierarchy across every theme (Paper, White, Sepia, Dusk, Night).
/// Never delegates prominent fills to system `.tint` (which renders white labels
/// over light ink/accent fills in dark mode); every variant pairs an explicit
/// surface, hairline edge, and high-contrast label.
enum SpineButtonEmphasis {
    /// Solid ink capsule with inverted paper/dark text (≥ 11:1 contrast in all themes).
    case primary
    /// Elevated tonal capsule with a subtle top-lit hairline edge and full ink text (≥ 10:1).
    case secondary
    /// Subtle crimson surface for destructive actions such as removing a failed book.
    case destructive
}

enum SpineButtonSize {
    case compact    // 40 pt tall — inline card actions and dense bars
    case regular    // 44 pt tall — dialogs, sheets, and reader empty/error states
    case prominent  // 52–54 pt tall — full-width primary actions (onboarding, sheets)

    var minHeight: CGFloat {
        switch self {
        case .compact: 40
        case .regular: 46
        case .prominent: 52
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .compact: 16
        case .regular: 20
        case .prominent: 22
        }
    }

    var verticalPadding: CGFloat {
        switch self {
        case .compact: 6
        case .regular: 8
        case .prominent: 10
        }
    }

    var font: Font {
        switch self {
        case .compact: .subheadline.weight(.semibold)
        case .regular: .callout.weight(.semibold)
        case .prominent: .headline
        }
    }
}

/// Shared visual chrome for both `Button` (via `SpineButtonStyle`) and `Link`
/// (via `SpinePill`) so every capsule action across Spine speaks one craft language.
struct SpinePillChrome: ViewModifier {
    let emphasis: SpineButtonEmphasis
    var size: SpineButtonSize = .regular
    var fullWidth: Bool = false
    var active: Bool = true
    var isPressed: Bool = false

    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    private var interactive: Bool { isEnabled && active }

    private var foreground: Color {
        guard interactive else { return palette.disabledLabel }
        switch emphasis {
        case .primary: return palette.bg
        case .secondary: return palette.ink
        case .destructive: return Color(hex: palette.isDark ? 0xff7b72 : 0xc92a2a)
        }
    }

    private var fill: Color {
        guard interactive else { return palette.disabledFill }
        switch emphasis {
        case .primary: return palette.ink
        case .secondary: return palette.secondaryFill
        case .destructive: return Color(hex: palette.isDark ? 0xff453a : 0xd92d20).opacity(palette.isDark ? 0.16 : 0.10)
        }
    }

    func body(content: Content) -> some View {
        content
            .font(size.font)
            .multilineTextAlignment(.center)
            .padding(.horizontal, size.horizontalPadding)
            .padding(.vertical, size.verticalPadding)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(minHeight: size.minHeight)
            .foregroundStyle(foreground)
            .background {
                Capsule()
                    .fill(fill)
                    .overlay {
                        if isPressed && interactive {
                            Capsule().fill(emphasis == .primary ? palette.bg.opacity(0.12) : palette.ink.opacity(0.08))
                        }
                    }
            }
            .overlay {
                if !interactive {
                    Capsule().strokeBorder(palette.line.opacity(0.75), lineWidth: 0.75)
                } else if emphasis == .secondary {
                    Capsule().strokeBorder(palette.buttonHairline, lineWidth: 0.75)
                } else if emphasis == .destructive {
                    Capsule().strokeBorder(Color(hex: palette.isDark ? 0xff6b63 : 0xd92d20).opacity(0.28), lineWidth: 0.75)
                } else if emphasis == .primary && palette.isDark {
                    Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                }
            }
            .shadow(
                color: interactive && emphasis == .primary ? palette.softShadow : .clear,
                radius: isPressed ? 2 : 8,
                y: isPressed ? 1 : 3
            )
            .contentShape(Capsule())
            .scaleEffect(isPressed && interactive ? 0.972 : 1)
            .animation(.spring(duration: 0.24, bounce: 0.25), value: isPressed)
            .animation(.easeOut(duration: 0.18), value: interactive)
    }
}

struct SpineButtonStyle: ButtonStyle {
    let emphasis: SpineButtonEmphasis
    var size: SpineButtonSize = .regular
    var fullWidth: Bool = false
    /// Visually dims into the legible inactive state while still allowing taps
    /// (for example, Add in AddLinkSheet showing a hint when text isn't a URL).
    var active: Bool = true

    init(_ emphasis: SpineButtonEmphasis, size: SpineButtonSize = .regular, fullWidth: Bool = false, active: Bool = true) {
        self.emphasis = emphasis
        self.size = size
        self.fullWidth = fullWidth
        self.active = active
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(SpinePillChrome(
                emphasis: emphasis,
                size: size,
                fullWidth: fullWidth,
                active: active,
                isPressed: configuration.isPressed
            ))
    }
}

extension View {
    /// Applies Spine's capsule button chrome to non-Button tappables such as `Link`.
    func spinePill(_ emphasis: SpineButtonEmphasis, size: SpineButtonSize = .regular, fullWidth: Bool = false) -> some View {
        modifier(SpinePillChrome(emphasis: emphasis, size: size, fullWidth: fullWidth))
    }
}
