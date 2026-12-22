import SwiftUI

/// The first time Spine opens, in four pages you can swipe: skimming, on a
/// real page to play with; sharing an article; loading a book; and reading
/// with ChatGPT. Each page is a picture, a headline and one line. Settings
/// shows it again.
struct OnboardingView: View {
    /// Shown again from Settings, where it can be closed from any page.
    var replay = false
    let onDone: () -> Void

    private enum Page: Int, CaseIterable, Identifiable {
        case skim, share, books, chatgpt
        var id: Int { rawValue }
    }

    @Environment(ChatGPTAccount.self) private var account
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: Page? = .skim
    @State private var signInError: String?
    /// A phone with room for the sample page at the reader's own text size.
    @State private var tall = true
    @AccessibilityFocusState private var heard: Page?
    @AppStorage("consent", store: AppGroup.defaults) private var consent = false
    @AppStorage("bookChatConsent", store: AppGroup.defaults) private var chatConsent = false

    private var page: Page { position ?? .skim }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(Page.allCases) { item in
                    content(item)
                        // Room for the buttons, which stay put over the pages.
                        .safeAreaInset(edge: .bottom, spacing: 0) { actions(item).hidden() }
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
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                if page == .chatgpt {
                    actions(.chatgpt).transition(.opacity)
                } else {
                    actions(.skim).transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.25), value: page == .chatgpt)
        }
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
        case .skim:
            OnboardingPage(title: "Skim the spine", line: "Key sentences stay sharp. The rest fades away.",
                           heard: $heard, page: item) {
                LensDemo(active: page == item, size: tall ? 19 : 17)
            }
        case .share:
            OnboardingPage(title: "Share any article", line: "Tap Share, then Spine. Or paste a link.",
                           heard: $heard, page: item) {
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
        case .books:
            OnboardingPage(title: "Load your books", line: "EPUB, PDF, or Markdown, from Files or Share.",
                           heard: $heard, page: item) {
                BookImportSketch(active: page == item)
            }
        case .chatgpt:
            chatgpt
        }
    }

    private var chatgpt: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 16)
                Image(decorative: "ChatGPTLogo")
                    .resizable()
                    .frame(width: 40, height: 40)
                    .foregroundStyle(palette.ink)
                    .padding(.bottom, 22)
                Headline(title: "Read with ChatGPT", line: "Uses your ChatGPT Plus or Pro plan.")
                    .accessibilityFocused($heard, equals: .chatgpt)
                    .padding(.bottom, 26)
                VStack(alignment: .leading, spacing: 0) {
                    Point(icon: "doc.text", text: "Pages & chats go to OpenAI.", link: ("Privacy", Self.privacy))
                    Divider().overlay(palette.line)
                    Point(icon: "lock", text: "Sign-in stays in Keychain.")
                    Divider().overlay(palette.line)
                    Point(icon: "gauge.with.dots.needle.33percent", text: "Counts toward plan limits.")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 4)
                .background(palette.raised, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(palette.line.opacity(0.7), lineWidth: 0.5))
                Spacer(minLength: 24)
            }
        }
    }

    // MARK: Pieces

    /// Back, where you are, and, from Settings, a way out.
    private var bar: some View {
        HStack {
            ZStack {
                if page != .skim {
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

    private func actions(_ item: Page) -> some View {
        VStack(spacing: 0) {
            if item != .chatgpt {
                primary("Continue") { go(1) }.padding(.bottom, 12)
            } else if account.signedIn {
                primary("Start reading", action: onDone).padding(.bottom, 12)
            } else {
                ContinueWithChatGPT(busy: account.signingIn) { signIn() }
                Button("Not now", action: onDone)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(palette.ink2)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 48)
                    .padding(.bottom, 8)
            }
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

/// A page with its picture above its words, which sit at the same height on
/// every page.
private struct OnboardingPage<Page: Hashable, Picture: View>: View {
    let title: String
    let line: String
    let heard: AccessibilityFocusState<Page?>.Binding
    let page: Page
    @ViewBuilder var picture: Picture

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 12)
                picture.frame(maxWidth: .infinity)
                Spacer(minLength: 26)
                Headline(title: title, line: line, room: 2)
                    .accessibilityFocused(heard, equals: page)
                    .padding(.bottom, 12)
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
    /// How many lines of room the line has, whether or not it needs them.
    var room = 1
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.serif(34, weight: .semibold, relativeTo: .largeTitle))
                .foregroundStyle(palette.ink)
                .accessibilityAddTraits(.isHeader)
            ZStack(alignment: .topLeading) {
                Text(verbatim: Array(repeating: " ", count: room).joined(separator: "\n"))
                    .font(.serif(18, relativeTo: .body))
                    .hidden()
                // One line, a little smaller if it must be, or two.
                ViewThatFits(in: .horizontal) {
                    Text(line).font(.serif(18, relativeTo: .body)).lineLimit(1)
                    Text(line).font(.serif(16.5, relativeTo: .body)).lineLimit(1)
                    Text(type.isAccessibilitySize ? line : phrased).font(.serif(18, relativeTo: .body))
                }
                .foregroundStyle(palette.ink2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Every line here ends on a phrase of four words, such as “from Files or
    /// Share.” When it breaks, it breaks before that, not inside it.
    private var phrased: String {
        let words = line.split(separator: " ")
        return words.dropLast(4).joined(separator: " ") + " " + words.suffix(4).joined(separator: "\u{00A0}")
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
                .frame(minWidth: 22)
                .accessibilityHidden(true)
            Text(words)
                .font(.subheadline)
                .foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 13)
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
