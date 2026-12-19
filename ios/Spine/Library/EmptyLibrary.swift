import SwiftUI

/// The library with nothing in it: what Spine does, the two ways to give it
/// something to read, and the sample essay to try straight away.
struct EmptyLibrary: View {
    let onAdd: () -> Void
    let onPaste: (URL) -> Void
    let onSample: () -> Void
    var onImport: (() -> Void)?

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

                // The sample comes with its notes, so every lens works at once,
                // with no sign-in and nothing fetched.
                if let sample = Sample.record {
                    Button(action: onSample) {
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Try it on a classic").kicker()
                                Text(sample.title)
                                    .font(.serif(20, weight: .semibold, relativeTo: .headline))
                                    .foregroundStyle(palette.ink)
                                Text([sample.byline, sample.published, sample.minutes.map { "\($0) min" }].compactMap { $0 }.joined(separator: " · "))
                                    .font(.footnote)
                                    .foregroundStyle(palette.ink3)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "arrow.right")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.bg)
                                .frame(minWidth: 34, minHeight: 34)
                                .background(palette.ink, in: Circle())
                        }
                        .padding(18)
                        .background(palette.raised, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(palette.line.opacity(0.7), lineWidth: 0.5))
                    }
                    .buttonStyle(PressStyle())
                    .padding(.bottom, 18)
                }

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
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 18)
                            .frame(minHeight: 48)
                            .foregroundStyle(palette.ink)
                            .background(palette.chip2, in: Capsule())
                    }
                    .buttonStyle(PressStyle())
                }
                if let onImport {
                    Button(action: onImport) { Label("Import a book", systemImage: "book.closed") }
                        .font(.callout.weight(.medium)).foregroundStyle(palette.accent)
                        .frame(minHeight: 48).padding(.top, 6)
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
                .font(.body.weight(.medium))
                .foregroundStyle(palette.accent)
                .frame(minWidth: 40, minHeight: 40)
                .background(palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(palette.ink)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Spine's mark: the book stamped in blue ink on paper, as on the app's icon.
/// On the dark themes the print turns over, paper on night blue. While the
/// app is waiting on something the mark breathes, so the page isn't dead.
/// The pictures come from ios/tools/make-icon.mjs.
struct SpineMark: View {
    var waiting = false

    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false

    var body: some View {
        GeometryReader { proxy in
            Image(palette.isDark ? "SpineMarkDark" : "SpineMark")
                .resizable()
                .interpolation(.high)
                .clipShape(RoundedRectangle(cornerRadius: proxy.size.height * 0.24, style: .continuous))
        }
        .aspectRatio(1, contentMode: .fit)
        .shadow(color: palette.shadow, radius: 20, y: 10)
        .opacity(breathing ? 0.72 : 1)
        .onAppear {
            guard waiting, !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true).delay(0.6)) { breathing = true }
        }
        .accessibilityHidden(true)
    }
}
