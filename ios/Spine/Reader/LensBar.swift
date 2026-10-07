import SwiftUI

/// How much of the text you see, from all of it to an outline: four lenses,
/// each with its reading time. Holding Skim shows the key sentences without
/// scrolling.
struct LensBar: View {
    let lens: Lens
    let info: [Lens: LensInfo]
    /// Names only, without times, for the demo on the first screen.
    var compact = false
    let onSelect: (Lens) -> Void
    let onUnavailable: (Lens) -> Void
    let onXray: (Bool) -> Void

    @Environment(\.palette) private var palette
    @Namespace private var thumb
    @State private var holding = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Lens.allCases) { item in
                segment(item)
            }
        }
        .padding(4)
        .glassEffect(.regular.tint(palette.bg.opacity(0.45)), in: .capsule)
        .shadow(color: palette.shadow.opacity(0.5), radius: 18, y: 8)
        .sensoryFeedback(.selection, trigger: lens)
    }

    private func segment(_ item: Lens) -> some View {
        let selected = item == lens
        let details = info[item] ?? LensInfo()
        return VStack(spacing: 1) {
            Text(item.label)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(details.unavailable ? palette.ink3 : (selected ? palette.ink : palette.ink2))
            if !compact { ZStack {
                if details.waiting {
                    Shimmer()
                        .frame(width: 26, height: 3)
                } else if let minutes = details.minutes {
                    Text("\(minutes) min")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(selected ? palette.accent : palette.ink3)
                        .contentTransition(.numericText())
                } else {
                    // Waiting for ChatGPT's notes, which the spark stands for.
                    Image(systemName: details.empty ? "minus" : "sparkle")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(palette.ink4)
                }
            }
            .frame(height: 14) }
        }
        .frame(maxWidth: .infinity)
        .frame(height: compact ? 38 : 46)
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
        .accessibilityValue(details.minutes.map { "\($0) minutes" } ?? (details.waiting ? "Getting ready" : "Not available yet"))
        .accessibilityHint(item.about)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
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
