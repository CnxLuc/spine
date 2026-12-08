import SwiftUI

/// The reading notes: where ChatGPT is with this article, the plan it runs
/// on, and the reading ideas you can turn on and off.
struct NotesSheet: View {
    let ai: AIStatus
    let lens: Lens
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
                if account.signedIn {
                    plan
                }
                if ai.state == "ready" {
                    // Reading again uses the plan, so it's offered, not pressed on the reader.
                    Button { onRead(true) } label: {
                        Label("Ask ChatGPT to read again", systemImage: "arrow.clockwise")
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
            .padding(.horizontal, 22)
            .padding(.top, 28)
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
        case "error" where ai.code == "chatgpt-plan" || ai.code == "too-long":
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
        case "ready":
            EmptyView()
        default:
            if account.signedIn { button("Read with ChatGPT", primary: true) { onRead(false) } }
        }
    }

    private var plan: some View {
        VStack(alignment: .leading, spacing: 12) {
            // OpenAI asks apps to say when they use a ChatGPT plan, and where to manage it.
            HStack(spacing: 8) {
                Image("ChatGPTLogo").resizable().frame(width: 16, height: 16).foregroundStyle(palette.ink)
                Text("Using ChatGPT plan")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.ink)
                Spacer()
                Link("Manage usage", destination: ChatGPTAccount.manageUsage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.accent)
            }
            if account.models.count > 1 {
                HStack {
                    Text("Model")
                        .font(.subheadline)
                        .foregroundStyle(palette.ink2)
                    Spacer()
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
        .padding(16)
        .background(palette.chip, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var headline: String {
        switch ai.state {
        case "reading": "ChatGPT is reading"
        case "bridging": "Writing bridges"
        case "ready": ai.cached ? "Notes saved from before" : "Notes ready"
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
        case "ready":
            let when = ai.at.map { $0.formatted(.dateTime.day().month(.wide)) }
            // Notes can also come from the browser extension, written by Claude.
            if let model = ai.model, model.hasPrefix("claude") {
                return when.map { "Read by \(Self.claudeName(model)) on \($0)" } ?? "Read by \(Self.claudeName(model))"
            }
            return when.map { "Read on \($0)" } ?? "Read by ChatGPT"

        case "error":
            return ai.message ?? "Something went wrong."
        case "no-key" where account.lapsed:
            return "ChatGPT signed Spine out. Sign in again to keep reading on your ChatGPT plan."
        case "no-key":
            return "Spine picks out the sentences that carry the piece, folds the rest and writes a note for each section, on your ChatGPT plan. It sends OpenAI’s ChatGPT the text of the articles you open, and nothing else."
        case "consent":
            return "When you open an article, Spine sends its text to OpenAI’s ChatGPT so it can pick the key sentences and write the notes. It runs on your ChatGPT plan and counts toward its usage limits. Spine sends nothing else."
        case "short":
            return "At \(ai.words) words, Spine didn’t ask ChatGPT to read it. Reading it uses a little of your ChatGPT plan."
        case "paused":
            return "Spine waits for you before asking ChatGPT to read. It uses your ChatGPT plan."
        default:
            return "ChatGPT hasn’t read this piece yet."
        }
    }

    /// claude-opus-5-5 as Claude Opus 5.5.
    private static func claudeName(_ id: String) -> String {
        var parts = id.split(separator: "-").map(String.init)
        guard parts.count >= 3 else { return id }
        parts.removeFirst()
        let family = parts.removeFirst().capitalized
        return "Claude \(family) \(parts.joined(separator: "."))"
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
