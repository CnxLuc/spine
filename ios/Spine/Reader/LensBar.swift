import SwiftUI

/// How much of the text you see, from all of it to an outline: four lenses,
/// each with its reading time. Holding Skim shows the key sentences without
/// scrolling.
struct LensBar: View {
    let lens: Lens
    let info: [Lens: LensInfo]
    /// Names only, without times.
    var compact = false
    /// True in the onboarding demo so automatic lens changes don't fire haptics.
    var silent = false
    /// Tighter vertical height (40 pt instead of 46 pt) on short Duo screens.
    var compactHeight = false
    let onSelect: (Lens) -> Void
    let onUnavailable: (Lens) -> Void
    let onXray: (Bool) -> Void

    @Environment(\.palette) private var palette
    @Environment(\.coveredBySheet) private var coveredBySheet
    @Environment(ChatGPTAccount.self) private var account
    @Namespace private var thumb
    @State private var holding = false

    /// What VoiceOver says a lens holds: its time, or why it has none yet.
    static func spoken(_ details: LensInfo, planRefused: Bool) -> String {
        if let minutes = details.minutes { return Minutes.spoken(minutes) }
        if details.waiting { return "Getting ready" }
        // OpenAI turned the plan down, so ChatGPT won't read for these.
        return planRefused ? "Needs ChatGPT Plus or Pro" : "Not available yet"
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Lens.allCases) { item in
                segment(item)
            }
        }
        .hiddenUnderSheet(coveredBySheet)
        .padding(4)
        .glassEffect(.regular.tint(palette.bg.opacity(0.45)), in: .capsule)
        .shadow(color: palette.shadow.opacity(0.5), radius: 18, y: 8)
        // The demo changes lens by itself, and taps back only for a person.
        .sensoryFeedback(.selection, trigger: lens) { _, _ in !compact && !silent }
        // A bar, like iOS's own: its names grow only so far, and at the
        // accessibility sizes a long press shows them large instead.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func segment(_ item: Lens) -> some View {
        let selected = item == lens
        let details = info[item] ?? LensInfo()
        return VStack(spacing: 1) {
            Text(item.label)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                // Beside the chat button, a small phone's segment is 69 points:
                // large text gives way there, rather than being cut.
                .minimumScaleFactor(0.6)
                .foregroundStyle(details.unavailable ? palette.ink3 : (selected ? palette.ink : palette.ink2))
            if !compact { ZStack {
                if details.waiting {
                    Shimmer()
                        .frame(width: 26, height: 3)
                } else if let minutes = details.minutes {
                    Text("\(minutes) min")
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(selected ? palette.accent : palette.ink3)
                        .contentTransition(.numericText())
                } else {
                    // Waiting for ChatGPT's notes, which the spark stands for.
                    Image(systemName: details.empty ? "minus" : "sparkle")
                        .font(.caption2.weight(.bold))
                        .imageScale(.small)
                        .foregroundStyle(palette.ink4)
                }
            }
            .frame(minHeight: 14) }
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity)
        .frame(height: compact ? 38 : (compactHeight ? 40 : 46))
        .background {
            if selected {
                Capsule()
                    .fill(palette.isDark ? palette.ink.opacity(0.14) : palette.raised)
                    .shadow(color: palette.shadow, radius: 2, y: 1)
                    .overlay(Capsule().strokeBorder(palette.ink.opacity(0.06), lineWidth: 0.5))
                    .matchedGeometryEffect(id: "thumb", in: thumb)
            }
        }
        .contentShape(Capsule())
        .onTapGesture {
            if details.unavailable {
                onUnavailable(item)
            } else {
                withAnimation(.spring(duration: 0.42, bounce: 0.18)) { onSelect(item) }
            }
        }
        .onLongPressGesture(minimumDuration: 0.3, maximumDistance: 30) {
        } onPressingChanged: { pressing in
            guard item == .skim, !details.unavailable else { return }
            if pressing {
                holding = true
                Task {
                    try? await Task.sleep(for: .seconds(0.3))
                    guard holding else { return }
                    Haptics.tap("soft")
                    onXray(true)
                }
            } else {
                holding = false
                onXray(false)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.label)
        .accessibilityValue(compact ? "" : Self.spoken(details, planRefused: account.planRefused))
        .accessibilityHint(item.about)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        // Holding Skim shows its key sentences, so Skim keeps its long press.
        .modifier(LargeContentViewer(shown: item != .skim))
    }
}

private struct LargeContentViewer: ViewModifier {
    let shown: Bool

    func body(content: Content) -> some View {
        if shown { content.accessibilityShowsLargeContentViewer() } else { content }
    }
}

/// A number of minutes as VoiceOver says it: “1 minute”, “5 minutes”.
enum Minutes {
    static func spoken(_ count: Int) -> String {
        count == 1 ? "1 minute" : "\(count) minutes"
    }
}

/// A soft bar that shimmers while a lens waits for ChatGPT.
struct Shimmer: View {
    @Environment(\.palette) private var palette
    @State private var phase: CGFloat = -1

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(palette.chip2)
                .overlay {
                    LinearGradient(colors: [.clear, palette.ink4, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: proxy.size.width)
                        .offset(x: phase * proxy.size.width)
                }
                .clipShape(Capsule())
        }
        .onAppear {
            withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { phase = 1 }
        }
    }
}
