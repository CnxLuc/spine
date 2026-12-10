import SwiftUI

/// OpenAI's approved Continue with ChatGPT button: black with white words, or
/// white with black words on a dark page, with the ChatGPT logo.
struct ContinueWithChatGPT: View {
    var title = "Continue with ChatGPT"
    var busy = false
    let action: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if busy {
                    ProgressView()
                        .tint(palette.isDark ? .black : .white)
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
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 52)
            .foregroundStyle(palette.isDark ? Color.black : Color.white)
            .background(palette.isDark ? Color.white : Color.black, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(busy)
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
