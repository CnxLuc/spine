import SwiftUI

/// A conversation with the open book or article: the reader's questions in
/// quiet cards, the answers set like the page, each citation and quoted
/// passage a way back into the text.
struct BookChatView: View {
    let record: ArticleRecord
    let controller: ReaderController
    /// The book's chapters. Nil for an article.
    let manifest: BookManifest?
    let navigate: (BookDestination) -> Void
    /// Goes to a sentence of an article, which has no chapters to navigate.
    let jump: (Int) -> Void
    /// Signing in from here isn't over: OpenAI's notice may still be to come.
    let signingIn: Bool
    let onSignIn: () -> Void
    let onConsent: () -> Void
    let onSettings: () -> Void
    /// The room under the composer, inside the safe area.
    var foot: CGFloat = 10

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(ChatGPTAccount.self) private var account
    @Environment(ReadingSpeedStore.self) private var speeds
    @Environment(\.palette) private var palette
    @AppStorage("consent", store: AppGroup.defaults) private var consent = false
    /// Whoever agreed to ChatGPT before there were chats agreed to send what
    /// they open, not questions and marks: the chat asks them once.
    @AppStorage("bookChatConsent", store: AppGroup.defaults) private var chatConsent = false
    @FocusState private var focused: Bool
    @State private var confirmingClear = false
    /// The newest words stay in view until the reader scrolls away from them.
    @State private var following = true
    /// Far enough up a long chat to want a way back down.
    @State private var away = false

    private static let end = "end"

    private var session: BookChatSession { .of(record.id) }
    private var canAsk: Bool { account.signedIn && !account.planRefused && consent && chatConsent }
    private var chapter: Int { controller.currentChapterIndex }
    private var isBook: Bool { manifest != nil }
    private var isFiction: Bool { isBook && controller.bookMode == .fiction }

    var body: some View {
        VStack(spacing: 0) {
            if canAsk, isFiction || !session.messages.isEmpty { strip }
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
            if let manifest, let number = BookChatText.chapter(url), manifest.chapters.indices.contains(number - 1) {
                open(manifest.chapters[number - 1])
            }
            return .handled
        })
        // Words just picked out on the page: ready to type, with the one-tap
        // questions in reach over the keyboard. Whoever has yet to sign in or
        // agree gets there as soon as they have.
        .task(id: "\(session.attachedPassage?.id.uuidString ?? "")|\(canAsk && !signingIn)") {
            guard canAsk, !signingIn, session.justAttached else { return }
            // Asked for while the sheet is still rising, the keyboard jolts it.
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            guard session.justAttached else { return }
            session.justAttached = false
            focused = true
        }
    }

    // MARK: Strip

    /// One low line under the panel's tabs, there only when it has something
    /// to say: how much of a novel answers may give away, and a fresh start.
    private var strip: some View {
        HStack(spacing: 8) {
            if isFiction {
                scope
            } else {
                Text(isBook ? whereabouts : record.title)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.ink2)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if !session.messages.isEmpty {
                Button { confirmingClear = true } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.ink2)
                        .frame(width: 44, height: 40)
                        .contentShape(Rectangle().inset(by: -4))
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("New chat")
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .confirmationDialog("Clear this chat?", isPresented: $confirmingClear, titleVisibility: .visible) {
                    Button("Clear chat", role: .destructive) {
                        withAnimation(.easeOut(duration: 0.2)) { session.clear() }
                    }
                }
            }
        }
        .padding(.leading, 22)
        .padding(.trailing, 11)
        .frame(minHeight: 40)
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
                .contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(PressStyle())
        .padding(.leading, -2)
        .accessibilityLabel(session.wholeBook ? "Whole book, may contain spoilers" : "Spoiler-free, through chapter \(chapter + 1)")
        .accessibilityHint(session.wholeBook ? "Makes answers spoiler-free" : "Allows spoilers")
    }

    // MARK: Before the first question

    private func centred<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView { content().padding(24).frame(maxWidth: .infinity) }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { if canAsk { dock() } }
    }

    private var opening: some View {
        VStack(spacing: 8) {
            if isBook {
                BookCover(record: record, width: 42).padding(.bottom, 8)
            } else {
                Text(record.source).kicker().lineLimit(1)
            }
            Text(record.title)
                .font(.serif(isBook ? 20 : 22, weight: .semibold, relativeTo: .title3))
                .multilineTextAlignment(.center)
            if !whereabouts.isEmpty {
                Text(whereabouts)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.ink2)
            }
            // With a passage in hand, its own questions are over the composer.
            if session.attachedPassage == nil {
                WrappingRow(spacing: 8) {
                    ForEach(starters) { starter in
                        Button(starter.title) { ask(starter.question) }
                            .buttonStyle(ChipStyle())
                            .accessibilityHint(starter.question)
                    }
                }
                .padding(.top, 14)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: 420)
        .animation(.easeOut(duration: 0.2), value: session.attachedPassage == nil)
    }

    private var starters: [BookChatStarter] {
        guard let manifest else { return BookChatStarters.articleStarters(title: record.title) }
        return BookChatStarters.starters(manifest, mode: controller.bookMode, chapterIndex: chapter)
    }

    private var whereabouts: String {
        guard let manifest else {
            return record.isPreview ? "Preview only" : record.readingTime(at: speeds.effectiveWPM(for: record.url)) ?? ""
        }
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
            if let passage = session.attachedPassage {
                PassageCard(passage: passage, isBook: isBook) { detach() }.padding(.bottom, 14)
            }
            Text(isBook ? "Ask this book" : "Ask this article").font(.serif(24, weight: .semibold, relativeTo: .title2))
            Text(account.planRefused ? "Needs ChatGPT Plus or Pro."
                 : "Sends ChatGPT your questions, marks and passages from the \(isBook ? "book" : "article").")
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
        .frame(maxWidth: 340)
    }

    // MARK: The conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(session.messages) { message in
                        if message.role == .user {
                            Question(message: message, isBook: isBook, open: way(to: message.passage))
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
                    // At the largest text it fills the screen: over the
                    // foot, it would cover the chat.
                    if !canAsk, typeSize.isAccessibilitySize { access.frame(maxWidth: .infinity).padding(.vertical, 24) }
                    Color.clear.frame(height: 1).id(Self.end)
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollDismissesKeyboard(.interactively)
            .overlay(alignment: .top) {
                // Turns fade out under the strip rather than being cut.
                LinearGradient(colors: [palette.surface, palette.surface.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 14)
                    .allowsHitTesting(false)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if canAsk {
                    dock {
                        following = true
                        withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(Self.end, anchor: .bottom) }
                    }
                } else if !typeSize.isAccessibilitySize {
                    access.padding(24).frame(maxWidth: .infinity).background(palette.surface)
                }
            }
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting {
                    following = false
                } else if phase == .idle, !following {
                    let shown = context.geometry
                    following = shown.visibleRect.maxY >= shown.contentSize.height - 60
                }
            }
            .onScrollGeometryChange(for: Bool.self) {
                $0.contentSize.height + $0.contentInsets.bottom - $0.contentOffset.y - $0.containerSize.height > 160
            } action: { _, far in
                withAnimation(.spring(duration: 0.28, bounce: 0.15)) { away = far }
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

    // MARK: Dock

    /// Everything at the foot, over the keyboard: the passage in hand with its
    /// one-tap questions, and the composer.
    private func dock(toEnd: (() -> Void)? = nil) -> some View {
        VStack(spacing: 10) {
            if let passage = session.attachedPassage {
                VStack(spacing: 8) {
                    quickAsks
                    PassageCard(passage: passage, isBook: isBook) { detach() }.padding(.horizontal, 16)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            composer.padding(.horizontal, 16)
        }
        .padding(.top, 14)
        .padding(.bottom, foot)
        .animation(.spring(duration: 0.3, bounce: 0.1), value: session.attachedPassage?.id)
        // It shares the screen with the keyboard, so it grows only so far.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .background {
            VStack(spacing: 0) {
                LinearGradient(colors: [palette.surface.opacity(0), palette.surface], startPoint: .top, endPoint: .bottom).frame(height: 24)
                palette.surface
            }
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            if let toEnd, away {
                Button(action: toEnd) {
                    Image(systemName: "arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.ink)
                        .frame(width: 38, height: 38)
                        .glassEffect(.regular.tint(palette.raised.opacity(0.6)).interactive(), in: .circle)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Scroll to the latest")
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .offset(y: -40)
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
    }

    private var quickAsks: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(BookChatStarters.passageStarters(isBook: isBook, mode: controller.bookMode)) { starter in
                    Button(starter.title) {
                        // The answer needs the room more than the keyboard does.
                        focused = false
                        ask(starter.question)
                    }
                    .buttonStyle(ChipStyle())
                    .accessibilityHint(starter.question)
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollClipDisabled()
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .disabled(session.asking)
        .opacity(session.asking ? 0.5 : 1)
    }

    private var composer: some View {
        @Bindable var session = session
        let ready = !session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let lit = ready || session.asking
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        return HStack(alignment: .bottom, spacing: 0) {
            TextField(placeholder, text: $session.draft, axis: .vertical)
                .lineLimit(1...5)
                .font(.callout)
                .focused($focused)
                .padding(.leading, 18)
                .padding(.vertical, 14)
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
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(lit ? palette.bg : palette.disabledLabel)
                    .frame(width: 34, height: 34)
                    .background(lit ? palette.ink : palette.disabledFill, in: Circle())
                    .scaleEffect(lit ? 1 : 0.92)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .disabled(!lit)
            .accessibilityLabel(session.asking ? "Stop" : "Send")
            .padding([.bottom, .trailing], 2)
            .animation(.spring(duration: 0.28, bounce: 0.35), value: lit)
            .animation(.spring(duration: 0.28, bounce: 0.2), value: session.asking)
        }
        .frame(minHeight: 48)
        .background {
            // The field takes taps only on its line of text; this takes them
            // anywhere in the capsule.
            shape.fill(palette.raised).onTapGesture { focused = true }
        }
        .overlay {
            shape.strokeBorder(focused ? palette.accent.opacity(0.45) : palette.line, lineWidth: focused ? 1 : 0.75).allowsHitTesting(false)
        }
        .shadow(color: palette.softShadow, radius: 12, y: 4)
        .animation(.easeOut(duration: 0.18), value: focused)
    }

    private var placeholder: String {
        if session.attachedPassage != nil { return "Ask about this passage…" }
        return isBook ? "Ask the book…" : "Ask this article…"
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
        session.ask(question, chapterIndex: chapter, passage: session.attachedPassage, place: place)
    }

    private func detach() {
        Haptics.selection()
        session.clearAttachment()
    }

    /// The reader's place, with what the page shows as the question goes.
    private func place() async -> BookChatPlace {
        let asked = chapter
        let page = await controller.currentVisiblePage()
        guard isBook else {
            guard controller.articleID == record.id else { return BookChatPlace(chapterIndex: 0) }
            return page ?? BookChatPlace(chapterIndex: 0, ratio: record.progress, bookRatio: record.progress)
        }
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

    /// Back to the words a question was about, if the text still has them.
    private func way(to passage: ChatPassage?) -> (() -> Void)? {
        guard let passage else { return nil }
        if let manifest {
            guard let id = passage.chapterId, manifest.chapters.contains(where: { $0.id == id }) else { return nil }
            return { focused = false; navigate(.chapter(id, sentence: passage.firstSentence)) }
        }
        guard let n = passage.firstSentence else { return nil }
        return { focused = false; jump(n) }
    }
}

// MARK: - Passages

private extension ChatPassage {
    /// Its words on as few lines as they take.
    var excerpt: String { quote.split(whereSeparator: \.isNewline).joined(separator: " ") }
    /// Enough of them for VoiceOver to say which passage it is.
    var spoken: String { BookChatContextBuilder.shorten(excerpt, 600) }
}

private extension View {
    /// The accent bar down the side of words taken from the page.
    func quoted(_ accent: Color) -> some View {
        padding(.leading, 14).overlay(alignment: .leading) { Capsule().fill(accent).frame(width: 3).accessibilityHidden(true) }
    }
}

/// The passage the next question is about, held over the composer.
private struct PassageCard: View {
    let passage: ChatPassage
    let isBook: Bool
    let detach: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var type

    private var chapter: Int? { isBook ? passage.chapterIndex.map { $0 + 1 } : nil }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 5) {
            Text((chapter.map { "Ch. \($0) · " } ?? "") + "Selected passage" + (passage.truncated ? " · Shortened" : ""))
                .font(.caption2.weight(.semibold))
                .tracking(0.9)
                .textCase(.uppercase)
                .foregroundStyle(palette.ink2)
                .lineLimit(passage.truncated ? 2 : 1)
                .padding(.trailing, 30)
            Text(passage.excerpt)
                .font(.serif(15, relativeTo: .subheadline))
                .lineSpacing(2)
                .foregroundStyle(palette.ink)
                .lineLimit(type.isAccessibilitySize ? 2 : 3)
                .padding(.trailing, 30)
            if let note = passage.note, !note.isEmpty {
                Text(note)
                    .font(.serifItalic(14, relativeTo: .footnote))
                    .foregroundStyle(palette.ink2)
                    .lineLimit(1)
                    .padding(.trailing, 14)
            }
        }
        .multilineTextAlignment(.leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Selected passage" + (chapter.map { ", chapter \($0)" } ?? "")
                            + (passage.truncated ? ", shortened" : "") + ": \(passage.spoken)"
                            + (passage.note.map { ". Your note: \($0)" } ?? ""))
        .quoted(palette.accent)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 14)
        .padding(.vertical, 12)
        .background(palette.raised, in: shape)
        .overlay(shape.strokeBorder(palette.line.opacity(0.8), lineWidth: 0.75))
        .overlay(alignment: .topTrailing) {
            Button(action: detach) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(palette.ink2)
                    .frame(width: 24, height: 24)
                    .background(palette.chip2, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Remove passage")
        }
        .shadow(color: palette.softShadow, radius: 10, y: 3)
    }
}

// MARK: - Turns

private extension VerticalAlignment {
    private enum QuoteFoot: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }

    /// Where the quote ends and the question about it begins.
    static let quoteFoot = VerticalAlignment(QuoteFoot.self)
}

/// What the reader asked, under the words it was about.
private struct Question: View {
    let message: BookChatMessage
    let isBook: Bool
    /// Back to the passage in the text. Nil if there is no way there.
    let open: (() -> Void)?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let passage = message.passage {
                Button { open?() } label: { quote(passage) }
                    .buttonStyle(PressStyle())
                    .disabled(open == nil)
                    .accessibilityLabel("About: \(passage.spoken)")
                    .accessibilityHint(open == nil ? "" : "Goes to the passage")
                    .alignmentGuide(.quoteFoot) { $0[.bottom] }
            }
            Text(message.text)
                .font(.callout)
                .padding(.horizontal, 15)
                .padding(.vertical, message.passage == nil ? 9 : 11)
                .accessibilityLabel("You asked: \(message.text)")
        }
        // As wide as its longer half, no wider. The hairline between them is
        // laid over: in the stack, it would take all the width there is.
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: Alignment(horizontal: .center, vertical: .quoteFoot)) {
            if message.passage != nil {
                Rectangle().fill(palette.ink.opacity(0.08)).frame(height: 0.5).padding(.horizontal, 15).allowsHitTesting(false)
            }
        }
        .background(palette.secondaryFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contextMenu { CopyButton(text: message.text) }
        .padding(.leading, message.passage == nil ? 48 : 32)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func quote(_ passage: ChatPassage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(passage.excerpt)
                .font(.serif(15, relativeTo: .subheadline))
                .lineSpacing(2)
                .foregroundStyle(palette.ink2)
                .lineLimit(usually: 4)
            if open != nil {
                HStack(spacing: 4) {
                    Text(isBook ? passage.chapterIndex.map { "Ch. \($0 + 1)" } ?? "Jump to passage" : "Jump to passage")
                    Image(systemName: "chevron.right").imageScale(.small)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.accent)
            }
        }
        .multilineTextAlignment(.leading)
        .quoted(palette.accent)
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

private struct Answer: View {
    let text: String
    let manifest: BookManifest?
    let through: Int?
    let open: (BookChapterEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Prose(text: text, manifest: manifest, through: through).contextMenu { CopyButton(text: text) }
            if let manifest {
                let cited = BookChatText.cited(BookChatCitations.segments(text, manifest: manifest, through: through), manifest)
                if !cited.isEmpty { chapters(cited) }
            }
        }
    }

    private func chapters(_ cited: [BookChapterEntry]) -> some View {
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

/// The answer as it comes. Only this redraws with each few words.
private struct ArrivingAnswer: View {
    let session: BookChatSession
    let manifest: BookManifest?
    let grew: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        let text = BookChatCitations.settled(session.answer)
        // One over the other, so the words take the sparkle's place rather
        // than pushing it away.
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "sparkle")
                        .foregroundStyle(palette.accent)
                        .symbolEffect(.pulse, options: .repeating)
                    Text(session.messages.last?.quote == nil ? "Thinking…" : "Reading passage…")
                        .font(.footnote)
                        .foregroundStyle(palette.ink2)
                }
                .frame(minHeight: 24)
                .accessibilityElement(children: .combine)
                .transition(.opacity)
            } else {
                Prose(text: text, manifest: manifest, through: session.reach).transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.25), value: text.isEmpty)
        .onChange(of: session.answer) { grew() }
    }
}

/// An answer set like the page, a paragraph at a time.
private struct Prose: View {
    let text: String
    let manifest: BookManifest?
    let through: Int?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(BookChatText.paragraphs(text).enumerated()), id: \.offset) { _, paragraph in
                Text(BookChatText.attributed(segments(paragraph), accent: palette.accent))
                    .font(.serif(17))
                    .lineSpacing(4.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func segments(_ paragraph: String) -> [BookChatCitations.Segment] {
        guard let manifest else { return [.text(paragraph)] }
        return BookChatCitations.segments(paragraph, manifest: manifest, through: through)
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
    /// An answer's paragraphs, which a blank line sets apart.
    static func paragraphs(_ text: String) -> [String] {
        text.split(separator: /\n[ \t]*\n\s*/).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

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
