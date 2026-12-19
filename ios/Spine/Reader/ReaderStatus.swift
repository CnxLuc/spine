import SwiftUI

/// What ChatGPT is doing with this article, just above the lenses: a quiet
/// line while it reads, a card when it needs the reader.
struct ReaderStatus: View {
    let ai: AIStatus
    let signingIn: Bool
    var isBook = false
    /// The reader said not now once: ask with a quiet line, not the card.
    var quiet = false
    /// ChatGPT signed Spine out: ask the reader to sign in again.
    var lapsed = false
    /// Max width for status cards so they stay clear of the hinge on Duo.
    var maxWidth: CGFloat = 440
    let onSignIn: () -> Void
    let onRead: (_ force: Bool) -> Void
    /// The reader agreed to send articles to ChatGPT.
    let onConsent: () -> Void
    let onLater: () -> Void

    @Environment(\.palette) private var palette
    @Environment(\.coveredBySheet) private var coveredBySheet
    @Environment(ChatGPTAccount.self) private var account
    @State private var readyShown = false
    /// The card the reader put away. A test can start with one put away.
    @State var dismissedFor: String?
    @State private var quietShown = true

    var body: some View {
        Group {
            switch ai.state {
            case "reading":
                line {
                    Spark(animating: true)
                    Text((ai.progress ?? 0) > 0.86 ? "Writing section notes" : "ChatGPT is reading")
                    ProgressMeter(progress: max(0.04, ai.progress ?? 0))
                }
            case "bridging":
                line {
                    Spark(animating: true)
                    Text("Writing bridges for the folds")
                    ProgressMeter(progress: 0.9 + 0.1 * (ai.progress ?? 0))
                }
            case "ready" where readyShown:
                line {
                    Spark(animating: false)
                    Text(ai.supercut.map { "Ready · the supercut takes \($0) min" } ?? "Ready")
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            case "error" where ai.code == "limit" && dismissedFor != "limit":
                // OpenAI's usage-limit card: ChatGPT named, Manage usage first.
                card {
                    HStack(spacing: 8) {
                        Image(decorative: "ChatGPTLogo").resizable().frame(width: 18, height: 18).foregroundStyle(palette.ink)
                        Text("Usage limit reached")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(palette.ink)
                    }
                    Text(ai.message ?? ReadError.usageLimit.message)
                        .font(.subheadline)
                        .foregroundStyle(palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Link(destination: ChatGPTAccount.manageUsage) { pill("Manage usage", primary: true) }
                        Button {
                            withAnimation(.spring(duration: 0.35)) { dismissedFor = "limit" }
                        } label: { pill("OK", primary: false) }
                            .buttonStyle(PressStyle())
                    }
                }
            case "error" where ai.code == "chatgpt-plan" && dismissedFor != "chatgpt-plan",
                 _ where refusedPlan && dismissedFor != "chatgpt-plan":
                // OpenAI: explain the restriction. Spine won't ask again until
                // the next sign-in, so once put away it's only a quiet line.
                if !account.refusalSeen {
                    card {
                        HStack(spacing: 8) {
                            Image(decorative: "ChatGPTLogo").resizable().frame(width: 18, height: 18).foregroundStyle(palette.ink)
                            Text("Spine needs ChatGPT Plus or Pro")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(palette.ink)
                        }
                        Text(ReadError.planAdvice)
                            .font(.subheadline)
                            .foregroundStyle(palette.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            withAnimation(.spring(duration: 0.35)) { dismissedFor = "chatgpt-plan" }
                            account.sawRefusal()
                        } label: { pill("OK", primary: false) }
                            .buttonStyle(PressStyle())
                    }
                } else if quietShown {
                    line {
                        Spark(animating: false)
                        Text("Spine needs ChatGPT Plus or Pro")
                    }
                    .task {
                        try? await Task.sleep(for: .seconds(8))
                        withAnimation(.easeOut(duration: 0.4)) { quietShown = false }
                    }
                }
            case "error" where ai.code == "chatgpt-plan", _ where refusedPlan:
                // Put away: nothing. The cases below would offer reading,
                // which OpenAI has already turned down.
                EmptyView()
            case "error" where ai.code != "limit" && ai.code != "chatgpt-plan":
                card {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundStyle(palette.accent)
                            .accessibilityHidden(true)
                        Text(ai.message ?? "ChatGPT couldn’t read this piece.")
                            .font(.subheadline)
                            .foregroundStyle(palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 10) {
                        switch ai.code {
                        case "chatgpt-signin":
                            ContinueWithChatGPT(busy: signingIn, action: onSignIn)
                        case "too-long":
                            // Trying again can't help: the message says what can.
                            EmptyView()
                        default:
                            Button { onRead(false) } label: { pill("Try again", primary: true) }
                                .buttonStyle(PressStyle())
                        }
                    }
                }
            case "no-key" where quiet && quietShown:
                line {
                    Spark(animating: false)
                    if lapsed {
                        Button("Sign in to ChatGPT again", action: onSignIn)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(palette.ink)
                    } else {
                        Text("Let ChatGPT read this")
                        Button("Sign in", action: onSignIn)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(palette.ink)
                    }
                }
                .task {
                    try? await Task.sleep(for: .seconds(8))
                    withAnimation(.easeOut(duration: 0.4)) { quietShown = false }
                }
            case "no-key" where !quiet && dismissedFor != "no-key":
                card {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.accent)
                            .accessibilityHidden(true)
                        Text(lapsed ? "Sign in to ChatGPT again" : "Let ChatGPT read this with you")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(palette.ink)
                    }
                    Text(lapsed
                        ? "ChatGPT signed Spine out. Sign in again to keep reading on your ChatGPT plan."
                        : "Spine picks out the sentences that carry the piece and folds the rest, on your ChatGPT Plus or Pro plan. ChatGPT Free can’t be used. Spine sends OpenAI’s ChatGPT the text of the articles you open, and nothing else.")
                        .font(.subheadline)
                        .foregroundStyle(palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    ContinueWithChatGPT(busy: signingIn, action: onSignIn)
                        .padding(.top, 2)
                    Button("Not now") {
                        withAnimation(.spring(duration: 0.35)) { dismissedFor = "no-key" }
                        onLater()
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.ink2)
                    .frame(maxWidth: .infinity)
                }
            case "consent" where dismissedFor != "consent":
                card {
                    Text("Read with ChatGPT?")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(palette.ink)
                    Text(isBook ? "Spine sends this chapter to OpenAI’s ChatGPT on your plan."
                         : "Spine sends the text of each article you open to OpenAI’s ChatGPT, on your ChatGPT plan.")
                        .font(.subheadline)
                        .foregroundStyle(palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button(action: onConsent) { pill("Read with ChatGPT", primary: true) }
                            .buttonStyle(PressStyle())
                        Button {
                            withAnimation(.spring(duration: 0.35)) { dismissedFor = "consent" }
                        } label: { pill("Not now", primary: false) }
                            .buttonStyle(PressStyle())
                    }
                }
            case "short" where dismissedFor != "short":
                line {
                    Text("A short piece")
                    Button("Read it anyway") { onRead(true) }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(palette.ink)
                }
            default:
                EmptyView()
            }
        }
        .onChange(of: ai) { old, new in
            guard new.state == "ready", !new.cached, old.state != "ready" else { return }
            withAnimation(.spring(duration: 0.4)) { readyShown = true }
            Task {
                try? await Task.sleep(for: .seconds(3.6))
                withAnimation(.easeOut(duration: 0.4)) { readyShown = false }
            }
        }
    }

    /// The line would offer reading, or trying again, but OpenAI turned this
    /// account's plan down and Spine sends nothing on it: it says what the
    /// reading notes say.
    private var refusedPlan: Bool {
        account.planRefused && (["consent", "short"].contains(ai.state) || ai.state == "error" && ai.code != "limit")
    }

    private func line<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) { content() }
            .hiddenUnderSheet(coveredBySheet)
            .font(.footnote.weight(.medium))
            .foregroundStyle(palette.ink2)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .glassEffect(.regular, in: .capsule)
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) { content() }
            .padding(18)
            .frame(maxWidth: maxWidth, alignment: .leading)
            .background(palette.raised, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(palette.line.opacity(0.8), lineWidth: 0.5))
            .shadow(color: palette.shadow, radius: 30, y: 14)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private func pill(_ title: String, primary: Bool) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(minHeight: 40)
            .foregroundStyle(primary ? palette.bg : palette.ink)
            .background(primary ? palette.ink : palette.chip2, in: Capsule())
    }
}

/// The spark that stands for ChatGPT's notes, twinkling while it reads. A
/// picture only: VoiceOver read it as “sparkle” before the line's words.
struct Spark: View {
    let animating: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        Image(systemName: "sparkle")
            .font(.caption.weight(.semibold))
            .foregroundStyle(palette.accent)
            .symbolEffect(.pulse, options: .repeating, isActive: animating)
            .accessibilityHidden(true)
    }
}

/// A hairline that fills as ChatGPT reads.
struct ProgressMeter: View {
    let progress: Double
    @Environment(\.palette) private var palette

    var body: some View {
        Capsule()
            .fill(palette.chip2)
            .frame(width: 56, height: 3)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(palette.accent)
                    .frame(width: 56 * min(1, max(0, progress)), height: 3)
                    .animation(.easeOut(duration: 0.4), value: progress)
            }
    }
}
