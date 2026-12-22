import SwiftUI

/// The four lenses on a real page, one after another, until the reader takes
/// over by tapping a lens or the page.
struct LensDemo: View {
    /// Whether its page of the welcome is showing.
    let active: Bool
    /// The sample's text size, which grows with the phone's.
    let size: CGFloat

    @Environment(ReaderSettings.self) private var settings
    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @State private var controller: ReaderController?
    @State private var lens: Lens = .read
    @State private var shown = false
    @State private var takenOver = false
    @State private var width: CGFloat = 0
    /// What the page needs to show whole, as it says itself.
    @State private var height: CGFloat = 300

    var body: some View {
        VStack(spacing: 18) {
            sheet
            // The same lens bar the reader uses, so it's already familiar.
            LensBar(lens: lens, info: [:], compact: true, onSelect: choose, onUnavailable: choose, onXray: xray)
                .frame(maxWidth: 360)
                // Its names grow only as far as “Supercut” still fits a
                // 375-point phone.
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .animation(.spring(duration: 0.45, bounce: 0.15), value: lens)
        }
        .task(id: look) { await layOut() }
        .task(id: playing) { await play() }
    }

    private var sheet: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return ZStack {
            palette.raised
            if let controller { WebViewHost(webView: controller.webView, palette: palette) }
            if !shown { palette.raised.transition(.opacity) }
        }
        .frame(height: height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(palette.line, lineWidth: 0.5))
        .background(shape.fill(palette.raised).shadow(color: palette.softShadow, radius: 18, y: 8))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // A tap on a faded paragraph brings it back, which the page does.
        .simultaneousGesture(TapGesture().onEnded { takenOver = true })
        // VoiceOver hears what the page is, not a story to sit through. The
        // lenses under it are buttons.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sample page in \(lens.label)")
        .accessibilityAddTraits(.isImage)
    }

    // MARK: The page

    private var textSize: Int { Int(min(size * scale, 28)) }

    private var appearance: [String: Any] {
        var appearance = settings.appearance(scheme)
        appearance["size"] = textSize
        return appearance
    }

    /// Changes whenever the page has to be laid out again.
    private var look: String { "\(settings.appearanceKey(scheme))|\(textSize)|\(width)" }

    private func layOut() async {
        guard width > 0 else { return }
        let controller = self.controller ?? ReaderController()
        if self.controller == nil {
            self.controller = controller
            // The page fits its sheet, so a drag on it turns the welcome's
            // pages. It scrolls only once a section opens past the sheet.
            controller.webView.scrollView.bounces = false
        }
        await controller.ready()
        guard !Task.isCancelled else { return }
        let first = !shown
        if !first { _ = await controller.command("appearance", appearance) }
        let needed = first
            ? await controller.command("demo", ["settings": appearance, "width": width])
            : await controller.command("demoHeight", ["width": width])
        guard !Task.isCancelled else { return }
        if let needed = needed as? Double, needed > 0 { height = needed }
        withAnimation(.easeOut(duration: 0.4)) { shown = true }
        // A lens can be tapped before there's a page to show it on.
        if first, lens != .read { show(lens) }
    }

    // MARK: The lenses

    /// With Reduce Motion or VoiceOver the page changes once, to Skim, and
    /// then only when asked.
    private var calm: Bool { reduceMotion || voiceOver }

    private var playing: Bool { active && shown && !takenOver && !(calm && lens != .read) }

    private func play() async {
        guard playing else { return }
        while true {
            let rest = switch lens {
            case .read: 1.4
            case .skim: 3.2
            case .supercut, .outline: 2.8
            }
            guard (try? await Task.sleep(for: .seconds(rest))) != nil else { return }
            let all = Lens.allCases
            show(all[(all.firstIndex(of: lens)! + 1) % all.count])
        }
    }

    private func choose(_ next: Lens) {
        takenOver = true
        Haptics.selection()
        show(next)
    }

    private func show(_ next: Lens) {
        lens = next
        if shown { controller?.send("demoLens", ["lens": next.rawValue]) }
    }

    /// Holding Skim shows the key sentences, as it does in the reader.
    private func xray(_ on: Bool) {
        if on { takenOver = true }
        if shown { controller?.send("xray", ["on": on]) }
    }
}
