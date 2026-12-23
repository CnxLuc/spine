import SwiftUI

/// A conversation with the open book: the reader's questions in quiet pills,
/// the answers set like the page, each citation a way back into the text.
struct BookChatView: View {
    let record: ArticleRecord
    let controller: ReaderController
    let manifest: BookManifest
    let navigate: (BookDestination) -> Void
    let onSignIn: () -> Void
    let onConsent: () -> Void
    let onSettings: () -> Void

    @Environment(ChatGPTAccount.self) private var account
    @Environment(\.palette) private var palette
    @AppStorage("consent", store: AppGroup.defaults) private var consent = false
    /// Whoever agreed to ChatGPT before there were chats agreed to send what
    /// they open, not questions and marks: the chat asks them once.
    @AppStorage("bookChatConsent", store: AppGroup.defaults) private var chatConsent = false
    @FocusState private var focused: Bool
    @State private var confirmingClear = false
    /// The newest words stay in view until the reader scrolls away from them.
    @State private var following = true

    private static let end = "end"

    private var session: BookChatSession { .of(record.id) }
    private var canAsk: Bool { account.signedIn && !account.planRefused && consent && chatConsent }
    private var chapter: Int { controller.currentChapterIndex }

    var body: some View {
        VStack(spacing: 0) {
            if canAsk, controller.bookMode == .fiction || !session.messages.isEmpty { header }
            if !session.messages.isEmpty {
                conversation
            } else if canAsk {
                centred { opening }
            } else {
                centred { access }
            }
        }
        .foregroundStyle(palette.ink)
        .tint(palette.accent)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.openURL, OpenURLAction { url in
            if let number = BookChatText.chapter(url), manifest.chapters.indices.contains(number - 1) { open(manifest.chapters[number - 1]) }
            return .handled
        })
    }

    // MARK: Header

    private var header: some View {
        HStack {
            if controller.bookMode == .fiction { scope }
            Spacer()
            if !session.messages.isEmpty {
                Button { confirmingClear = true } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.ink2)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("New chat")
                .confirmationDialog("Clear this chat?", isPresented: $confirmingClear, titleVisibility: .visible) {
                    Button("Clear chat", role: .destructive) {
                        withAnimation(.easeOut(duration: 0.2)) { session.clear() }
                    }
                }
            }
        }
        .padding(.leading, 20)
        .padding(.trailing, 10)
        .frame(minHeight: 48)
    }

    /// How much of a novel an answer may give away.
    private var scope: some View {
        Button {
            Haptics.selection()
            withAnimation(.easeInOut(duration: 0.2)) { session.wholeBook.toggle() }
        } label: {
            Label(session.wholeBook ? "Whole book" : "Through Ch. \(chapter + 1)", systemImage: session.wholeBook ? "book" : "eye.slash")
                .font(.caption.weight(.semibold))
                .foregroundStyle(session.wholeBook ? palette.accent : palette.ink2)
                .padding(.horizontal, 11)
                .frame(minHeight: 28)
                .background(session.wholeBook ? palette.accent.opacity(0.1) : palette.chip, in: Capsule())
                .padding(.vertical, 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(session.wholeBook ? "Whole book, may contain spoilers" : "Spoiler-free, through chapter \(chapter + 1)")
        .accessibilityHint(session.wholeBook ? "Makes answers spoiler-free" : "Allows spoilers")
    }

    // MARK: Before the first question

    private func centred<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView { content().padding(24).frame(maxWidth: .infinity) }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { if canAsk { composer } }
    }

    private var opening: some View {
        VStack(spacing: 8) {
            BookCover(record: record, width: 42).padding(.bottom, 8)
            Text(record.title)
                .font(.serif(20, weight: .semibold, relativeTo: .title3))
                .multilineTextAlignment(.center)
            Text(whereabouts)
                .font(.caption.monospacedDigit())
                .foregroundStyle(palette.ink2)
            WrappingRow(spacing: 8) {
                ForEach(BookChatStarters.starters(manifest, mode: controller.bookMode, chapterIndex: chapter)) { starter in
                    Button(starter.title) { ask(starter.question) }
                        .buttonStyle(ChipStyle())
                        .accessibilityHint(starter.question)
                }
            }
            .padding(.top, 14)
        }
        .frame(maxWidth: 420)
    }

    private var whereabouts: String {
        let folio = controller.spread.folioLabel
        var parts = ["Ch. \(chapter + 1)"]
        if !folio.isEmpty { parts.append(folio) }
        if controller.bookMode == .fiction {
            parts.append(session.wholeBook ? "Whole book" : "Spoiler-free")
        } else if folio.isEmpty {
            parts[0] += " of \(manifest.chapters.count)"
            if controller.bookMap != nil { parts.append("Mapped") }
        }
        return parts.joined(separator: " · ")
    }

    /// Signed out, not agreed yet, or on a plan OpenAI turned down.
    private var access: some View {
        VStack(spacing: 10) {
            Text("Ask this book").font(.serif(24, weight: .semibold, relativeTo: .title2))
            Text(account.planRefused ? "Needs ChatGPT Plus or Pro." : "Sends ChatGPT your questions, marks and passages from the book.")
                .font(.subheadline)
                .foregroundStyle(palette.ink2)
            Group {
                if account.planRefused {
                    Button("Settings", action: onSettings).buttonStyle(SpineButtonStyle(.secondary))
                } else if account.signedIn {
                    Button("Allow ChatGPT") { chatConsent = true; onConsent() }.buttonStyle(SpineButtonStyle(.primary))
                } else {
                    ContinueWithChatGPT(busy: account.signingIn) { chatConsent = true; onSignIn() }.frame(maxWidth: 300)
                }
            }
            .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 320)
    }

    // MARK: The conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(session.messages) { message in
                        if message.role == .user {
                            Question(text: message.text)
                        } else {
                            // An answer kept to part of a novel links to no
                            // chapter past it.
                            Answer(text: message.text, manifest: manifest,
                                   through: message.wholeBook == true ? nil : message.chapterIndex.map { $0 + 1 }, open: open)
                        }
                    }
                    if session.asking {
                        ArrivingAnswer(session: session, manifest: manifest) { if following { proxy.scrollTo(Self.end, anchor: .bottom) } }
                    } else if session.unanswered, canAsk {
                        HStack(spacing: 12) {
                            Text(session.failure ?? "No answer yet.")
                                .font(.footnote)
                                .foregroundStyle(palette.ink2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Retry") { session.retry(chapterIndex: chapter, place: place) }
                                .buttonStyle(SpineButtonStyle(.secondary, size: .compact))
                        }
                    }
                    Color.clear.frame(height: 1).id(Self.end)
                }
                .padding(.horizontal, 22)
                .padding(.top, 14)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollDismissesKeyboard(.interactively)
            .overlay(alignment: .top) {
                // Turns fade out under the header rather than being cut.
                LinearGradient(colors: [palette.surface, palette.surface.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 14)
                    .allowsHitTesting(false)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if canAsk { composer } else { access.padding(24).frame(maxWidth: .infinity).background(palette.surface) }
            }
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting {
                    following = false
                } else if phase == .idle, !following {
                    let shown = context.geometry
                    following = shown.visibleRect.maxY >= shown.contentSize.height - 60
                }
            }
            // The keyboard, or a longer draft, takes room from the foot.
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height - $0.contentInsets.bottom } action: { _, _ in
                if following { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            // A new question, or an answer done: its chapters come under it.
            .onChange(of: session.messages.count) {
                if session.asking { following = true }
                guard following else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
        }
        .onChange(of: session.asking) { _, asking in
            guard !asking else { return }
            if let answer = session.messages.last, answer.role == .assistant {
                Haptics.tap("soft")
                AccessibilityNotification.Announcement(answer.text).post()
            } else if let failure = session.failure {
                AccessibilityNotification.Announcement(failure).post()
            }
        }
    }

    // MARK: Composer

    private var composer: some View {
        @Bindable var session = session
        let ready = !session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 0) {
            TextField("Ask the book…", text: $session.draft, axis: .vertical)
                .lineLimit(1...5)
                .font(.callout)
                .focused($focused)
                .padding(.leading, 16)
                .padding(.vertical, 12)
                // Return sends from a keyboard; with Shift it starts a line.
                .onKeyPress(keys: [.return], phases: .down) { press in
                    guard press.modifiers.isEmpty else { return .ignored }
                    send()
                    return .handled
                }
            Button {
                if session.asking { session.stop() } else { send() }
            } label: {
                Image(systemName: session.asking ? "stop.fill" : "arrow.up")
                    .font(.system(size: session.asking ? 12 : 15, weight: .bold))
                    .foregroundStyle(ready || session.asking ? palette.bg : palette.disabledLabel)
                    .frame(width: 32, height: 32)
                    .background(ready || session.asking ? palette.ink : palette.disabledFill, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .disabled(!ready && !session.asking)
            .accessibilityLabel(session.asking ? "Stop" : "Send")
        }
        .frame(minHeight: 44)
        .background {
            // The field takes taps only on its line of text; this takes them
            // anywhere in the capsule.
            RoundedRectangle(cornerRadius: 22, style: .continuous).fill(palette.raised).onTapGesture { focused = true }
        }
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(palette.line, lineWidth: 0.75).allowsHitTesting(false))
        .shadow(color: palette.softShadow, radius: 12, y: 4)
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .background {
            LinearGradient(stops: [.init(color: palette.surface.opacity(0), location: 0), .init(color: palette.surface, location: 0.45)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
        }
    }

    // MARK: Actions

    private func send() {
        let question = session.draft
        guard !session.asking, !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        session.draft = ""
        ask(question)
    }

    private func ask(_ question: String) {
        Haptics.tap("light")
        session.ask(question, chapterIndex: chapter, place: place)
    }

    /// The reader's place, with what the page shows as the question goes.
    private func place() async -> BookChatPlace {
        let asked = chapter
        let page = await controller.currentVisiblePage()
        // Turned to another chapter meanwhile: that isn't the page asked about.
        guard controller.articleID == record.id, let saved = controller.currentPlace, saved.chapterIndex == asked else {
            return BookChatPlace(chapterIndex: asked)
        }
        // The page didn't say: its saved place, without the text on it.
        return page ?? BookChatPlace(chapterIndex: asked, sentenceN: saved.n, ratio: saved.ratio, bookRatio: controller.bookRatio)
    }

    private func open(_ chapter: BookChapterEntry) {
        focused = false
        navigate(.chapter(chapter.id))
    }
}

// MARK: - Turns

private struct Question: View {
    let text: String
    @Environment(\.palette) private var palette

    var body: some View {
        Text(text)
            .font(.callout)
            .padding(.horizontal, 15)
            .padding(.vertical, 9)
            .background(palette.secondaryFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contextMenu { CopyButton(text: text) }
            .padding(.leading, 48)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityLabel("You asked: \(text)")
    }
}

private struct Answer: View {
    let text: String
    let manifest: BookManifest
    let through: Int?
    let open: (BookChapterEntry) -> Void

    var body: some View {
        let segments = BookChatCitations.segments(text, manifest: manifest, through: through)
        let cited = BookChatText.cited(segments, manifest)
        VStack(alignment: .leading, spacing: 6) {
            Prose(segments: segments).contextMenu { CopyButton(text: text) }
            if !cited.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(cited) { chapter in
                            Button { open(chapter) } label: {
                                Text("\(chapter.index + 1)  \(chapter.title)").lineLimit(1).frame(maxWidth: 190)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .buttonStyle(ChipStyle(accent: true))
                            .accessibilityLabel("Open chapter \(chapter.index + 1), \(chapter.title)")
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            }
        }
    }
}

/// The answer as it comes. Only this redraws with each few words.
private struct ArrivingAnswer: View {
    let session: BookChatSession
    let manifest: BookManifest
    let grew: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        let text = BookChatCitations.settled(session.answer)
        Group {
            if text.isEmpty {
                Image(systemName: "sparkle")
                    .foregroundStyle(palette.accent)
                    .symbolEffect(.pulse, options: .repeating)
                    .frame(minHeight: 24)
                    .accessibilityLabel("Thinking")
            } else {
                Prose(segments: BookChatCitations.segments(text, manifest: manifest, through: session.reach))
            }
        }
        .onChange(of: session.answer) { grew() }
    }
}

private struct Prose: View {
    let segments: [BookChatCitations.Segment]
    @Environment(\.palette) private var palette

    var body: some View {
        Text(BookChatText.attributed(segments, accent: palette.accent))
            .font(.serif(17))
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CopyButton: View {
    let text: String

    var body: some View {
        Button { UIPasteboard.general.string = text } label: { Label("Copy", systemImage: "doc.on.doc") }
    }
}

/// An answer's words with its citations as links in the line.
enum BookChatText {
    static func attributed(_ segments: [BookChatCitations.Segment], accent: Color) -> AttributedString {
        var result = AttributedString()
        var afterCitation = false
        for segment in segments {
            switch segment {
            case .text(let text):
                result += prose(text)
                afterCitation = false
            case .citation(let number, _, _):
                if afterCitation { result += AttributedString(" ") }
                var link = AttributedString("Ch.\u{00a0}\(number)")
                link.link = URL(string: "spine-chapter://\(number)")
                link.foregroundColor = accent
                link.font = .footnote.weight(.semibold)
                result += link
                afterCitation = true
            }
        }
        return result
    }

    /// Emphasis as ChatGPT marks it, in Newsreader's own italic and bold.
    /// A link it wrote goes nowhere: only citations lead anywhere.
    private static func prose(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var result = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for run in result.runs {
            let intent = run.inlinePresentationIntent ?? []
            result[run.range].link = nil
            if intent.contains(.stronglyEmphasized) { result[run.range].font = .serif(17, weight: .semibold) }
            else if intent.contains(.emphasized) { result[run.range].font = .serifItalic(17) }
        }
        return result
    }

    static func chapter(_ url: URL) -> Int? {
        url.scheme == "spine-chapter" ? url.host().flatMap(Int.init) : nil
    }

    static func cited(_ segments: [BookChatCitations.Segment], _ manifest: BookManifest) -> [BookChapterEntry] {
        var seen = Set<Int>()
        return segments.compactMap { segment in
            guard case .citation(let number, _, _) = segment, seen.insert(number).inserted else { return nil }
            return manifest.chapters[number - 1]
        }
    }
}

// MARK: - Chips

private struct ChipStyle: ButtonStyle {
    var accent = false
    @Environment(\.palette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(accent ? .caption.weight(.semibold) : .footnote.weight(.medium))
            .foregroundStyle(accent ? palette.accent : palette.ink)
            .padding(.horizontal, accent ? 11 : 14)
            .frame(minHeight: accent ? 30 : 36)
            .background(accent ? palette.accent.opacity(palette.isDark ? 0.14 : 0.08) : palette.raised, in: Capsule())
            .overlay(Capsule().strokeBorder(accent ? palette.accent.opacity(0.16) : palette.line, lineWidth: 0.75))
            .padding(.vertical, accent ? 7 : 4)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

/// Chips in a centred row that carries on below when it runs out of width.
private struct WrappingRow: Layout {
    var spacing: CGFloat

    private func rows(_ subviews: Subviews, width: CGFloat) -> [[(view: LayoutSubview, size: CGSize)]] {
        var rows: [[(view: LayoutSubview, size: CGSize)]] = [[]]
        var used: CGFloat = 0
        for view in subviews {
            var size = view.sizeThatFits(.unspecified)
            if size.width > width { size = view.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            if !rows[rows.count - 1].isEmpty, used + spacing + size.width > width {
                rows.append([])
                used = 0
            }
            used += size.width + (rows[rows.count - 1].isEmpty ? 0 : spacing)
            rows[rows.count - 1].append((view, size))
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = rows(subviews, width: width)
        let widest = rows.map { $0.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(max(0, $0.count - 1)) }.max() ?? 0
        return CGSize(width: proposal.width ?? widest, height: rows.reduce(0) { $0 + ($1.map(\.size.height).max() ?? 0) })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            let width = row.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(max(0, row.count - 1))
            var x = bounds.midX - width / 2
            for item in row {
                item.view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += row.map(\.size.height).max() ?? 0
        }
    }
}
