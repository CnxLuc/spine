import SwiftUI

/// The library before anything is in it: what Spine does, and the two ways to
/// give it something to read.
struct EmptyLibrary: View {
    let onAdd: () -> Void
    let onPaste: (URL) -> Void

    @Environment(\.palette) private var palette
    @State private var clipboard = Clipboard()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Spine")
                    .font(.serif(38, weight: .semibold, relativeTo: .largeTitle))
                    .foregroundStyle(palette.ink)
                    .padding(.bottom, 36)

                SpineMark()
                    .frame(width: 92, height: 92)
                    .padding(.bottom, 28)

                Text("Read long writing, calmly.")
                    .font(.serif(30, weight: .semibold, relativeTo: .title))
                    .foregroundStyle(palette.ink)
                    .padding(.bottom, 10)
                Text("Spine turns an article into a quiet page and brings forward the sentences that carry it. Choose how much you see: everything, the key sentences, or a note for each section.")
                    .font(.serif(18, relativeTo: .body))
                    .foregroundStyle(palette.ink2)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 32)

                VStack(alignment: .leading, spacing: 18) {
                    Step(number: "1", title: "From Safari or any app", detail: "Tap Share, then Spine. Articles you can only see signed in come through whole from Safari.") {
                        Image(systemName: "square.and.arrow.up")
                    }
                    Step(number: "2", title: "Or paste a link", detail: "Copy the address of an article and paste it here.") {
                        Image(systemName: "doc.on.clipboard")
                    }
                }
                .padding(.bottom, 26)

                HStack(spacing: 12) {
                    if clipboard.hasLink {
                        PasteButton(payloadType: URL.self) { urls in
                            if let url = urls.first { onPaste(url) }
                        }
                        .buttonBorderShape(.capsule)
                        .controlSize(.large)
                        .tint(palette.ink)
                    }
                    Button(action: onAdd) {
                        Text("Type a link")
                            .font(.system(size: 16, weight: .medium))
                            .padding(.horizontal, 18)
                            .frame(height: 48)
                            .foregroundStyle(palette.ink)
                            .background(palette.chip2, in: Capsule())
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 4)
            .padding(.bottom, 40)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// Whether the clipboard holds a link, without reading it (which would make
/// iOS ask for permission). The paste button only shows when it would work.
@Observable
final class Clipboard {
    var hasLink = UIPasteboard.general.hasURLs || UIPasteboard.general.hasStrings
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        for name in [UIPasteboard.changedNotification, UIApplication.didBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            })
        }
    }

    func check() {
        hasLink = UIPasteboard.general.hasURLs || UIPasteboard.general.hasStrings
    }
}

private struct Step<Icon: View>: View {
    let number: String
    let title: String
    let detail: String
    @ViewBuilder let icon: () -> Icon
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            icon()
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(palette.accent)
                .frame(width: 40, height: 40)
                .background(palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Text(detail)
                    .font(.system(size: 14.5))
                    .foregroundStyle(palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Spine's mark, alive: lines of text, and the key sentence coming forward
/// while the rest fades, as when you skim.
struct SpineMark: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var skimming = false

    private let lines: [(width: CGFloat, key: Bool)] = [(0.72, false), (0.92, true), (0.82, false), (0.56, true)]

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let stroke = height * 0.088
            ZStack {
                RoundedRectangle(cornerRadius: height * 0.24, style: .continuous)
                    .fill(Color(hex: 0x1f1e1d))
                VStack(alignment: .leading, spacing: height * 0.072) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        Capsule()
                            .fill(color(index: index, key: line.key))
                            .frame(width: height * 0.58 * line.width, height: stroke)
                    }
                }
                .frame(width: height * 0.58, alignment: .leading)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .shadow(color: palette.shadow, radius: 20, y: 10)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true).delay(0.6)) { skimming = true }
        }
        .accessibilityHidden(true)
    }

    private func color(index: Int, key: Bool) -> Color {
        let paper = Color(hex: 0xf0eee6)
        if index == 3 { return Color(hex: 0xadd6e8).opacity(skimming ? 1 : 0.85) }
        if key { return paper }
        return paper.opacity(skimming ? 0.16 : 0.3)
    }
}
