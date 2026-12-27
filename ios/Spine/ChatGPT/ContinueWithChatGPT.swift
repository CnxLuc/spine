import SwiftUI

/// OpenAI's approved Continue with ChatGPT button: black with white words, or
/// white with black words on a dark page, with the ChatGPT logo.
struct ContinueWithChatGPT: View {
    var title = "Continue with ChatGPT"
    var busy = false
    let action: () -> Void

    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    private var active: Bool { isEnabled && !busy }

    private var foreground: Color {
        guard isEnabled else { return palette.disabledLabel }
        return palette.isDark ? Color.black : Color.white
    }

    private var fill: Color {
        guard isEnabled else { return palette.disabledFill }
        return palette.isDark ? Color.white : Color.black
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: action) {
            HStack(spacing: 12) {
                if busy {
                    ProgressView()
                        .tint(foreground)
                        .controlSize(.small)
                } else {
                    Image(decorative: "ChatGPTLogo")
                        .resizable()
                        .frame(width: 21, height: 21)
                }
                Text(title)
                    .font(.callout.weight(.medium))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 52)
            .foregroundStyle(foreground)
            .background(fill, in: shape)
            .overlay {
                if !isEnabled {
                    shape.strokeBorder(palette.line.opacity(0.75), lineWidth: 0.75)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(PressStyle())
        .disabled(!active)
        .animation(.easeOut(duration: 0.2), value: isEnabled)
        .accessibilityLabel(title)
    }
}

/// A button that gives a little under the finger.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.3), value: configuration.isPressed)
    }
}
