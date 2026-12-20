import SwiftUI

/// The reading notes: where ChatGPT is with this article, the plan it runs
/// on, and the reading ideas you can turn on and off.
struct NotesSheet: View {
    let ai: AIStatus
    let lens: Lens
    /// Why Spine has no article to show, when finding it failed.
    var failure: ArticleRecord.Failure?
    /// True when rendered inside the unfolded Companion Split pane beside the text.
    var embedded = false
    var bookController: ReaderController? = nil
    let onSignIn: () -> Void
    let onRead: (_ force: Bool) -> Void
    /// The reader agreed to send articles to ChatGPT.
    let onConsent: () -> Void
    let onStop: () -> Void
    let onToggleAll: () -> Void

    @Environment(ReaderSettings.self) private var settings
    @Environment(ChatGPTAccount.self) private var account
    @Environment(\.palette) private var palette

    var body: some View {
        @Bindable var settings = settings
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                state
                if let bookController, let id = bookController.articleID {
                    BookMapControls(bookID: id, controller: bookController)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Reading ideas").kicker().padding(.bottom, 8)
                    IdeaToggle(title: "Accent the key sentences", detail: "While you skim, they turn the accent colour", isOn: $settings.emphasis)
                    Divider().overlay(palette.line.opacity(0.6))
                    IdeaToggle(title: "Bridges in folded text", detail: "A line in the author’s voice inside each pill", isOn: $settings.bridges)
                    Divider().overlay(palette.line.opacity(0.6))
                    IdeaToggle(title: "Group lists other ways", detail: "A choice above lists that could be grouped differently", isOn: $settings.regroup)
                    Divider().overlay(palette.line.opacity(0.6))
                    IdeaToggle(title: "Lists as cards", detail: "Chunky lists become cards you slide through", isOn: $settings.cards)
                }
                // Spine isn't using a plan OpenAI turned down.
                if account.signedIn, !account.planRefused {
                    plan
                }
                // Reading again uses the plan, so it's offered, not pressed on
                // the reader, and only to a reader whose plan can read.
                if ai.state == "ready", account.signedIn, !account.planRefused {
                    Button { onRead(true) } label: {
                        Label(cameWithSpine ? "Ask ChatGPT to read it" : "Ask ChatGPT to read again", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(palette.ink2)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(PressStyle())
                }
                if lens == .supercut || lens == .outline {
                    Button(action: onToggleAll) {
                        Label(lens == .supercut ? "Open or fold every pill" : "Open or fold every section", systemImage: "arrow.up.and.down.text.horizontal")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(palette.ink)
                            .multilineTextAlignment(.center)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 46)
                            .background(palette.chip, in: Capsule())
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(.leading, 22)
            .padding(.trailing, embedded ? 26 : 22)
            .padding(.top, embedded ? 18 : 28)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder
    private var state: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(palette.accent.opacity(0.13))
                    Image(systemName: "sparkles")
                        .font(.headline)
                        .foregroundStyle(palette.accent)
                        .symbolEffect(.pulse, options: .repeating, isActive: ai.working)
                        // Grows only as far as still fits its 40-point tile.
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
                .frame(width: 40, height: 40)
                // A picture only: VoiceOver read it as “Sparkle”.
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(headline)
                        .font(.serif(21, weight: .semibold, relativeTo: .title3))
                        .foregroundStyle(palette.ink)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            actions
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch ai.state {
        case "reading", "bridging":
            button("Stop", primary: false, action: onStop)
        case "no-key":
            ContinueWithChatGPT(busy: account.signingIn, action: onSignIn)
        case "error" where ai.code == "chatgpt-signin":
            ContinueWithChatGPT(busy: account.signingIn, action: onSignIn)
        case "error" where ai.code == "limit":
            Link(destination: ChatGPTAccount.manageUsage) { label("Manage usage", primary: true) }
        case "error" where ai.code == "chatgpt-plan" || ai.code == "too-long", _ where refusedPlan:
            // Trying again can't help: the message says what can.
            EmptyView()
        case "error":
            button("Try again", primary: true) { onRead(false) }
        case "consent":
            button("Read with ChatGPT", primary: true, action: onConsent)
        case "paused":
            button("Read with ChatGPT", primary: true) { onRead(false) }
        case "short":
            button("Read it anyway", primary: true) { onRead(true) }
        default:
            // Ready, or no article here to read.
            EmptyView()
        }
    }

    private var plan: some View {
        VStack(alignment: .leading, spacing: 12) {
            // OpenAI asks apps to say when they use a ChatGPT plan, and where to manage it.
            AdaptiveStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(decorative: "ChatGPTLogo").resizable().frame(width: 16, height: 16).foregroundStyle(palette.ink)
                    Text("Using ChatGPT plan")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.ink)
                }
                // Not when stacked: two rows that stretch would share the
                // card's height evenly, and cut the taller one short.
                Spacer().separatorInLine()
                Link("Manage usage", destination: ChatGPTAccount.manageUsage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.accent)
            }
            if account.models.count > 1 {
                AdaptiveStack {
                    Text("Model")
                        .font(.subheadline)
                        .foregroundStyle(palette.ink2)
                    Spacer().separatorInLine()
                    Menu {
                        ForEach(account.models) { model in
                            Button {
                                account.chosenModel = model.slug
                            } label: {
                                if model.name == account.modelName { Label(model.name, systemImage: "checkmark") } else { Text(model.name) }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(account.modelName ?? "Default")
                            Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.ink)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(palette.chip, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// The sample's notes came with Spine: Claude wrote them through the
    /// browser extension. Spine for iPhone reads only with ChatGPT, so no
    /// other notes on the phone name a Claude model.
    private var cameWithSpine: Bool { ai.model?.hasPrefix("claude") == true }

    /// The notes would offer reading, but OpenAI turned this account's plan
    /// down and Spine sends nothing on it: they say what the plan card says.
    private var refusedPlan: Bool { account.planRefused && ["consent", "paused", "short"].contains(ai.state) }

    private var headline: String {
        switch ai.state {
        case "reading": "ChatGPT is reading"
        case "bridging": "Writing bridges"
        case "ready" where cameWithSpine: "Notes that come with Spine"
        case "ready": ai.cached ? "Notes saved from before" : "Notes ready"
        case "error" where ai.code == "limit": "Usage limit reached"
        case "error" where ai.code == "chatgpt-plan", _ where refusedPlan: "Spine needs ChatGPT Plus or Pro"
        case "error": "ChatGPT couldn’t read this"
        case "no-key": account.lapsed ? "Sign in to ChatGPT again" : "Let ChatGPT read with you"
        case "consent": "Read this with ChatGPT?"
        case "short": "A short piece"
        case "paused": "Not read yet"
        default: "Reading notes"
        }
    }

    private var detail: String {
        switch ai.state {
        case "reading", "bridging":
            return "Key sentences light up as they’re chosen. You can keep reading."
        case "ready" where cameWithSpine:
            return "This essay comes with its notes, so reading it sends nothing to ChatGPT."
        case "ready":
            let when = ai.at.map { $0.formatted(.dateTime.day().month(.wide)) }
            return when.map { "Read by ChatGPT on \($0)" } ?? "Read by ChatGPT"
        case "error" where ai.code == "chatgpt-plan", _ where refusedPlan:
            return ReadError.planAdvice
        case "error":
            return ai.message ?? "Something went wrong."
        case "no-key" where account.lapsed:
            return "ChatGPT signed Spine out. Sign in again to keep reading on your ChatGPT plan."
        case "no-key":
            return "Spine picks out the sentences that carry the piece, folds the rest and writes a note for each section, on your ChatGPT Plus or Pro plan. ChatGPT Free can’t be used. Spine sends OpenAI’s ChatGPT the text of the articles you open, and nothing else."
        case "consent":
            if bookController != nil { return "Allow ChatGPT to read the text of this chapter and write its notes on your plan." }
            return "When you open an article, Spine sends its text to OpenAI’s ChatGPT so it can pick the key sentences and write the notes. It runs on your ChatGPT plan and counts toward its usage limits. Spine sends nothing else."
        case "short":
            return "At \(ai.words) words, Spine didn’t ask ChatGPT to read it. Reading it uses a little of your ChatGPT plan."
        case "paused":
            if bookController != nil { return "Reading sends this chapter to ChatGPT on your plan. You can read the book without sending it." }
            return "Spine waits for you before asking ChatGPT to read. It uses your ChatGPT plan."
        default:
            // Before the reader opens an article, or where Spine found none.
            return Self.nothingToRead(failure)
        }
    }

    /// Why ChatGPT has nothing to read, as the page itself says it.
    static func nothingToRead(_ failure: ArticleRecord.Failure?) -> String {
        switch failure {
        case .temporary, .unreadable: "Spine couldn’t open this page, so there’s nothing for ChatGPT to read."
        case .signIn: "Sign in to this site first, then ChatGPT can read the full article."
        case .noArticle: "There’s no article here for ChatGPT to read."
        case nil: "There’s no article here for ChatGPT to read yet."
        }
    }

    private func button(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { label(title, primary: primary) }
            .buttonStyle(PressStyle())
    }

    private func label(_ title: String, primary: Bool) -> some View {
        Text(title)
            .font(.callout.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 48)
            .foregroundStyle(primary ? palette.bg : palette.ink)
            .background(primary ? palette.ink : palette.chip2, in: Capsule())
    }
}

private struct IdeaToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout)
                    .foregroundStyle(palette.ink)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(palette.ink3)
            }
        }
        .tint(palette.accent)
        .padding(.vertical, 8)
    }
}
