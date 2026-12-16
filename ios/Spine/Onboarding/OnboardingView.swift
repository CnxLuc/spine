import SwiftUI

/// The first time Spine opens: what it does, shown on a real page; who reads,
/// with the plan you already pay for; and how to send it an article.
struct OnboardingView: View {
    let onDone: () -> Void

    @Environment(ChatGPTAccount.self) private var account
    @Environment(\.palette) private var palette
    @State private var page = 0
    @State private var signInError: String?
    @AppStorage("consent", store: AppGroup.defaults) private var consent = false

    var body: some View {
        ZStack {
            palette.bg.ignoresSafeArea()
            switch page {
            case 0: welcome.transition(.asymmetric(insertion: .opacity, removal: .move(edge: .leading).combined(with: .opacity)))
            case 1: chatgpt.transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity)))
            default: share.transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.5, bounce: 0.1), value: page)
        .alert("Couldn’t sign in", isPresented: Binding(get: { signInError != nil }, set: { if !$0 { signInError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(signInError ?? "")
        }
        .chatGPTWelcome(over: .onboarding, palette: palette)
    }

    // MARK: Pages

    private var welcome: some View {
        OnboardingPage { compactHeight in
            VStack(alignment: .leading, spacing: 0) {
                Text("Spine")
                    .font(.serif(20, weight: .semibold))
                    .foregroundStyle(palette.ink2)
                    .padding(.bottom, compactHeight ? 12 : 18)
                LensDemo()
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: compactHeight ? 210 : 300, maxHeight: compactHeight ? 320 : 470)
                    .layoutPriority(1)
                    .padding(.bottom, compactHeight ? 18 : 24)
                Text("Read long writing,\ncalmly.")
                    .font(.serif(32, weight: .semibold, relativeTo: .largeTitle))
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 10)
                Text("Every piece has a spine: the sentences that carry it. Spine brings them forward and lets you choose how much of the rest you see.")
                    .font(.serif(18, relativeTo: .body))
                    .foregroundStyle(palette.ink2)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 16)
            }
            .padding(.horizontal, 26)
            .padding(.top, 12)
        } actions: {
            primary("Continue") { page = 1 }
                .padding(.horizontal, 26)
                .padding(.bottom, 12)
        }
    }

    private var chatgpt: some View {
        OnboardingPage { _ in
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 20)
                Image(decorative: "ChatGPTLogo")
                    .resizable()
                    .frame(width: 40, height: 40)
                    .foregroundStyle(palette.ink)
                    .padding(.bottom, 24)
                Text("Let ChatGPT read with you")
                    .font(.serif(32, weight: .semibold, relativeTo: .largeTitle))
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 14)
                Text("ChatGPT reads each article once, picks the sentences that carry it, folds the rest and writes a note for each section. It runs on your ChatGPT Plus or Pro plan, with nothing extra to pay. ChatGPT Free can’t be used. The sample essay works without signing in.")
                    .font(.serif(18, relativeTo: .body))
                    .foregroundStyle(palette.ink2)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 22)
                VStack(alignment: .leading, spacing: 12) {
                    Point(icon: "doc.text", text: "Spine sends OpenAI’s ChatGPT the text of the articles you open, and nothing else.",
                          link: ("Privacy policy", Self.privacy))
                    Point(icon: "lock", text: "Your sign-in stays in this \(DeviceCopy.noun)’s Keychain and only ever goes to OpenAI.")
                    Point(icon: "gauge.with.dots.needle.33percent", text: "Reading counts toward your plan’s usage limits, like any other use.")
                }
                Spacer(minLength: 24)
            }
            .padding(.horizontal, 26)
        } actions: {
            VStack(spacing: 0) {
                ContinueWithChatGPT(busy: account.signingIn) { signIn() }
                Button("Not now") { page = 2 }
                    .font(.callout.weight(.medium))
                    .foregroundStyle(palette.ink2)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 48)
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 8)
        }
    }

    private var share: some View {
        OnboardingPage { _ in
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 20)
                ShareSheetSketch()
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 34)
                Text("Send Spine an article")
                    .font(.serif(32, weight: .semibold, relativeTo: .largeTitle))
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 12)
                Text("In Safari or any app, tap Share, then Spine. It keeps the article in your library, ready when you are. You can also paste a link.")
                    .font(.serif(18, relativeTo: .body))
                    .foregroundStyle(palette.ink2)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Don’t see Spine? Scroll the row of apps to the end, tap More, and add it.")
                    .font(.subheadline)
                    .foregroundStyle(palette.ink3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
                Spacer(minLength: 24)
            }
            .padding(.horizontal, 26)
        } actions: {
            primary("Start reading", action: onDone)
                .padding(.horizontal, 26)
                .padding(.bottom, 12)
        }
    }

    // MARK: Pieces

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 54)
                .foregroundStyle(palette.bg)
                .background(palette.ink, in: Capsule())
        }
        .buttonStyle(PressStyle())
    }

    static let privacy = URL(string: "https://cnxluc.github.io/spine/privacy.html")!

    private func signIn() {
        Task {
            do {
                consent = true
                try await account.signIn()
                ChatGPTWelcome.shared.showIfFirst(over: .onboarding)
                page = 2
            } catch SignInError.cancelled {
            } catch {
                signInError = error.localizedDescription
            }
        }
    }
}

/// A first-run page: its words, then its buttons, always at the bottom of the
/// screen. When the words fit, they're laid out as on a page that doesn't
/// scroll, spacers and all. At the larger text sizes they scroll, so the
/// buttons can always be reached.
private struct OnboardingPage<Content: View, Actions: View>: View {
    @ViewBuilder var content: (_ compactHeight: Bool) -> Content
    @ViewBuilder var actions: Actions
    @Environment(\.palette) private var palette

    var body: some View {
        GeometryReader { proxy in
            let totalHeight = proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
            let compactHeight = totalHeight > 0 && totalHeight < 720
            let tallTopInset: CGFloat = totalHeight >= 960 ? min(96, (totalHeight - 820) * 0.28) : 0
            ScrollView {
                content(compactHeight)
                    .padding(.top, tallTopInset)
                    .frame(maxWidth: 520, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: proxy.size.height, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        // Paper under the status bar, so words scrolled up don't run behind
        // the time.
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: 0).background(palette.bg)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actions
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
                .background(palette.bg)
        }
    }
}

private struct Point: View {
    let icon: String
    let text: String
    /// A link at the end of the text.
    var link: (title: String, url: URL)?
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            // A bullet: VoiceOver read it by its symbol's name.
            Image(systemName: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(palette.accent)
                .frame(minWidth: 20)
                .accessibilityHidden(true)
            Text(words)
                .font(.subheadline)
                .foregroundStyle(palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var words: AttributedString {
        var words = AttributedString(text)
        if let link {
            var linked = AttributedString(link.title)
            linked.link = link.url
            linked.foregroundColor = palette.accent
            words += AttributedString(" ") + linked
        }
        return words
    }
}

/// A sketch of the share sheet, with Spine in the row of apps.
private struct ShareSheetSketch: View {
    @Environment(\.palette) private var palette
    @State private var lifted = false

    var body: some View {
        VStack(spacing: 14) {
            Capsule().fill(palette.ink4.opacity(0.6)).frame(width: 36, height: 5)
            HStack(spacing: 18) {
                ForEach(0..<4, id: \.self) { index in
                    VStack(spacing: 7) {
                        if index == 1 {
                            SpineMark()
                                .frame(width: 58, height: 58)
                                .scaleEffect(lifted ? 1.08 : 1)
                        } else {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(palette.chip2)
                                .frame(width: 58, height: 58)
                        }
                        Text(index == 1 ? "Spine" : " ")
                            .font(.system(size: 12, weight: index == 1 ? .semibold : .regular))
                            .foregroundStyle(palette.ink)
                        Capsule().fill(index == 1 ? .clear : palette.chip2).frame(width: 40, height: 6).opacity(index == 1 ? 0 : 1)
                    }
                }
            }
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 22)
        .background(palette.raised, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .shadow(color: palette.shadow, radius: 26, y: 12)
        .onAppear {
            withAnimation(.spring(duration: 0.8, bounce: 0.4).repeatForever(autoreverses: true).delay(0.4)) { lifted = true }
        }
        .accessibilityHidden(true)
    }
}

/// The four lenses on a real page, one after another: everything, then the
/// key sentences as you skim, then the supercut, then the outline.
struct LensDemo: View {
    @Environment(ReaderSettings.self) private var settings
    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var scheme
    @State private var controller = ReaderController()
    @State private var lens: Lens = .read
    @State private var shown = false

    var body: some View {
        VStack(spacing: 14) {
            WebViewHost(webView: controller.webView, palette: palette)
                .overlay { if !shown { palette.surface.transition(.opacity) } }
                .background(palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(palette.line, lineWidth: 0.5))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            // The same lens bar the reader uses, so it's already familiar.
            LensBar(lens: lens, info: [:], compact: true, onSelect: { _ in }, onUnavailable: { _ in }, onXray: { _ in })
                .frame(maxWidth: 360)
                // Part of the picture: its names grow only as far as
                // “Supercut” still fits a 375-point phone.
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .allowsHitTesting(false)
                .animation(.spring(duration: 0.45, bounce: 0.15), value: lens)
        }
        // Nothing here can be tapped, so VoiceOver hears one description
        // instead of the page's words and four buttons that do nothing.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("A sample page, shown in Read, Skim, Supercut and Outline in turn")
        .accessibilityAddTraits(.isImage)
        .task {
            await controller.ready()
            var appearance = settings.appearance(scheme)
            appearance["size"] = 17
            _ = await controller.command("demo", ["settings": appearance])
            withAnimation(.easeOut(duration: 0.4)) { shown = true }
            var index = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(lens == .read ? 2.2 : 2.8))
                index = (index + 1) % Lens.allCases.count
                let next = Lens.allCases[index]
                lens = next
                _ = await controller.command("demoLens", ["lens": next.rawValue])
            }
        }
    }
}
