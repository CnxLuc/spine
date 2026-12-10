import SwiftUI

enum ReaderSheet: String, Identifiable {
    case appearance, notes, contents
    var id: String { rawValue }
}

/// One article, read. The page is the extension's reader in a web view; the
/// chrome around it is the phone's own: glass buttons at the top, the lenses
/// at the bottom, both stepping aside while you read down.
struct ReaderView: View {
    let id: String

    @Environment(Library.self) private var library
    @Environment(ReaderSettings.self) private var settings
    @Environment(ChatGPTAccount.self) private var account
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.openArticle) private var openArticle
    @Environment(\.dynamicTypeSize) private var type

    @State private var controller = ReaderPool.take()
    @State private var sheet: ReaderSheet?
    @State private var shown = false
    @State private var signInError: String?
    @State private var insets = EdgeInsets()
    @State private var retrying = false
    @AppStorage("onboardLater", store: AppGroup.defaults) private var onboardLater = false

    private var record: ArticleRecord? { library.record(id) }
    private var palette: Palette { settings.palette(scheme) }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                palette.bg.ignoresSafeArea()
                WebViewHost(webView: controller.webView, palette: palette)
                    .ignoresSafeArea()
                // Paper over the page until it's laid out, so it never flashes.
                if record?.state != .ready || !shown {
                    palette.bg
                        .ignoresSafeArea()
                        .overlay { placeholder }
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .top) { topShade(proxy) }
            .overlay(alignment: .bottom) { bottomShade(proxy) }
            .overlay(alignment: .bottom) {
                // The appearance sheet leaves the page live behind it, and
                // covers the lenses: VoiceOver can't press what isn't seen.
                bottom(proxy).hiddenUnderSheet(sheet == .appearance)
            }
            .onChange(of: proxy.size) {
                insets = Self.chromeInsets()
                controller.setInsets(insets)
            }
        }
        .environment(\.palette, palette)
        .toolbar { toolbar }
        .toolbarRole(.editor)
        .toolbar(controller.chromeHidden ? .hidden : .visible, for: .navigationBar)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .statusBarHidden(controller.chromeHidden)
        .preferredColorScheme(palette.colorScheme)
        .sheet(item: $sheet) { sheet in
            sheetContent(sheet)
                .environment(\.palette, palette)
                .preferredColorScheme(palette.colorScheme)
        }
        .sheet(item: $controller.footnote) { note in
            FootnoteSheet(note: note) {
                controller.footnote = nil
                var args: [String: Any] = ["anchor": note.anchor]
                if let number = note.number { args["number"] = number }
                controller.send("anchor", args)
            }
            .environment(\.palette, palette)
            .presentationDetents([.fraction(0.32), .medium, .large])
            .presentationBackground(palette.raised)
            .preferredColorScheme(palette.colorScheme)
        }
        .sheet(item: $controller.regroup) { choice in
            RegroupSheet(choice: choice) { index in
                controller.regroup = nil
                controller.send("regroupPick", ["list": choice.list, "index": index])
            }
            .environment(\.palette, palette)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .preferredColorScheme(palette.colorScheme)
        }
        .fullScreenCover(item: $controller.image) { item in
            ImageViewer(item: item).environment(\.palette, palette)
        }
        .fullScreenCover(item: $controller.link) { url in
            SafariView(url: url, tint: palette.accent).ignoresSafeArea()
        }
        .alert("Couldn’t sign in", isPresented: Binding(get: { signInError != nil }, set: { if !$0 { signInError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(signInError ?? "")
        }
        .task(id: record?.state) { await open() }
        .task(id: retrying) { await holdWhileTrying() }
        .onChange(of: settings.appearanceKey(scheme)) {
            controller.send("appearance", settings.appearance(scheme))
        }
        .onChange(of: settings.ideasKey) {
            controller.send("ideas", settings.ideas)
        }
        .onChange(of: account.signedIn) {
            // ChatGPT signed Spine out: ask with the card, once, even if the
            // reader said not now before.
            if account.lapsed { onboardLater = false }
            controller.send("access", access)
        }
        .onChange(of: phase) {
            if phase != .active { controller.send("save") }
        }
        .onDisappear {
            // A picture or a link opened over the page isn't leaving it.
            guard controller.image == nil, controller.link == nil else { return }
            let controller = controller
            Task { await controller.close() }
        }
    }

    // MARK: Opening

    private var access: [String: Any] {
        ["ready": account.signedIn, "consent": account.signedIn && AppGroup.defaults.bool(forKey: "consent")]
    }

    private func open() async {
        guard let record, record.state == .ready, !controller.isOpen,
              let content = library.content(record.id) else { return }
        insets = Self.chromeInsets()
        library.opened(record.id)
        let words = await controller.open(
            record,
            content: content,
            notes: library.notes(record.id),
            position: library.position(record.id),
            settings: settings.web(scheme),
            access: access,
            insets: insets
        )
        // The reader counts the piece itself, without its notes and references.
        if let words, words != record.words { library.update(record.id) { $0.words = words } }
        if let next = upNext {
            // The card shows its source line as it comes, so the line goes
            // whole: "Noahpinion · 1 min left" for a piece already begun.
            let line = [next.source, next.readingTime].compactMap { $0 }.joined(separator: " · ")
            controller.send("upNext", ["title": next.title, "source": line])
            // Up next sits past the piece's end, so a tap on it reads the
            // piece to its end. Left on its last screen without a scroll, as
            // Continue reading puts it, the piece stayed under way, and the
            // next piece's Up next offered it straight back (app review of
            // 4c60ed3). A preview stays unfinished, read as far as it goes,
            // and so does the whole piece that replaced it while it was open.
            controller.onNext = { [weak controller] in
                library.savePosition(record.id, n: nil, ratio: 1, preview: controller?.shownPreview)
                openArticle(next.id)
            }
        }
        withAnimation(.easeOut(duration: 0.3)) { shown = true }
        #if DEBUG
        if let ratio = UserDefaults.standard.object(forKey: "SpineScroll") as? String, let value = Double(ratio) {
            try? await Task.sleep(for: .milliseconds(600))
            await controller.command("scrollRatio", ["ratio": value])
        }
        if let name = UserDefaults.standard.string(forKey: "SpineSheet"), let opened = ReaderSheet(rawValue: name) {
            try? await Task.sleep(for: .milliseconds(900))
            sheet = opened
        }
        #endif
    }

    /// Room for the chrome at the top and the lenses at the bottom. Taken from
    /// the window, not this view, so it stays put while the bars come and go.
    private static func chromeInsets() -> EdgeInsets {
        let safe = windowSafeArea()
        return EdgeInsets(top: max(safe.top, 20) + 44 + 4, leading: 0, bottom: safe.bottom + 74, trailing: 0)
    }

    /// The window's safe area, which doesn't change as the bars come and go.
    private static func windowSafeArea() -> UIEdgeInsets {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        return window?.safeAreaInsets ?? UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
    }

    // MARK: Chrome

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            // How long is left, once the title has scrolled away. A tap shows
            // the contents. Until then it isn't there at all, so VoiceOver
            // can't find it either: hiding it from VoiceOver in the bar didn't.
            if controller.pastTitle {
                let left = Self.timeLeft(controller.meter, preview: record?.isPreview == true)
                Button { sheet = .contents } label: {
                    Text(left.shown)
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.ink2)
                        .contentTransition(.numericText())
                        .padding(.horizontal, 10)
                        .frame(minHeight: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(left.spoken). Contents")
                // A bar, like iOS's own: it grows only so far, and at the
                // accessibility sizes a long press shows it large instead.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityShowsLargeContentViewer()
                .transition(.opacity.combined(with: .offset(y: 6)))
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { sheet = .appearance } label: {
                Text("Aa").font(.serif(19, weight: .medium))
            }
            .accessibilityLabel("Appearance")
            Button { sheet = .notes } label: {
                Image(systemName: "sparkles")
                    .symbolEffect(.pulse, options: .repeating, isActive: controller.ai.working)
            }
            .accessibilityLabel("Reading notes")
            moreMenu
        }
    }

    /// How long is left, as the top bar shows it and VoiceOver says it. The
    /// end of a preview isn't the end of the piece, nor “0 min left”. Short of
    /// the end, under a minute is 1 minute, as on the library's cards: a
    /// 3-minute Outline said “0 min left” with a chapter still below.
    static func timeLeft(_ meter: Meter, preview: Bool) -> (shown: String, spoken: String) {
        if meter.finished { return ("Finished", "Finished") }
        if preview, meter.fraction > 0.985 { return ("End of preview", "End of preview") }
        let left = max(1, meter.left)
        return ("\(left) min left", "\(Minutes.spoken(left)) left")
    }

    private var moreMenu: some View {
        Menu {
            Button { sheet = .contents } label: { Label("Contents", systemImage: "list.bullet") }
            if let url = record?.url {
                ShareLink(item: url, subject: Text(record?.title ?? ""), message: Text(record?.title ?? "")) {
                    Label("Share link", systemImage: "square.and.arrow.up")
                }
            }
            Section("Copy") {
                Button { copy("supercut", "Supercut copied") } label: { Label("Copy the supercut", systemImage: "scissors") }
                    .disabled(controller.lenses[.supercut]?.minutes == nil)
                Button { copy("outline", "Outline copied") } label: { Label("Copy the outline", systemImage: "list.bullet.indent") }
                    .disabled(controller.lenses[.outline]?.minutes == nil)
                Button { copy("article", "Article copied") } label: { Label("Copy as Markdown", systemImage: "doc.text") }
            }
            Button { saveToObsidian() } label: { Label("Save to Obsidian", systemImage: "diamond") }
            if let url = record?.url {
                Button { controller.link = url } label: { Label("Open the original", systemImage: "safari") }
            }
        } label: {
            // A named label, not a label added outside the menu: the menu's
            // own button takes its name from here.
            Label("More", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
        }
    }

    /// Paper behind the top controls, then a short fade, so text never runs
    /// under the buttons or the status bar.
    private func topShade(_ proxy: GeometryProxy) -> some View {
        let solid = Self.windowSafeArea().top + (controller.chromeHidden ? 0 : 46)
        let fade: CGFloat = controller.chromeHidden ? 14 : 22
        return LinearGradient(
            stops: [
                .init(color: palette.bg, location: 0),
                .init(color: palette.bg, location: solid / (solid + fade)),
                .init(color: palette.bg.opacity(0), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: solid + fade)
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
        .opacity(shown ? 1 : 0)
        .animation(.spring(duration: 0.38, bounce: 0.05), value: controller.chromeHidden)
    }

    /// A soft fade under the lenses, so they sit on paper, not on a line of text.
    private func bottomShade(_ proxy: GeometryProxy) -> some View {
        LinearGradient(
            stops: [.init(color: palette.bg.opacity(0), location: 0), .init(color: palette.bg.opacity(0.94), location: 0.62), .init(color: palette.bg, location: 1)],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: Self.windowSafeArea().bottom + 96)
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
        .opacity(shown && !controller.chromeHidden ? 1 : 0)
        .animation(.easeInOut(duration: 0.3), value: controller.chromeHidden)
    }

    private func bottom(_ proxy: GeometryProxy) -> some View {
        VStack(spacing: 10) {
            if let toast = controller.toast {
                ToastView(toast: toast) { action in
                    if action == "top" { controller.send("top") }
                    controller.toast = nil
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            // Everything below steps aside with the chrome while you read down.
            VStack(spacing: 10) {
                if shown {
                    ReaderStatus(
                        ai: controller.ai,
                        signingIn: account.signingIn,
                        // At the end of a piece, the next one matters more than the card.
                        quiet: onboardLater || controller.meter.fraction > 0.9,
                        lapsed: account.lapsed,
                        onSignIn: signIn,
                        onRead: { force in controller.send("read", ["force": force]) },
                        onConsent: agree,
                        onLater: { onboardLater = true }
                    )
                    .padding(.horizontal, 16)
                    LensBar(
                        lens: controller.lens,
                        info: controller.lenses,
                        onSelect: { lens in controller.setLens(lens) },
                        onUnavailable: { _ in sheet = .notes },
                        onXray: { on in controller.send("xray", ["on": on]) }
                    )
                    .frame(maxWidth: 420)
                    .padding(.horizontal, 14)
                }
            }
            .offset(y: controller.chromeHidden ? 220 : 0)
            .opacity(controller.chromeHidden ? 0 : 1)
        }
        .padding(.bottom, max(8, proxy.safeAreaInsets.bottom > 0 ? 2 : 12))
        .animation(.spring(duration: 0.4, bounce: 0.12), value: controller.ai)
        // The card and the toast float over the page: past the first
        // accessibility size they'd cover it, and the card's buttons would
        // fall off the screen.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// What to read after this: the newest piece not read yet. A preview read
    /// as far as it goes stays unfinished, but has nothing more to offer. The
    /// whole piece that replaces it does, though its place is still the
    /// preview's end: Up next skipped it until it was opened.
    private var upNext: ArticleRecord? {
        library.reading.first { $0.id != id && $0.state == .ready && !$0.previewRead }
    }

    @ViewBuilder
    private var placeholder: some View {
        if let record, record.state == .failed, !retrying {
            // The likelier way out comes first: trying again when the page
            // didn't load, Safari when it did but holds nothing Spine can read.
            let kind = record.failureKind ?? .temporary
            VStack(spacing: 14) {
                Text(kind == .noArticle ? "No article here" : "Couldn’t open this page")
                    .font(.serif(28, weight: .semibold, relativeTo: .title))
                    .foregroundStyle(palette.ink)
                Text(record.failure ?? "Spine couldn’t find a piece of writing on this page.")
                    .font(.subheadline)
                    .foregroundStyle(palette.ink2)
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    if kind == .temporary {
                        Button("Try again") { tryAgain(record.id) }
                            .buttonStyle(.glassProminent)
                        Button("Open in Safari") { controller.link = record.url }
                            .buttonStyle(.glass)
                    } else {
                        Button("Open in Safari") { controller.link = record.url }
                            .buttonStyle(.glassProminent)
                        Button("Try again") { tryAgain(record.id) }
                            .buttonStyle(.glass)
                    }
                }
                .padding(.top, 6)
            }
            .padding(32)
        } else {
            VStack(spacing: 18) {
                SpineMark()
                    .frame(width: 52, height: 52)
                Text(record?.state == .finding || retrying ? "Finding the article…" : "Opening…")
                    .font(.serif(17, relativeTo: .body))
                    .foregroundStyle(palette.ink2)
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: ReaderSheet) -> some View {
        switch sheet {
        case .appearance:
            // At the accessibility text sizes its choices stand one above
            // the other, so the sheet opens taller, can be pulled up, and
            // scrolls.
            AppearanceSheet()
                .presentationDetents(type.isAccessibilitySize ? [.medium, .large] : [.height(300)])
                .presentationBackgroundInteraction(.enabled(upThrough: type.isAccessibilitySize ? .medium : .height(300)))
                .presentationDragIndicator(.visible)
        case .notes:
            NotesSheet(
                ai: controller.ai,
                lens: controller.lens,
                failure: record?.state == .failed ? record?.failureKind ?? .temporary : nil,
                onSignIn: { self.sheet = nil; signIn() },
                onRead: { force in self.sheet = nil; controller.send("read", ["force": force]) },
                onConsent: { self.sheet = nil; agree() },
                onStop: { controller.send("stop") },
                onToggleAll: { self.sheet = nil; controller.send("toggleAll") }
            )
            // Tall enough, signed in, for “Ask ChatGPT to read again” whole
            // below the plan: at 0.64 it was cut in half (ChatGPTJourney run 1).
            // From one size above the usual text the notes grow by 75 pt or
            // more and the button falls below 0.72, so they open full height.
            .presentationDetents(type > .large ? [.large] : [.fraction(0.72), .large])
            .presentationDragIndicator(.visible)
        case .contents:
            ContentsLoader(controller: controller, title: record?.title ?? "") { index in
                self.sheet = nil
                controller.send("jump", ["index": index])
            } onTop: {
                self.sheet = nil
                controller.send("top")
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: Actions

    private func signIn() {
        Task {
            do {
                AppGroup.defaults.set(true, forKey: "consent")
                try await account.signIn()
                ChatGPTWelcome.shared.showIfFirst()
            } catch SignInError.cancelled {
                // The reader closed the sheet.
            } catch {
                signInError = error.localizedDescription
            }
            controller.send("access", access)
        }
    }

    /// Tries the page again. A page that fails at once failed again before
    /// the screen could change, so “Finding the article…” stays up a moment,
    /// and VoiceOver hears how it went.
    private func tryAgain(_ id: String) {
        retrying = true
        library.find(id)
    }

    /// Keeps “Finding the article…” up while Spine looks, and a moment longer
    /// for a page that fails again at once, then says how it went. A page
    /// found is opened straight away. It runs with the reader: once the
    /// reader has gone back to the library, VoiceOver hears nothing.
    private func holdWhileTrying() async {
        guard retrying else { return }
        let start = ContinuousClock.now
        while !Task.isCancelled, let state = record?.state,
              state == .finding || state == .failed && ContinuousClock.now - start < Debug.retryHold {
            try? await Task.sleep(for: .milliseconds(100))
        }
        retrying = false
        guard !Task.isCancelled, let record, record.state == .failed else { return }
        var said = AttributedString("Tried again. \(record.failure ?? "Spine couldn’t find a piece of writing on this page.")")
        said.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(said).post()
    }

    /// The reader agreed on the card: Spine may send what they open to
    /// ChatGPT. The reader starts reading once it hears so.
    private func agree() {
        AppGroup.defaults.set(true, forKey: "consent")
        controller.send("access", access)
    }

    private func copy(_ kind: String, _ message: String) {
        Task {
            let text = await controller.exportText(kind)
            guard !text.isEmpty else { return }
            UIPasteboard.general.string = text
            Haptics.tap("success")
            controller.showToast(Toast(message: message))
        }
    }

    private func saveToObsidian() {
        Task {
            let note = await controller.exportText("obsidian")
            guard !note.isEmpty else { return }
            let name = (record?.title ?? "Spine")
                .replacingOccurrences(of: "[\\\\/:*?\"<>|#^\\[\\]]", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            var parts = URLComponents(string: "obsidian://new")!
            parts.queryItems = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "content", value: note)]
            if let url = parts.url, UIApplication.shared.canOpenURL(url) {
                await UIApplication.shared.open(url)
            } else {
                UIPasteboard.general.string = note
                controller.showToast(Toast(message: "Obsidian isn’t on this phone. The note is copied instead."))
            }
        }
    }
}

/// Asks the reader for fresh contents each time the sheet opens.
private struct ContentsLoader: View {
    let controller: ReaderController
    let title: String
    let onJump: (Int) -> Void
    let onTop: () -> Void
    @State private var sections: [SectionEntry]?

    var body: some View {
        ContentsSheet(title: title, sections: sections ?? controller.sections, onJump: onJump, onTop: onTop)
            .task { sections = await controller.contents() }
    }
}

struct ToastView: View {
    let toast: Toast
    let onAction: (String?) -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 14) {
            Text(toast.message)
                .font(.subheadline.weight(.medium))
            if let label = toast.label {
                Button(label) { onAction(toast.action) }
                    .font(.subheadline.weight(.semibold))
                    .underline()
            }
        }
        .foregroundStyle(palette.bg)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(palette.ink, in: Capsule())
        .shadow(color: palette.shadow, radius: 16, y: 8)
    }
}

private struct CoveredBySheetKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// A sheet covers this part of the reader.
    var coveredBySheet: Bool {
        get { self[CoveredBySheetKey.self] }
        set { self[CoveredBySheetKey.self] = newValue }
    }
}

extension View {
    /// Out of VoiceOver's reach while a sheet covers it. What sits in glass,
    /// the lens bar and the line above it, hides itself inside it too, with
    /// coveredBySheet, so this doesn't depend on hiding passing into glass.
    /// A container of its own, because uncovered, accessibilityHidden(false)
    /// on a plain stack brings back every picture hidden inside it.
    func hiddenUnderSheet(_ covered: Bool) -> some View {
        accessibilityElement(children: .contain)
            .accessibilityHidden(covered)
            .environment(\.coveredBySheet, covered)
    }
}
