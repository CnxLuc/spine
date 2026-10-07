import Observation
import SwiftUI

/// OpenAI asks apps to say, once, the first time someone signs in with their
/// ChatGPT plan, that reading uses it and where to manage it.
@Observable
final class ChatGPTWelcome {
    static let shared = ChatGPTWelcome()
    var isPresented = false

    func showIfFirst() {
        guard !AppGroup.defaults.bool(forKey: "chatgptWelcomed") else { return }
        AppGroup.defaults.set(true, forKey: "chatgptWelcomed")
        // After the sign-in sheet has finished going away.
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            isPresented = true
        }
    }
}

struct ChatGPTWelcomeView: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            Image("ChatGPTLogo")
                .resizable()
                .frame(width: 38, height: 38)
                .foregroundStyle(palette.ink)
                .padding(.top, 34)
            Text("You’re using your ChatGPT plan")
                .font(.serif(25, weight: .semibold, relativeTo: .title2))
                .foregroundStyle(palette.ink)
                .multilineTextAlignment(.center)
            Text("Spine’s reading uses your ChatGPT plan and counts toward its limits. You can manage usage in your ChatGPT settings.")
                .font(.system(size: 15.5))
                .foregroundStyle(palette.ink2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button { dismiss() } label: {
                Text("Got it")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .foregroundStyle(palette.bg)
                    .background(palette.ink, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(PressStyle())
            Link("Manage usage", destination: ChatGPTAccount.manageUsage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(palette.ink2)
                .padding(.bottom, 8)
        }
        .padding(.horizontal, 28)
        .presentationDetents([.height(400)])
        .presentationBackground(palette.raised)
    }
}
