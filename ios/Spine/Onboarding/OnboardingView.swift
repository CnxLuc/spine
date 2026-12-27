import SwiftUI

/// The first time Spine opens, in three pages you swipe through: the four
/// reading lenses on a real page, sharing any article to Spine, and connecting
/// your own ChatGPT plan. Every page opens with its headline at the top; the
/// primary button stays disabled until you reach the last page. Settings shows
/// it again.
struct OnboardingView: View {
    /// Shown again from Settings, where it can be closed from any page.
    var replay = false
    let onDone: () -> Void

    private enum Page: Int, CaseIterable, Identifiable {
        case lenses, share, chatgpt
        var id: Int { rawValue }
    }

    @Environment(ChatGPTAccount.self) private var account
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: Page? = .lenses
    @State private var signInError: String?
    /// A phone with room for the sample page at a slightly larger size.
    @State private var tall = true
    @AccessibilityFocusState private var heard: Page?
    @AppStorage("consent", store: AppGroup.defaults) private var consent = false
    @AppStorage("bookChatConsent", store: AppGroup.defaults) private var chatConsent = false

    private var page: Page { position ?? .lenses }
    private var finished: Bool { page == .chatgpt }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(Page.allCases) { item in
                    content(item)
                        // Room for the pinned footer, which stays put over the pages.
                        .safeAreaInset(edge: .bottom, spacing: 0) { footer.hidden() }
                        .containerRelativeFrame(.horizontal)
                        .accessibilityHidden(item != page)
                        .id(item)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
        .scrollPosition(id: $position)
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) { bar }
        .overlay(alignment: .bottom) { footer }
        .background(palette.bg.ignoresSafeArea())
        .onGeometryChange(for: Bool.self) { $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom >= 780 } action: { tall = $0 }
        // VoiceOver goes to the new page's headline, not back to the top.
        .onChange(of: page) { heard = page }
        .alert("Couldn’t sign in", isPresented: Binding(get: { signInError != nil }, set: { if !$0 { signInError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(signInError ?? "")
        }
    }

    // MARK: Pages

    @ViewBuilder private func content(_ item: Page) -> some View {
        switch item {
        case .lenses:
            OnboardingPage(
                title: "Four ways to read",
                line: "Go from the full essay to its key ideas in a tap.",
                heard: $heard,
                page: item
            ) {
                LensDemo(active: page == item, size: tall ? 17 : 16)
            }
        case .share:
            OnboardingPage(
                title: "Share any article",
                line: "Tap Share in Safari, then Spine. Paste links or import PDFs and EPUBs anytime.",
                heard: $heard,
                page: item
            ) {
                VStack(spacing: 22) {
                    ShareSheetSketch(active: page == item)
                    Text("Missing? Scroll right → More")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(palette.ink2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(palette.chip, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .accessibilityLabel("Missing? Scroll the apps right, then tap More.")
                }
            }
        case .chatgpt:
            OnboardingPage(
                title: "Bring your ChatGPT plan",
                line: "Spine is free. Your Plus or Pro plan writes the notes behind every lens.",
                heard: $heard,
                page: item
            ) {
                VStack(alignment: .leading, spacing: 0) {
                    Point(
                        icon: "sparkles",
                        title: "Powers Skim, Supercut, Outline & chat",
                        detail: "ChatGPT reads each piece once to pick key sentences and answer your questions."
                    )
                    Divider().overlay(palette.line)
                    Point(
                        icon: "checkmark.seal",
                        title: "No Spine subscription",
                        detail: "Uses the ChatGPT Plus or Pro plan you already pay for. Without it, Read still works."
                    )
                    Divider().overlay(palette.line)
                    Point(
                        icon: "lock",
                        title: "Straight to OpenAI",
                        detail: "Pages and chats go to OpenAI and count toward plan limits. Sign-in stays in Keychain.",
                        link: ("Privacy", Self.privacy)
                    )
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
                .background(palette.raised, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(palette.line.opacity(0.7), lineWidth: 0.5))
            }
        }
    }

    // MARK: Pieces

    /// Back, where you are, and, from Settings, a way out.
    private var bar: some View {
        HStack {
            ZStack {
                if page != .lenses {
                    Button { go(-1) } label: { barIcon("chevron.backward") }
                        .accessibilityLabel("Back")
                        .transition(.opacity)
                }
            }
            .frame(width: 44, height: 44)
            Spacer()
            HStack(spacing: 7) {
                ForEach(Page.allCases) { item in
                    Capsule()
                        .fill(item == page ? palette.ink : palette.ink4.opacity(0.7))
                        .frame(width: item == page ? 22 : 6, height: 6)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Page \(page.rawValue + 1) of \(Page.allCases.count)")
            Spacer()
            ZStack {
                if replay {
                    Button(action: onDone) { barIcon("xmark") }
                        .accessibilityLabel("Close")
                }
            }
            .frame(width: 44, height: 44)
        }
        .padding(.horizontal, 12)
        .animation(.spring(duration: 0.4, bounce: 0.2), value: page)
        // Paper under the status bar, so words scrolled up don't run behind
        // the time.
        .background(palette.bg)
    }

    private func barIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(palette.ink2)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    /// One consistent footer across all three pages: the primary action stays
    /// grayed out until you swipe to the last page, paired with a swipe cue
    /// that gives way to “Not now” at the end.
    private var footer: some View {
        VStack(spacing: 0) {
            if account.signedIn {
                primary("Start reading", action: onDone)
                    .disabled(!finished)
            } else {
                ContinueWithChatGPT(busy: account.signingIn) { signIn() }
                    .disabled(!finished)
            }

            ZStack {
                if !finished {
                    HStack(spacing: 5) {
                        Text("Swipe to continue")
                        Image(systemName: "arrow.right")
                            .font(.caption.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(palette.ink3)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .transition(.opacity)
                } else if !account.signedIn {
                    Button("Not now", action: onDone)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(palette.ink2)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .transition(.opacity)
                } else {
                    Color.clear.frame(height: 48)
                }
            }
            .padding(.bottom, 8)
            .animation(.easeOut(duration: 0.22), value: finished)
        }
        .padding(.horizontal, 26)
        .padding(.top, 8)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .background(palette.bg)
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(SpineButtonStyle(.primary, size: .prominent, fullWidth: true))
    }

    static let privacy = URL(string: "https://cnxluc.github.io/spine/privacy.html")!

    private func go(_ step: Int) {
        guard let next = Page(rawValue: page.rawValue + step) else { return }
        if reduceMotion {
            position = next
        } else {
            withAnimation(.spring(duration: 0.55, bounce: 0.1)) { position = next }
        }
    }

    private func signIn() {
        Task {
            do {
                consent = true
                chatConsent = true
                try await account.signIn()
                // Over the screen beneath: this one is on its way out.
                ChatGPTWelcome.shared.showIfFirst(over: replay ? .settings : .app)
                onDone()
            } catch SignInError.cancelled {
            } catch {
                signInError = error.localizedDescription
            }
        }
    }
}

/// Every onboarding page follows the same geometry: title and one-line
/// subtitle pinned consistently at the top, visual or explanation below.
private struct OnboardingPage<Page: Hashable, Content: View>: View {
    let title: String
    let line: String
    let heard: AccessibilityFocusState<Page?>.Binding
    let page: Page
    @ViewBuilder var content: Content

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 0) {
                Headline(title: title, line: line)
                    .accessibilityFocused(heard, equals: page)
                    .padding(.top, 10)
                    .padding(.bottom, 22)
                Spacer(minLength: 0)
                content.frame(maxWidth: .infinity)
                Spacer(minLength: 16)
            }
        }
    }
}

/// Lays a page out over the whole screen while it fits. At the larger text
/// sizes it scrolls. On an iPad it keeps to the middle.
private struct PageScroll<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                content
                    .padding(.horizontal, 26)
                    .frame(maxWidth: 520, alignment: .leading)
                    .frame(minHeight: min(proxy.size.height, 720))
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct Headline: View {
    let title: String
    let line: String
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.serif(32, weight: .semibold, relativeTo: .largeTitle))
                .foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(line)
                .font(.callout)
                .foregroundStyle(palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Point: View {
    let icon: String
    let title: String
    let detail: String
    /// A link at the end of the detail line.
    var link: (title: String, url: URL)?
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.accent)
                .frame(width: 24, alignment: .center)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(words)
                    .font(.footnote)
                    .foregroundStyle(palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 14)
    }

    private var words: AttributedString {
        var words = AttributedString(detail)
        if let link {
            var linked = AttributedString(link.title)
            linked.link = link.url
            linked.foregroundColor = palette.accent
            words += AttributedString(" ") + linked
        }
        return words
    }
}
