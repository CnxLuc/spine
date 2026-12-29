import SwiftUI

enum ReaderSheet: String, Identifiable {
    case appearance, notes, contents, chat
    var id: String { rawValue }
}

/// Secondary reader tools that present as modal sheets on compact screens and
/// promote seamlessly into the Left Companion Split Pane across the physical
/// fold on unfolded iPhone Duo.
enum ReaderPanel: Equatable, Identifiable {
    case bookMap, contents, chat, highlights, search, notes
    case footnote(Footnote)
    case regroup(RegroupChoice)

    var id: String {
        switch self {
        case .bookMap: "bookMap"
        case .chat: "chat"
        case .highlights: "highlights"
        case .search: "search"
        case .contents: "contents"
        case .notes: "notes"
        case .footnote(let note): "footnote-\(note.id.uuidString)"
        case .regroup(let choice): "regroup-\(choice.id.uuidString)"
        }
    }
}

enum CompanionTab: String, Identifiable {
    case bookMap = "Map", contents = "Contents", chat = "Chat", highlights = "Marks", search = "Search", notes = "Notes"
    var id: String { rawValue }

    static func options(isBook: Bool) -> [Self] {
        isBook ? [.bookMap, .contents, .chat, .highlights, .search] : [.contents, .notes, .chat]
    }

    var panel: ReaderPanel {
        switch self {
        case .bookMap: .bookMap
        case .contents: .contents
        case .chat: .chat
        case .highlights: .highlights
        case .search: .search
        case .notes: .notes
        }
    }

    static func selected(_ panel: ReaderPanel, isBook: Bool) -> Self? {
        options(isBook: isBook).first { $0.panel == panel }
    }
}

/// Single modal sheet slot on compact screens (or for modal panels on portrait),
/// ensuring Appearance and reader panels never compete across sibling `.sheet` modifiers.
private enum CompactSheet: Equatable, Identifiable {
    case settings
    case appearance
    case panel(ReaderPanel)

    var id: String {
        switch self {
        case .settings: "settings"
        case .appearance: "appearance"
        case .panel(let panel): panel.id
        }
    }
}

/// One article, read. The page is the extension's reader in a web view; the
/// chrome around it adapts from compact iPhone and Duo's 5.4" outer screen to
/// the unfolded 7.6" two-page book spread and companion split across the hinge.
struct ReaderView: View {
    let id: String
    let session: ReaderSession
    @Binding var columnVisibility: NavigationSplitViewVisibility

    @Environment(Library.self) private var library
    @Environment(ReaderSettings.self) private var settings
    @Environment(ReadingSpeedStore.self) private var speeds
    @Environment(ChatGPTAccount.self) private var account
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @Environment(\.openArticle) private var openArticle
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var panel: ReaderPanel?
    /// An article's sheet that opened on the chat keeps its tabs until it
    /// closes. Contents and Notes opened by themselves have sheets of their own.
    @State private var tabbedSheet = false
    @State private var showingSettings = false
    @State private var readerVisible = false
    @State private var showingAppearance = false
    @State private var siteBrowser: SiteBrowserTarget?
    @State private var signInError: String?
    /// Signing in took the reader away from the chat, or from a passage they
    /// asked about: it leads back there.
    @State private var reopenChatAfterSignIn = false
    @State private var insets = EdgeInsets(top: 107, leading: 0, bottom: 87, trailing: 0)
    @State private var stableTopInset: CGFloat = 107
    @State private var stableBottomSafe: CGFloat = 34
    @State private var stableLeadingSafe: CGFloat = 0
    @State private var stableTrailingSafe: CGFloat = 0
    @State private var lastContainerSize: CGSize = .zero
    @State private var latestGeometry = DuoGeometry(
        size: CGSize(width: 402, height: 874),
        safeArea: EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0),
        horizontalSizeClass: .compact,
        verticalSizeClass: .regular
    )
    @State private var latestWebLayout: ReaderWebLayout?
    @State private var bookOpenFailed = false
    @AppStorage("consent", store: AppGroup.defaults) private var consent = false
    @AppStorage("bookMapConsent", store: AppGroup.defaults) private var bookMapConsent = false
    @State private var retrying = false
    /// Making the article's Spine link, from the tap to the share sheet.
    @State private var sharing: Task<Void, Never>?
    @State private var namingSender = false
    @State private var senderName = ""
    @State private var confirmingStop = false
    @AppStorage("onboardLater", store: AppGroup.defaults) private var onboardLater = false

    private var controller: ReaderController { session.controller }
    private var record: ArticleRecord? { library.record(id) }
    private var palette: Palette { settings.palette(scheme) }
    private var isSidebarVisible: Bool { horizontalSizeClass == .regular && columnVisibility != .detailOnly }

    private func showsCompanionPane(_ geometry: DuoGeometry) -> Bool {
        geometry.isBookCanvas && !isSidebarVisible && panel != nil
    }

    private func isBookSpreadActive(_ geometry: DuoGeometry) -> Bool {
        geometry.effectiveReadingMode(
            preferred: settings.duoLayout,
            hasCompanionPanel: showsCompanionPane(geometry),
            sidebarVisible: isSidebarVisible
        ) == .book
    }

    /// Whether anything lies over the page. A pane beside it doesn't.
    private var pageCovered: Bool {
        compactSheetBinding.wrappedValue != nil || showingAppearance || siteBrowser != nil
            || controller.image != nil || controller.link != nil
            || signInError != nil || namingSender || confirmingStop || ChatGPTWelcome.shared.showing != nil
    }

    private var openTaskID: String {
        "\(id)|\(record?.state.rawValue ?? "none")|\(session.presentationEpoch)"
    }

    var body: some View {
        withStateObservers(
            withNavigationObservers(
                withPaceObservers(withPresentations(readerCanvas))
            )
        )
    }

    /// Reading time counts only while the page is in front of the reader, and
    /// the page's times follow what it teaches Spine.
    private func withPaceObservers<Content: View>(_ content: Content) -> some View {
        content
            .onAppear { readerVisible = true }
            .onDisappear {
                readerVisible = false
                controller.setReadingActive(false)
                LibrarySync.shared.stopLivePolling()
            }
            .onChange(of: readerVisible && phase == .active && !pageCovered, initial: true) { _, active in
                controller.setReadingActive(active)
                if active && controller.isOpen { ReadingPresence.shared.scheduleCapture(from: controller) }
            }
            .onChange(of: readerVisible && phase == .active && !pageCovered && controller.isOpen && LibrarySync.shared.connected,
                      initial: true) { _, live in
                if live {
                    LibrarySync.shared.startLivePolling()
                    ReadingPresence.shared.scheduleCapture(from: controller, delay: .milliseconds(300))
                } else {
                    LibrarySync.shared.stopLivePolling()
                }
            }
            .onChange(of: settings.learnReadingSpeed) { controller.refreshReadingSpeed() }
            .onChange(of: speeds.profile) { controller.refreshReadingSpeed() }
    }

    private var readerCanvas: some View {
        GeometryReader { proxy in
            let geometry = DuoGeometry.from(
                proxy: proxy,
                horizontalSizeClass: horizontalSizeClass,
                verticalSizeClass: verticalSizeClass
            )
            let companionOpen = showsCompanionPane(geometry)
            let spreadActive = isBookSpreadActive(geometry)
            let trigger = LayoutTrigger(
                size: geometry.size,
                safeArea: proxy.safeAreaInsets,
                horizontal: horizontalSizeClass,
                vertical: verticalSizeClass,
                duoLayout: settings.duoLayout,
                compactLayout: settings.compactLayout,
                companionOpen: companionOpen,
                sidebarVisible: isSidebarVisible,
                isOpen: controller.isOpen
            )

            HStack(spacing: 0) {
                if companionOpen, let activePanel = panel {
                    companionPane(activePanel, geometry: geometry)
                        .frame(width: geometry.companionWidth)
                        .overlay(alignment: .trailing) {
                            SpineCreaseOverlay(showDivider: true)
                        }
                        .zIndex(1)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                ZStack {
                    palette.bg.ignoresSafeArea()
                    WebViewHost(webView: controller.webView, palette: palette, turnsPages: controller.spread.active)
                        .ignoresSafeArea()
                    // Paper over the page until it's laid out, so it never flashes.
                    if record?.state != .ready || !session.shown {
                        palette.bg
                            .ignoresSafeArea()
                            .overlay {
                                if geometry.isBookCanvas && !companionOpen && !isSidebarVisible {
                                    // Keep loading/failure copy on the right page so it never splits across the hinge.
                                    HStack(spacing: 0) {
                                        Spacer().frame(width: max(0, geometry.hingeX - geometry.safeArea.leading))
                                        placeholder.frame(maxWidth: .infinity)
                                    }
                                } else {
                                    placeholder
                                }
                            }
                            .transition(.opacity)
                    }
                    if spreadActive && session.shown {
                        // A turning page passes over the binding.
                        SpineCreaseOverlay(showDivider: false)
                            .onHinge(of: geometry)
                            .opacity(controller.spread.turning ? 0 : 1)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) { topShade(proxy, geometry: geometry) }
                .overlay(alignment: .bottom) { bottomShade(geometry) }
            }
            .overlay(alignment: .bottom) {
                // On compact screens the appearance sheet leaves the page live behind it
                // and covers the lenses: keep VoiceOver off covered controls.
                bottomChrome(proxy, geometry: geometry, companionOpen: companionOpen)
                    .hiddenUnderSheet(showingAppearance && !geometry.isWideCanvas)
            }
            .animation(.spring(duration: 0.36, bounce: 0.08), value: companionOpen)
            .onChange(of: trigger, initial: true) {
                syncLayout(proxy: proxy, geometry: geometry, companionOpen: companionOpen)
            }
        }
    }

    private func withPresentations<Content: View>(_ content: Content) -> some View {
        @Bindable var controller = session.controller
        return content
            .environment(\.palette, palette)
            .toolbar { toolbar }
            .toolbarRole(.editor)
            .toolbar(controller.chromeHidden ? .hidden : .visible, for: .navigationBar)
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .statusBarHidden(controller.chromeHidden)
            // A page turns from the very edge of the screen, the status bar's
            // side too: iOS waits for a second swipe there before it takes one.
            .defersSystemGestures(on: controller.spread.active ? .horizontal : [])
            .preferredColorScheme(palette.colorScheme)
            .sheet(item: compactSheetBinding) { activeSheet in
                compactSheetContent(activeSheet)
                    .environment(\.palette, palette)
                    .preferredColorScheme(palette.colorScheme)
            }
            .fullScreenCover(item: $controller.image) { item in
                ImageViewer(item: item).environment(\.palette, palette)
            }
            .fullScreenCover(item: $controller.link) { url in
                SafariView(url: url, tint: palette.accent).ignoresSafeArea()
            }
            .fullScreenCover(item: $siteBrowser) { target in
                SiteBrowser(target: target) { saved in
                    // Another article saved on the way goes to the library.
                    if saved.id == target.recordID { reloadAfterCapture() }
                }
                .environment(\.palette, palette)
                .preferredColorScheme(palette.colorScheme)
            }
            .alert("Couldn’t sign in", isPresented: Binding(get: { signInError != nil }, set: { if !$0 { signInError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(signInError ?? "")
            }
            .alert("Who’s it from?", isPresented: $namingSender) {
                TextField("Your name", text: $senderName)
                    .textContentType(.givenName)
                Button("Continue") {
                    settings.shareName = senderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    share()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Spine puts the article and its notes on a web page that anyone with the link can read. Your name shows at the top. You can leave it empty.")
            }
            .alert("Stop sharing?", isPresented: $confirmingStop) {
                Button("Stop sharing", role: .destructive) { stopSharing() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The link stops working for everyone you sent it to.")
            }
    }

    private func withNavigationObservers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: openTaskID, initial: true) { open() }
            .onAppear { open() }
            .task(id: retrying) { await holdWhileTrying() }
            .onChange(of: id) {
                retrying = false
                reopenChatAfterSignIn = false
                bookOpenFailed = false
                if record?.isBook != true, let panel, CompanionTab.selected(panel, isBook: false) == nil { self.panel = nil }
                if case .footnote = panel { panel = nil }
                if case .regroup = panel { panel = nil }
            }
            .onChange(of: isSidebarVisible) { _, visible in
                // Opening the Library sidebar replaces the left pane cleanly instead of
                // promoting an open companion pane into a surprise modal sheet.
                if visible, panel != nil {
                    panel = nil
                }
            }
            .onChange(of: latestGeometry.isWideCanvas) {
                // Dismiss Appearance cleanly when crossing compact ↔ wide so `.sheet` and `.popover`
                // never collide in the same frame during a fold, unfold, or sidebar toggle.
                if showingAppearance { showingAppearance = false }
            }
            .onChange(of: controller.editionRevision) {
                session.close()
                open()
            }
            .onChange(of: controller.footnote) { _, note in
                guard let note else { return }
                if !latestGeometry.isBookCanvas || isSidebarVisible { showingAppearance = false }
                withAnimation(.spring(duration: 0.36, bounce: 0.08)) { panel = .footnote(note) }
                controller.footnote = nil
            }
            .onChange(of: controller.pendingAsk) { _, passage in
                guard let passage else { return }
                controller.pendingAsk = nil
                ask(about: passage)
            }
            .onChange(of: panel) { _, next in
                if next == .chat { tabbedSheet = true } else if next == nil { tabbedSheet = false }
                // Back in the chat already, or gone somewhere else meanwhile.
                if next != nil { reopenChatAfterSignIn = false }
            }
            .onChange(of: controller.regroup) { _, choice in
                guard let choice else { return }
                if !latestGeometry.isBookCanvas || isSidebarVisible { showingAppearance = false }
                withAnimation(.spring(duration: 0.36, bounce: 0.08)) { panel = .regroup(choice) }
                controller.regroup = nil
            }
            .onChange(of: controller.chapterBoundaryEvent?.token) {
                guard let event = controller.chapterBoundaryEvent else { return }
                if event.trigger == "link" { navigate(.chapter(event.direction)) }
                else { navigate(.turn(event.direction == "next" ? 1 : -1, boundary: true)) }
            }
            .onChange(of: controller.signInRequestToken) { _, token in
                guard token != nil else { return }
                controller.signInRequestToken = nil
                openSiteBrowser()
            }
            .onChange(of: session.shown && session.wantsShare == id, initial: true) { _, wanted in
                guard wanted else { return }
                session.wantsShare = nil
                share()
            }
    }

    private func withStateObservers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: BookMapRunner.shared.state(for: id)) { _, state in
                if state == .ready, controller.articleID == id { controller.updateBookContext() }
            }
            .onChange(of: record?.bookMode) {
                if controller.articleID == id, record?.bookMode != controller.bookMode { controller.updateBookContext() }
            }
            .onChange(of: [consent, bookMapConsent, settings.autoRead, account.planRefused]) {
                if controller.isBook {
                    controller.send("access", access)
                    startMapIfNeeded()
                }
            }
            .task(id: controller.currentChapterID) {
                guard controller.isBook else { return }
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                if controller.articleID == id { controller.prepareNextChapter() }
            }
            .onChange(of: controller.requestedPanel) { _, requested in
                guard let requested else { return }
                controller.requestedPanel = nil
                switch requested {
                case "contents":
                    togglePanel(.contents)
                case "notes":
                    togglePanel(.notes)
                case "escape":
                    if showingAppearance {
                        showingAppearance = false
                    } else if panel != nil {
                        withAnimation(.spring(duration: 0.36, bounce: 0.08)) { panel = nil }
                    }
                default:
                    break
                }
            }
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
                startMapIfNeeded()
                controller.send("access", access)
            }
            .onChange(of: phase) {
                if phase != .active { controller.send("save") }
            }
            .onChange(of: ChatGPTWelcome.shared.showing) { before, now in
                // OpenAI's notice came first: the chat follows once it has gone.
                if before == .app, now == nil { reopenChat(after: Self.sheetGone) }
            }
    }

    // MARK: Adaptive Bindings & Detents

    private var wideAppearanceBinding: Binding<Bool> {
        Binding(
            get: { showingAppearance && latestGeometry.isWideCanvas },
            set: { next in
                if next {
                    if !latestGeometry.isBookCanvas || isSidebarVisible { panel = nil }
                    showingAppearance = true
                } else if latestGeometry.isWideCanvas {
                    showingAppearance = false
                }
            }
        )
    }

    private var compactSheetBinding: Binding<CompactSheet?> {
        Binding(
            get: {
                if showingSettings { return .settings }
                if showingAppearance, !latestGeometry.isWideCanvas {
                    return .appearance
                }
                if let panel, !showsCompanionPane(latestGeometry) {
                    // Keep the same sheet alive when moving between book tabs.
                    if controller.isBook, CompanionTab.selected(panel, isBook: true) != nil { return .panel(.bookMap) }
                    if tabbedSheet, CompanionTab.selected(panel, isBook: false) != nil { return .panel(.chat) }
                    return .panel(panel)
                }
                return nil
            },
            set: { next in
                showingSettings = next == .settings
                switch next {
                case .settings:
                    showingAppearance = false
                case .appearance:
                    panel = nil
                    showingAppearance = true
                case .panel(let target):
                    showingAppearance = false
                    panel = target
                case nil:
                    if showingAppearance, !latestGeometry.isWideCanvas {
                        showingAppearance = false
                    }
                    if panel != nil, !showsCompanionPane(latestGeometry) {
                        panel = nil
                    }
                }
            }
        )
    }

    @ViewBuilder
    private func compactSheetContent(_ activeSheet: CompactSheet) -> some View {
        switch activeSheet {
        case .settings:
            SettingsView()
        case .appearance:
            AppearanceSheet(
                showCompactLayout: true,
                inPopover: false
            )
            .presentationDetents(appearanceDetents)
            .presentationBackgroundInteraction(.enabled(upThrough: appearanceInteractionDetent))
            .presentationDragIndicator(.visible)
        case .panel(let activePanel):
            modalPanelSheet(activePanel)
        }
    }

    private var appearanceDetents: Set<PresentationDetent> {
        if type.isAccessibilitySize { return [.medium, .large] }
        if latestGeometry.isCompactHeight { return [.height(336), .medium] }
        return [.height(356)]
    }

    private var appearanceInteractionDetent: PresentationDetent {
        if type.isAccessibilitySize { return .medium }
        return latestGeometry.isCompactHeight ? .height(336) : .height(356)
    }

    // MARK: View-Local Layout & Safe Areas

    private struct LayoutTrigger: Equatable {
        let size: CGSize
        let safeArea: EdgeInsets
        let horizontal: UserInterfaceSizeClass?
        let vertical: UserInterfaceSizeClass?
        let duoLayout: DuoReadingMode
        let compactLayout: DuoReadingMode
        let companionOpen: Bool
        let sidebarVisible: Bool
        let isOpen: Bool
    }

    private func syncLayout(proxy: GeometryProxy, geometry: DuoGeometry, companionOpen: Bool) {
        guard geometry.size.width >= 100, geometry.size.height >= 100 else { return }
        let resized = abs(geometry.size.width - lastContainerSize.width) > 1
            || abs(geometry.size.height - lastContainerSize.height) > 1
        let railChanged = abs(proxy.safeAreaInsets.leading - stableLeadingSafe) > 1
            || abs(proxy.safeAreaInsets.trailing - stableTrailingSafe) > 1
        let isFirst = lastContainerSize == .zero

        stableLeadingSafe = proxy.safeAreaInsets.leading
        stableTrailingSafe = proxy.safeAreaInsets.trailing

        if !controller.chromeHidden {
            // While chrome is visible, `proxy.safeAreaInsets.top` already includes the
            // navigation bar height; cache the resolved top inset so hiding chrome never
            // double-counts the 44 pt nav bar or shifts the page.
            stableTopInset = max(proxy.safeAreaInsets.top, 64) + 4
            stableBottomSafe = bottomSafe(proxy)
        } else if resized || railChanged || isFirst {
            // Fresh resize/fold while chrome is hidden: `proxy.safeAreaInsets.top` excludes
            // the hidden 44 pt nav bar, so reserve room for it once.
            stableTopInset = max(proxy.safeAreaInsets.top, 20) + 44 + 4
            stableBottomSafe = bottomSafe(proxy)
        }

        lastContainerSize = geometry.size
        latestGeometry = geometry

        let chromeInsets = EdgeInsets(
            top: geometry.isLateralChrome ? max(proxy.safeAreaInsets.top, 12) : stableTopInset,
            // Beside the companion pane, the page starts at the fold, clear of a leading bar.
            leading: companionOpen ? 0 : stableLeadingSafe,
            bottom: geometry.pageBottomInset(safeBottom: stableBottomSafe),
            trailing: stableTrailingSafe
        )
        insets = chromeInsets

        let effectiveMode = geometry.effectiveReadingMode(
            preferred: settings.duoLayout,
            compact: settings.compactLayout,
            hasCompanionPanel: companionOpen,
            sidebarVisible: isSidebarVisible
        )
        let webLayout = geometry.webLayout(insets: chromeInsets, mode: effectiveMode)
        latestWebLayout = webLayout

        if controller.isOpen {
            controller.setLayout(webLayout)
        }
    }

    /// The page keeps its foot while a question is typed over it: `proxy` counts the
    /// keyboard as safe area, the window doesn't. A margin note is typed on the page
    /// itself, so there the page still makes room.
    private func bottomSafe(_ proxy: GeometryProxy) -> CGFloat {
        let bottom = proxy.safeAreaInsets.bottom
        let webView = controller.webView
        guard let window = webView.window, !webView.holdsFirstResponder else { return bottom }
        return min(bottom, window.safeAreaInsets.bottom)
    }

    // MARK: Opening

    private var access: [String: Any] {
        ["ready": account.signedIn, "consent": account.signedIn && !account.planRefused && AppGroup.defaults.bool(forKey: "consent"),
         "bookMapConsent": AppGroup.defaults.bool(forKey: "bookMapConsent"), "autoRead": settings.autoRead]
    }

    private func open() {
        let articleID = id
        session.requestOpen(articleID) { stillCurrent in
            guard stillCurrent() else { return }
            guard let record = library.record(articleID), record.state == .ready, !controller.isOpen else { return }
            library.opened(record.id)
            if record.isBook {
                bookOpenFailed = false
                let saved = library.position(id)
                guard let manifest = library.bookManifest(id), !manifest.chapters.isEmpty else {
                    bookOpenFailed = true
                    return
                }
                let index = manifest.chapters.firstIndex { $0.id == saved?["chapter"] as? String } ?? 0
                let opened = await controller.openBookChapter(record, manifest: manifest, index: index,
                    position: saved, settings: settings.web(scheme), access: access, insets: insets, layout: latestWebLayout)
                guard stillCurrent() else { return }
                guard opened else { bookOpenFailed = true; return }
                withAnimation(.easeOut(duration: 0.3)) { session.shown = true }
                startMapIfNeeded()
                #if DEBUG
                if let name = UserDefaults.standard.string(forKey: "SpineSheet"),
                   let tab = CompanionTab.options(isBook: true).first(where: { $0.panel.id == name }) {
                    panel = tab.panel
                }
                #endif
                return
            }
            guard let content = library.content(record.id) else { return }
            let words = await controller.open(
                record,
                content: content,
                notes: library.notes(record.id),
                position: library.position(record.id),
                settings: settings.web(scheme),
                access: access,
                insets: insets,
                layout: latestWebLayout
            )
            guard stillCurrent() else { return }
            // The reader counts the piece itself, without its notes and references.
            if let words, words != record.words { library.update(record.id) { $0.words = words } }
            if let next = upNext {
                // The card shows its source line as it comes, so the line goes
                // whole: "Noahpinion · 1 min left" for a piece already begun.
                let line = [next.source, next.readingTime(at: speeds.effectiveWPM(for: next.url))].compactMap { $0 }.joined(separator: " · ")
                controller.send("upNext", ["title": next.title, "source": line])
                let activeController = session.controller
                controller.onNext = { [weak activeController] in
                    library.savePosition(record.id, n: nil, ratio: 1, preview: activeController?.shownPreview)
                    openArticle(next.id)
                }
            }
            withAnimation(.easeOut(duration: 0.3)) { session.shown = true }
            #if DEBUG
            if let ratio = UserDefaults.standard.object(forKey: "SpineScroll") as? String, let value = Double(ratio) {
                try? await Task.sleep(for: .milliseconds(600))
                guard stillCurrent() else { return }
                await controller.command("scrollRatio", ["ratio": value])
            }
            if let name = UserDefaults.standard.string(forKey: "SpineSheet"), let opened = ReaderSheet(rawValue: name) {
                try? await Task.sleep(for: .milliseconds(900))
                guard stillCurrent() else { return }
                switch opened {
                case .appearance: showingAppearance = true
                case .notes: panel = .notes
                case .contents: panel = .contents
                case .chat: panel = .chat
                }
            }
            #endif
        }
    }

    private func startMapIfNeeded() {
        guard controller.isBook, controller.articleID == id, record?.hasBookMap != true else { return }
        BookMapRunner.shared.startAutomatically(bookID: id)
    }

    private func navigate(_ destination: BookDestination) {
        guard let manifest = controller.manifest, let record, controller.articleID == id else { return }
        let covered = panel != nil && !showsCompanionPane(latestGeometry)
        let start = ContinuousClock.now
        closeSheet()
        session.requestChapter(id) {
            // Flush the reader’s debounced position before capturing the bookmark.
            await controller.command("save")
            guard !Task.isCancelled, let origin = controller.currentPlace else { return }
            var restore: BookPlace?
            var sentence: Int?
            var end = false
            var remember = false
            let index: Int
            switch destination {
            case .turn(let step, let boundary):
                index = origin.chapterIndex + step
                end = step < 0
                // A single spread has no scroll distance. Crossing its far
                // edge is still a completion, unlike skipping via the menu.
                if boundary && step > 0 && origin.ratio <= ArticleRecord.end {
                    library.saveChapterProgress(id, chapterId: origin.chapterId, ratio: 1, finished: true, lens: nil)
                }
            case .back:
                guard let target = controller.jumpBackStack.last else { return }
                restore = target
                index = target.chapterIndex
            case .section(let section):
                controller.remember(origin)
                controller.send("jump", ["index": section])
                return
            case .chapter(let chapter, let n):
                guard let offset = manifest.chapters.firstIndex(where: { $0.id == chapter }) else { return }
                index = offset
                sentence = n
                remember = true
                if origin.chapterId == chapter {
                    controller.remember(origin)
                    if let n {
                        if covered { try? await Task.sleep(until: start + Self.sheetGone) }
                        guard !Task.isCancelled else { return }
                        controller.jumpToSentence(n)
                    } else { controller.send("top") }
                    return
                }
            }
            guard manifest.chapters.indices.contains(index) else { return }
            let opened = await controller.openBookChapter(record, manifest: manifest, index: index,
                position: restore?.position, startAtEnd: end, settings: settings.web(scheme), access: access,
                insets: insets, layout: latestWebLayout)
            guard !Task.isCancelled else { return }
            guard opened else {
                controller.showToast(Toast(message: "Couldn’t open this chapter."))
                return
            }
            if restore != nil { _ = controller.jumpBackStack.popLast() }
            if remember { controller.remember(origin) }
            if let sentence {
                if covered { try? await Task.sleep(until: start + Self.sheetGone) }
                guard !Task.isCancelled else { return }
                controller.jumpToSentence(sentence)
            }
            Haptics.tap("light")
        }
    }

    // MARK: Toolbar & Chrome

    /// Whether Settings is in the … menu instead of the bar, where on a phone
    /// the time left needs the room.
    private var settingsInMenu: Bool { !latestGeometry.isWideCanvas }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if !isSidebarVisible && !settingsInMenu {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    showingAppearance = false
                    showingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
                .help("Settings")
                .keyboardShortcut(",", modifiers: .command)
            }
        }
        ToolbarItem(placement: .principal) {
            // How long is left once past the title. Hidden on the full unfolded book canvas
            // (where the center nav bar sits over the vertical hinge and SpineUtilityPill
            // holds the live folio/time + Contents toggle in the bottom-left thumb zone).
            if (!latestGeometry.isBookCanvas || isSidebarVisible) && (controller.isBook || controller.pastTitle || controller.spread.active) {
                let status = principalStatus
                Button { togglePanel(.contents) } label: {
                    ViewThatFits(in: .horizontal) {
                        Text(status.shown).fixedSize()
                        if controller.isBook {
                            Text("Ch. \(controller.currentChapterIndex + 1) · \(Int((controller.bookRatio * 100).rounded()))%").fixedSize()
                            Text("Ch. \(controller.currentChapterIndex + 1)").minimumScaleFactor(0.75)
                        } else {
                            // Large text on a small phone leaves it little
                            // room: “15 min”, then “15m”.
                            if status.shown.hasSuffix(" min left") {
                                Text(status.shown.dropLast(5)).fixedSize()
                                Text("\(status.shown.dropLast(9))m").fixedSize()
                            } else if controller.meter.finished {
                                Image(systemName: "checkmark")
                            } else {
                                Text(status.shown).minimumScaleFactor(0.6)
                            }
                        }
                    }
                        .lineLimit(1)
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.ink2)
                        .contentTransition(.numericText())
                        .padding(.horizontal, settingsInMenu ? 0 : 10)
                        .frame(minHeight: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(status.spoken). Contents")
                // A bar, like iOS's own: it grows only so far, and at the
                // accessibility sizes a long press shows it large instead.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityShowsLargeContentViewer()
                .transition(.opacity.combined(with: .offset(y: 6)))
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { toggleAppearance() } label: {
                Text("Aa").font(.serif(19, weight: .medium))
            }
            .accessibilityLabel("Appearance")
            .popover(isPresented: wideAppearanceBinding, arrowEdge: .top) {
                AppearanceSheet(
                    showDuoLayout: latestGeometry.isBookCanvas && !isSidebarVisible,
                    showCompactLayout: !latestGeometry.isBookCanvas,
                    showWidth: latestGeometry.isWideCanvas && !isBookSpreadActive(latestGeometry),
                    inPopover: true
                )
                .frame(width: 340)
                .environment(\.palette, palette)
                .preferredColorScheme(palette.colorScheme)
            }

            Button { togglePanel(.notes) } label: {
                Image(systemName: "sparkles")
                    .symbolEffect(.pulse, options: .repeating, isActive: controller.ai.working)
            }
            .accessibilityLabel("Reading notes")
            shareButton
            moreMenu
        }
    }

    /// Shares the article as a Spine link.
    @ViewBuilder
    private var shareButton: some View {
        if let record, !record.isBook {
            Button { share() } label: {
                if sharing == nil { Image(systemName: "square.and.arrow.up") } else { ProgressView() }
            }
            .accessibilityLabel(sharing == nil ? "Share" : "Stop making the link")
            .disabled(record.state != .ready)
        }
    }

    private var principalStatus: (shown: String, spoken: String) {
        if controller.isBook {
            return Self.bookStatus(index: controller.currentChapterIndex, ratio: controller.bookRatio,
                                   meter: controller.meter, spread: controller.spread)
        }
        if controller.spread.active, !controller.spread.folioLabel.isEmpty {
            return (controller.spread.folioLabel, controller.spread.spokenFolio)
        }
        return Self.timeLeft(controller.meter, preview: record?.isPreview == true)
    }

    static func bookStatus(index: Int, ratio: Double, meter: Meter, spread: SpreadState) -> (shown: String, spoken: String) {
        let chapter = index + 1
        if !spread.folioLabel.isEmpty {
            return ("Ch. \(chapter) · \(spread.folioLabel)", "Chapter \(chapter). \(spread.spokenFolio)")
        }
        let percent = Int((min(1, max(0, ratio)) * 100).rounded())
        let detail = meter.finished ? "End of chapter" : meter.left > 0 ? "\(meter.left) min left" : ""
        let spoken = meter.finished ? "End of chapter" : meter.left > 0 ? "\(Minutes.spoken(meter.left)) left" : ""
        return (["Ch. \(chapter)", detail, "\(percent)%"].filter { !$0.isEmpty }.joined(separator: " · "),
                ["Chapter \(chapter)", spoken, "\(percent) percent of book"].filter { !$0.isEmpty }.joined(separator: ". "))
    }

    private var utilityStatus: (shown: String, spoken: String) {
        if controller.isBook { return principalStatus }
        if controller.spread.active, !controller.spread.folioLabel.isEmpty {
            return (controller.spread.folioLabel, controller.spread.spokenFolio)
        }
        if !controller.meter.finished, controller.meter.left == 0, controller.meter.fraction == 0,
           let record, let minutes = record.minutes(at: speeds.effectiveWPM(for: record.url)) {
            return ("\(minutes) min", Minutes.spoken(minutes))
        }
        return Self.timeLeft(controller.meter, preview: record?.isPreview == true)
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
            if controller.isBook {
                Button { togglePanel(.bookMap) } label: { Label("Book Map", systemImage: "map") }
                    .keyboardShortcut("m", modifiers: [])
                Button { togglePanel(.search) } label: { Label("Search book", systemImage: "magnifyingglass") }
                    .keyboardShortcut("f", modifiers: .command)
                Button { togglePanel(.highlights) } label: { Label("Highlights & notes", systemImage: "highlighter") }
                Button { navigate(.turn(-1)) } label: { Label("Previous chapter", systemImage: "chevron.left") }
                    .keyboardShortcut("[", modifiers: .shift)
                    .disabled(controller.currentChapterIndex == 0)
                Button { navigate(.turn(1)) } label: { Label("Next chapter", systemImage: "chevron.right") }
                    .keyboardShortcut("]", modifiers: .shift)
                    .disabled(controller.currentChapterIndex + 1 >= controller.chapterCount)
            }
            Button { togglePanel(.contents) } label: { Label("Contents", systemImage: "list.bullet") }
            if latestGeometry.isBookCanvas, !isSidebarVisible {
                Button { toggleDuoLayout() } label: {
                    Label(
                        settings.duoLayout == .book ? "Continuous scroll" : "Book spread",
                        systemImage: settings.duoLayout == .book ? DuoReadingMode.scroll.symbol : DuoReadingMode.book.symbol
                    )
                }
            }
            if !controller.isBook, let record {
                ShareLink(item: record.url, subject: Text(record.title)) {
                    Label("Share the original link", systemImage: "link")
                }
                if library.links[id] != nil {
                    Button { confirmingStop = true } label: { Label("Stop sharing", systemImage: "xmark.circle") }
                }
            }
            Section("Copy") {
                Button { copy("supercut", "Supercut copied") } label: { Label("Copy the supercut", systemImage: "scissors") }
                    .disabled(controller.lenses[.supercut]?.minutes == nil)
                Button { copy("outline", "Outline copied") } label: { Label("Copy the outline", systemImage: "list.bullet.indent") }
                    .disabled(controller.lenses[.outline]?.minutes == nil)
                if controller.isBook {
                    Button { copy("book", "Book note copied") } label: { Label("Copy book note", systemImage: "doc.text") }
                } else {
                    Button { copy("article", "Article copied") } label: { Label("Copy as Markdown", systemImage: "doc.text") }
                }
            }
            Button { saveToObsidian() } label: { Label("Save to Obsidian", systemImage: "diamond") }
            if settingsInMenu {
                Button { showingSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                    .keyboardShortcut(",", modifiers: .command)
            }
            if !controller.isBook, let record {
                Button { openSiteBrowser() } label: {
                    Label(
                        record.isPreview ? "Sign in to read full piece" : "Open in Spine browser",
                        systemImage: record.isPreview ? "person.crop.circle.badge.checkmark" : "globe"
                    )
                }
                Button { controller.link = record.url } label: { Label("Open the original", systemImage: "safari") }
            }
        } label: {
            // A named label, not a label added outside the menu: the menu's
            // own button takes its name from here.
            Label("More", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
        }
    }

    private func toggleAppearance() {
        if !showingAppearance, !latestGeometry.isBookCanvas || isSidebarVisible {
            panel = nil
        }
        showingAppearance.toggle()
    }

    private func togglePanel(_ target: ReaderPanel) {
        if !latestGeometry.isBookCanvas || isSidebarVisible {
            showingAppearance = false
        }
        withAnimation(.spring(duration: 0.36, bounce: 0.08)) {
            if panel == target, latestGeometry.isBookCanvas, !isSidebarVisible {
                panel = nil
            } else {
                panel = target
            }
        }
        if latestGeometry.isBookCanvas { Haptics.selection() }
    }

    /// Opens the chat with a passage in hand, or hands it to the one open.
    private func ask(about passage: ChatPassage) {
        BookChatSession.of(id).attach(passage)
        if !latestGeometry.isBookCanvas || isSidebarVisible { showingAppearance = false }
        guard panel != .chat else { return }
        withAnimation(.spring(duration: 0.36, bounce: 0.08)) { panel = .chat }
    }

    /// How long a sheet takes to leave the page. A flash on a sentence would be
    /// over before then.
    private static let sheetGone = Duration.milliseconds(280)

    /// A sheet gets out of the way of the page. A pane beside it stays.
    private func closeSheet() {
        if !showsCompanionPane(latestGeometry) { panel = nil }
    }

    /// From a quoted passage in an article's chat back to its sentence.
    private func jump(to sentence: Int) {
        let covered = !showsCompanionPane(latestGeometry)
        closeSheet()
        Task {
            if covered { try? await Task.sleep(for: Self.sheetGone) }
            guard controller.articleID == id else { return }
            controller.jumpToSentence(sentence)
        }
    }

    private func toggleDuoLayout() {
        withAnimation(.spring(duration: 0.35, bounce: 0.1)) {
            settings.duoLayout = settings.duoLayout == .book ? .scroll : .book
        }
    }

    /// Paper behind the top controls, then a short fade, so text never runs
    /// under the buttons or the status bar. Hidden when lateral chrome moves
    /// system bars to the side rail on Duo's outer screen, and while pages turn:
    /// their text keeps clear by itself, and a curling page rises the whole height.
    @ViewBuilder
    private func topShade(_ proxy: GeometryProxy, geometry: DuoGeometry) -> some View {
        if !geometry.isLateralChrome {
            let solid: CGFloat = controller.chromeHidden
                ? proxy.safeAreaInsets.top
                : (max(proxy.safeAreaInsets.top, 64) + 2)
            let fade: CGFloat = controller.chromeHidden ? 14 : 22
            if solid + fade > 0 {
                LinearGradient(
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
                .opacity(session.shown && !controller.spread.active ? 1 : 0)
                .animation(.spring(duration: 0.38, bounce: 0.05), value: controller.chromeHidden)
            }
        }
    }

    /// A soft fade under the lenses, so they sit on paper, not on a line of text.
    private func bottomShade(_ geometry: DuoGeometry) -> some View {
        LinearGradient(
            stops: [
                .init(color: palette.bg.opacity(0), location: 0),
                .init(color: palette.bg.opacity(0.94), location: 0.62),
                .init(color: palette.bg, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: geometry.bottomShadeHeight)
        // Down to the edge of the screen. Ignoring the safe area doesn't move a view
        // of a fixed height, and a line of text showed again under the lenses.
        .padding(.bottom, -geometry.safeArea.bottom)
        .allowsHitTesting(false)
        .opacity(session.shown && !controller.chromeHidden && !controller.spread.active ? 1 : 0)
        .animation(.easeInOut(duration: 0.3), value: controller.chromeHidden)
    }

    // MARK: Bottom Chrome (Compact, Book Spread Two-Thumb, and Companion Split)

    @ViewBuilder
    private func bottomChrome(
        _ proxy: GeometryProxy,
        geometry: DuoGeometry,
        companionOpen: Bool
    ) -> some View {
        let bottomPadding = geometry.chromeBottomPadding
        if geometry.isBookCanvas && !isSidebarVisible {
            if companionOpen {
                // Companion Split open: keep bottom chrome cleanly aligned with the
                // right article pane (hinge-cleared on Duo, centered under prose on iPad).
                let rightWidth = max(0, proxy.size.width - geometry.companionWidth)
                let centerInPane = rightWidth > 540
                let dockMax = min(centerInPane ? 420 : 400, max(240, rightWidth - 40))
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    VStack(spacing: 10) {
                        toastOverlay
                            .frame(maxWidth: dockMax)
                        chromeDock(
                            compactHeight: geometry.isCompactHeight,
                            lensMaxWidth: dockMax,
                            statusMaxWidth: min(440, max(240, rightWidth - 40)),
                            horizontalPadding: 0
                        )
                    }
                    .padding(.leading, centerInPane ? 20 : 24)
                    .padding(.trailing, centerInPane ? 20 : DuoGeometry.chromeCornerInset)
                    .frame(width: rightWidth)
                }
                .padding(.bottom, bottomPadding)
                .animation(.spring(duration: 0.4, bounce: 0.12), value: controller.ai)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            } else {
                // Full Book Canvas: hinge/gutter-cleared two-thumb layout.
                // Bottom-left holds the Spine Utility Pill; bottom-right holds Toast + Status + LensBar.
                let statusInfo = utilityStatus
                ZStack(alignment: .bottom) {
                    HStack(alignment: .bottom, spacing: 0) {
                        if session.shown {
                            SpineUtilityPill(
                                status: statusInfo.shown,
                                spokenStatus: statusInfo.spoken,
                                layoutMode: settings.duoLayout,
                                compactHeight: geometry.isCompactHeight,
                                onOpenContents: { togglePanel(.contents) },
                                onToggleLayout: { toggleDuoLayout() }
                            )
                            .frame(maxWidth: geometry.utilityPillMaxWidth, alignment: .leading)
                            .padding(.leading, DuoGeometry.chromeCornerInset)
                            .offset(y: controller.chromeHidden ? 220 : 0)
                            .opacity(controller.chromeHidden ? 0 : 1)
                        }
                        Spacer(minLength: 0)
                        VStack(alignment: .trailing, spacing: 10) {
                            toastOverlay
                            VStack(alignment: .trailing, spacing: 10) {
                                if session.shown {
                                    ReaderStatus(
                                        ai: controller.ai,
                                        signingIn: account.signingIn,
                                        isBook: controller.isBook,
                                        quiet: onboardLater || controller.meter.fraction > 0.9,
                                        lapsed: account.lapsed,
                                        maxWidth: geometry.statusCardMaxWidth,
                                        onSignIn: signIn,
                                        onRead: { force in controller.send("read", ["force": force]) },
                                        onConsent: agree,
                                        onLater: { onboardLater = true }
                                    )
                                    .id(id)
                                    lensDock(compactHeight: geometry.isCompactHeight)
                                        .frame(maxWidth: geometry.paneMaxChromeWidth)
                                }
                            }
                            .offset(y: controller.chromeHidden ? 220 : 0)
                            .opacity(controller.chromeHidden ? 0 : 1)
                        }
                        .frame(maxWidth: geometry.statusCardMaxWidth, alignment: .trailing)
                        .padding(.trailing, DuoGeometry.chromeCornerInset)
                    }
                }
                .padding(.bottom, bottomPadding)
                .animation(.spring(duration: 0.4, bounce: 0.12), value: controller.ai)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
        } else {
            // Standard compact iPhone, Duo outer screen, Split View pane, or upright portrait.
            VStack(spacing: 10) {
                toastOverlay
                chromeDock(
                    compactHeight: geometry.isCompactHeight,
                    lensMaxWidth: 420,
                    statusMaxWidth: 440,
                    horizontalPadding: 14
                )
            }
            .padding(.bottom, bottomPadding)
            .animation(.spring(duration: 0.4, bounce: 0.12), value: controller.ai)
            // The card and the toast float over the page: past the first
            // accessibility size they'd cover it, and the card's buttons would
            // fall off the screen.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let place = controller.jumpBackStack.last, !controller.chromeHidden {
            HStack(spacing: 0) {
                Button { navigate(.back) } label: {
                    Label("Return to Ch. \(place.chapterIndex + 1)", systemImage: "arrow.uturn.backward")
                        .padding(.leading, 14).frame(minHeight: 44)
                }
                .accessibilityHint(place.chapterTitle)
                Button { controller.jumpBackStack.removeAll() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.accessibilityLabel("Dismiss return history")
            }
            .font(.footnote.weight(.medium)).foregroundStyle(palette.ink)
            .buttonStyle(PressStyle()).glassEffect(.regular, in: .capsule)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        if let toast = controller.toast {
            ToastView(toast: toast) { action in
                if action == "top" { controller.send("top") }
                controller.toast = nil
            }
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    /// The lenses, and beside them, under the thumb, the chat.
    private func lensDock(compactHeight: Bool) -> some View {
        HStack(spacing: 8) {
            LensBar(
                lens: controller.lens,
                info: controller.lenses,
                compactHeight: compactHeight,
                onSelect: { lens in controller.setLens(lens) },
                onUnavailable: { _ in togglePanel(.notes) },
                onXray: { on in controller.send("xray", ["on": on]) }
            )
            ChatDockButton(
                id: id,
                isBook: controller.isBook,
                open: panel == .chat,
                compactHeight: compactHeight
            ) { togglePanel(.chat) }
            .disabled(record?.state != .ready || (record?.isBook == true && !controller.isBook))
        }
    }

    private func chromeDock(
        compactHeight: Bool,
        lensMaxWidth: CGFloat,
        statusMaxWidth: CGFloat,
        horizontalPadding: CGFloat
    ) -> some View {
        VStack(spacing: 10) {
            if session.shown {
                ReaderStatus(
                    ai: controller.ai,
                    signingIn: account.signingIn,
                    isBook: controller.isBook,
                    // At the end of a piece, the next one matters more than the card.
                    quiet: onboardLater || controller.meter.fraction > 0.9,
                    lapsed: account.lapsed,
                    maxWidth: statusMaxWidth,
                    onSignIn: signIn,
                    onRead: { force in controller.send("read", ["force": force]) },
                    onConsent: agree,
                    onLater: { onboardLater = true }
                )
                .id(id)
                .padding(.horizontal, horizontalPadding > 0 ? 16 : 0)
                lensDock(compactHeight: compactHeight)
                    // The chat button and its gap come on top of the lenses' own width.
                    .frame(maxWidth: lensMaxWidth + 62)
                    .padding(.horizontal, horizontalPadding)
            }
        }
        .offset(y: controller.chromeHidden ? 220 : 0)
        .opacity(controller.chromeHidden ? 0 : 1)
    }

    // MARK: Companion Split Pane ("The Spine")

    private func companionPane(_ activePanel: ReaderPanel, geometry: DuoGeometry) -> some View {
        VStack(spacing: 0) {
            companionHeader(activePanel)
                .padding(.top, 8)
                .padding(.leading, 22)
                .padding(.trailing, 24)
                .padding(.bottom, 12)

            Rectangle()
                .fill(palette.line.opacity(0.6))
                .frame(height: 0.5)

            Group {
                switch activePanel {
                case .chat:
                    // Beside the page, the composer lines up with the lens dock.
                    chatPanel(foot: showsCompanionPane(geometry) ? geometry.chromeBottomPadding : 10)
                case .bookMap, .highlights, .search:
                    bookPanel(activePanel)
                case .contents where controller.isBook:
                    bookPanel(activePanel)
                case .contents:
                    ContentsLoader(controller: controller, title: record?.title ?? "", embedded: true) { index in
                        closeSheet()
                        controller.send("jump", ["index": index])
                    } onTop: {
                        closeSheet()
                        controller.send("top")
                    }
                case .notes:
                    NotesSheet(
                        ai: controller.ai,
                        lens: controller.lens,
                        failure: record?.state == .failed ? record?.failureKind ?? .temporary : nil,
                        embedded: true,
                        bookController: controller.isBook ? controller : nil,
                        onSignIn: { closeSheet(); signIn() },
                        onRead: { force in closeSheet(); controller.send("read", ["force": force]) },
                        onConsent: { closeSheet(); agree() },
                        onStop: { controller.send("stop") },
                        onToggleAll: { closeSheet(); controller.send("toggleAll") }
                    )
                case .footnote(let note):
                    FootnoteSheet(note: note, embedded: true) {
                        var args: [String: Any] = ["anchor": note.anchor]
                        if let number = note.number { args["number"] = number }
                        controller.send("anchor", args)
                    }
                case .regroup(let choice):
                    RegroupSheet(choice: choice, embedded: true) { index in
                        controller.send("regroupPick", ["list": choice.list, "index": index])
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.surface.ignoresSafeArea())
    }

    /// The chat with a book needs its chapters; an article's needs only itself.
    @ViewBuilder
    private func chatPanel(foot: CGFloat) -> some View {
        if let record, !record.isBook || controller.manifest != nil {
            BookChatView(record: record, controller: controller, manifest: record.isBook ? controller.manifest : nil,
                         navigate: navigate, jump: jump(to:), signingIn: reopenChatAfterSignIn,
                         onSignIn: { reopenChatAfterSignIn = true; closeSheet(); signIn() },
                         onConsent: agree, onSettings: { showingSettings = true }, foot: foot)
                .id(record.id)
        }
    }

    @ViewBuilder
    private func bookPanel(_ target: ReaderPanel) -> some View {
        if let manifest = controller.manifest, let record {
            switch target {
            case .bookMap:
                BookMapView(record: record, controller: controller, manifest: manifest, navigate: navigate) {
                    togglePanel(.notes)
                }
            case .contents:
                BookContentsView(bookID: id, manifest: manifest, controller: controller, navigate: navigate)
            case .highlights:
                BookHighlightsView(bookID: id, manifest: manifest, controller: controller, navigate: navigate, onAsk: ask(about:))
            case .search:
                BookSearchView(bookID: id, manifest: manifest, navigate: navigate)
            default:
                EmptyView()
            }
        }
    }

    private func companionHeader(_ activePanel: ReaderPanel) -> some View {
        HStack(spacing: 8) {
            switch activePanel {
            case .bookMap, .contents, .chat, .highlights, .search, .notes:
                let book = controller.isBook
                let tabBinding = Binding<CompanionTab>(
                    get: { CompanionTab.selected(activePanel, isBook: book) ?? .notes },
                    set: { next in
                        withAnimation(.spring(duration: 0.3, bounce: 0.12)) { panel = next.panel }
                    }
                )
                SegmentRow(options: CompanionTab.options(isBook: book), selection: tabBinding, fitsNames: book) { tab in
                    Text(tab.rawValue).font(.footnote.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
                // Five tabs leave a book's less room to grow.
                .dynamicTypeSize(...(book ? DynamicTypeSize.xLarge : .xxxLarge))
                .frame(maxWidth: book ? .infinity : 300)
            case .footnote(let note):
                Text(note.label.isEmpty ? "Footnote" : "Footnote \(note.label)").kicker()
            case .regroup:
                Text("Group this list").kicker()
            }
            Spacer(minLength: 0)
            Button {
                Haptics.selection()
                withAnimation(.spring(duration: 0.36, bounce: 0.08)) { panel = nil }
            } label: {
                // A fixed size: the circle doesn't grow with the text.
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.ink2)
                    .frame(width: 32, height: 32)
                    .background(palette.secondaryFill, in: Circle())
                    .overlay(Circle().strokeBorder(palette.buttonHairline, lineWidth: 0.75))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            // The circle, not the room to tap around it, keeps to the margin.
            .padding(.horizontal, -6)
            .accessibilityLabel("Close panel")
        }
    }

    // MARK: Modal Sheets (Compact / Outer / Portrait)

    @ViewBuilder
    private func modalPanelSheet(_ activePanel: ReaderPanel) -> some View {
        switch activePanel {
        case .bookMap, .chat, .highlights, .search:
            companionPane(panel ?? activePanel, geometry: latestGeometry)
                .padding(.top, 12)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationBackground(palette.surface)
        case .notes:
            NotesSheet(
                ai: controller.ai,
                lens: controller.lens,
                failure: record?.state == .failed ? record?.failureKind ?? .temporary : nil,
                bookController: controller.isBook ? controller : nil,
                onSignIn: { self.panel = nil; signIn() },
                onRead: { force in self.panel = nil; controller.send("read", ["force": force]) },
                onConsent: { self.panel = nil; agree() },
                onStop: { controller.send("stop") },
                onToggleAll: { self.panel = nil; controller.send("toggleAll") }
            )
            // Tall enough, signed in, for “Ask ChatGPT to read again” whole
            // below the plan on standard iPhones, and taller on compact outer heights.
            .presentationDetents(
                type > .large
                    ? [.large]
                    : (latestGeometry.isCompactHeight ? [.fraction(0.85), .large] : [.fraction(0.72), .large])
            )
            .presentationDragIndicator(.visible)
        case .contents:
            ContentsLoader(controller: controller, title: record?.title ?? "") { index in
                self.panel = nil
                controller.send("jump", ["index": index])
            } onTop: {
                self.panel = nil
                controller.send("top")
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        case .footnote(let note):
            FootnoteSheet(note: note) {
                self.panel = nil
                var args: [String: Any] = ["anchor": note.anchor]
                if let number = note.number { args["number"] = number }
                controller.send("anchor", args)
            }
            .presentationDetents(
                latestGeometry.isCompactHeight
                    ? [.fraction(0.45), .medium, .large]
                    : [.fraction(0.32), .medium, .large]
            )
            .presentationBackground(palette.raised)
        case .regroup(let choice):
            RegroupSheet(choice: choice) { index in
                self.panel = nil
                controller.send("regroupPick", ["list": choice.list, "index": index])
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: Up Next & Placeholder

    /// What to read after this: the newest piece not read yet.
    private var upNext: ArticleRecord? {
        library.reading.first { !$0.isBook && $0.id != id && $0.state == .ready && !$0.previewRead }
    }

    /// The link is a PDF, by its address or by why it couldn't be read.
    private var isPDF: Bool {
        record?.url.pathExtension.lowercased() == "pdf" || record?.failure?.localizedCaseInsensitiveContains("PDF") == true
    }

    @ViewBuilder
    private var placeholder: some View {
        if bookOpenFailed {
            ContentUnavailableView {
                Label("Couldn’t open this book", systemImage: "book.closed")
            } description: {
                Text("The chapter is unavailable. Try again after syncing or import the book again.")
            } actions: {
                Button("Try again") { open() }
                    .buttonStyle(SpineButtonStyle(.primary))
            }
        } else if let record, record.state == .failed, !retrying {
            let kind = record.failureKind ?? .temporary
            let giftChallenge = kind == .signIn
                && SiteSession.isGiftLink(record.url)
                && record.failure?.contains("verify you’re human") == true
            VStack(spacing: 14) {
                Text(giftChallenge ? "Open gift link" : kind == .signIn ? "Sign in to read" : kind == .noArticle ? "No article here" : isPDF ? "Couldn’t open this PDF" : "Couldn’t open this page")
                    .font(.serif(28, weight: .semibold, relativeTo: .title))
                    .foregroundStyle(palette.ink)
                Text(record.failure ?? "Spine couldn’t find a piece of writing on this page.")
                    .font(.subheadline)
                    .foregroundStyle(palette.ink2)
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    if kind == .signIn {
                        Button(giftChallenge ? "Open gift link" : "Sign in to read") { openSiteBrowser(asGift: giftChallenge) }
                            .buttonStyle(SpineButtonStyle(.primary))
                        Button("Try again") { tryAgain(record.id) }
                            .buttonStyle(SpineButtonStyle(.secondary))
                    } else if kind == .temporary {
                        Button("Try again") { tryAgain(record.id) }
                            .buttonStyle(SpineButtonStyle(.primary))
                        Button("Open in Safari") { controller.link = record.url }
                            .buttonStyle(SpineButtonStyle(.secondary))
                    } else {
                        Button("Open in Safari") { controller.link = record.url }
                            .buttonStyle(SpineButtonStyle(.primary))
                        Button("Try again") { tryAgain(record.id) }
                            .buttonStyle(SpineButtonStyle(.secondary))
                    }
                }
                .padding(.top, 6)
                if kind == .signIn {
                    Button("Open in Safari") { controller.link = record.url }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(palette.ink2)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: 420)
            .padding(32)
        } else {
            VStack(spacing: 18) {
                SpineMark(waiting: true)
                    .frame(width: 52, height: 52)
                Text(record?.state == .finding || retrying ? (isPDF ? "Getting the PDF…" : "Finding the article…") : "Opening…")
                    .font(.serif(17, relativeTo: .body))
                    .foregroundStyle(palette.ink2)
            }
            .transition(.opacity)
        }
    }

    // MARK: Actions

    private func signIn() {
        if BookChatSession.of(id).attachedPassage != nil { reopenChatAfterSignIn = true }
        Task {
            do {
                AppGroup.defaults.set(true, forKey: "consent")
                try await account.signIn()
                let firstTime = !AppGroup.defaults.bool(forKey: "chatgptWelcomed")
                ChatGPTWelcome.shared.showIfFirst()
                // After the sign-in sheet has finished going away. The first
                // time, OpenAI's notice takes its place, and the chat waits.
                if !firstTime { reopenChat(after: .milliseconds(800)) }
            } catch SignInError.cancelled {
                // The reader closed the sheet.
                reopenChatAfterSignIn = false
            } catch {
                reopenChatAfterSignIn = false
                signInError = error.localizedDescription
            }
            controller.send("access", access)
        }
    }

    /// Back to the chat that signing in interrupted, unless the reader has
    /// opened something else, or another article, since.
    private func reopenChat(after delay: Duration) {
        guard reopenChatAfterSignIn else { return }
        let article = id
        Task {
            try? await Task.sleep(for: delay)
            guard reopenChatAfterSignIn, session.isCurrent(article) else { return }
            reopenChatAfterSignIn = false
            guard account.signedIn, panel != .chat else { return }
            showingAppearance = false
            withAnimation(.spring(duration: 0.36, bounce: 0.08)) { panel = .chat }
        }
    }

    private func tryAgain(_ id: String) {
        retrying = true
        library.find(id)
    }

    private func openSiteBrowser(asGift: Bool? = nil) {
        guard let record, !record.isBook else { return }
        siteBrowser = SiteBrowserTarget(
            url: record.url,
            recordID: record.id,
            previewWords: record.isPreview ? record.words : nil,
            siteName: record.site,
            isGiftLink: asGift
        )
    }

    private func reloadAfterCapture() {
        if session.activeID == id, controller.isOpen {
            session.close()
        }
        session.markPresentationIfNeeded(for: id)
        open()
    }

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

    private func agree() {
        AppGroup.defaults.set(true, forKey: "consent")
        controller.send("access", access)
    }

    /// Makes the article's Spine link and opens the share sheet with it. The
    /// first one asks who it's from. Tapped again on the way, it stops.
    private func share() {
        if let sharing { return sharing.cancel() }
        guard let name = settings.shareName else {
            senderName = account.name.split(separator: " ").first.map(String.init) ?? ""
            namingSender = true
            return
        }
        let article = id
        func say(_ message: String?, for seconds: Double = 5) {
            guard session.isCurrent(article) else { return }
            if let message { controller.showToast(Toast(message: message), for: seconds) } else { controller.toast = nil }
        }
        sharing = Task {
            defer { sharing = nil }
            do {
                guard try await notesSettled(article) else {
                    return say("The notes didn’t finish, so Spine made no link. Share again to send the article without them.", for: 7)
                }
                say("Making the link…", for: 30)
                let url = try await library.spineLink(article, from: name)
                guard session.isCurrent(article) else { return }
                say(nil)
                try await ShareSheet.show(url, subject: library.record(article)?.title ?? "")
            } catch is CancellationError {
                say(nil)
            } catch {
                say(error.localizedDescription)
            }
        }
    }

    /// Waits for notes ChatGPT is still writing, so a link never goes out
    /// ahead of them, and says whether they came. With none on their way, the
    /// article goes as it is.
    private func notesSettled(_ article: String) async throws -> Bool {
        let start = ContinuousClock.now
        var waited = false
        while controller.ai.working || (controller.ai.state == "idle" && ContinuousClock.now - start < .seconds(2)) {
            if controller.ai.working, !waited {
                waited = true
                controller.showToast(Toast(message: "Your link comes once the notes are ready."), for: 7)
            }
            try await Task.sleep(for: .milliseconds(200))
            guard session.isCurrent(article) else { throw CancellationError() }
        }
        return !waited || controller.ai.state == "ready"
    }

    private func stopSharing() {
        let article = id
        Task {
            var said = "Link deleted. It stops working within 2 minutes."
            do { try await library.stopSharing(article) } catch { said = error.localizedDescription }
            if session.isCurrent(article) { controller.showToast(Toast(message: said), for: 5) }
        }
    }

    private func copy(_ kind: String, _ message: String) {
        Task {
            let text = kind == "book" ? library.exportBookObsidianMarkdown(id) : await controller.exportText(kind)
            guard !text.isEmpty else { return }
            UIPasteboard.general.string = text
            Haptics.tap("success")
            controller.showToast(Toast(message: message))
        }
    }

    private func saveToObsidian() {
        Task {
            let note = record?.isBook == true ? library.exportBookObsidianMarkdown(id) : await controller.exportText("obsidian")
            guard !note.isEmpty else { return }
            let name = (record?.title ?? "Spine")
                .replacingOccurrences(of: "[\\\\/:*?\"<>|#^\\[\\]]", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            var parts = URLComponents(string: "obsidian://new")!
            parts.queryItems = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "content", value: note)]
            if let url = parts.url, UIApplication.shared.canOpenURL(url), await UIApplication.shared.open(url) { return }
            UIPasteboard.general.string = note
            controller.showToast(Toast(message: "Couldn’t open Obsidian. The note is copied instead."))
        }
    }
}

/// The way into the chat with the open piece: a glass circle as tall as the
/// lens bar beside it, its bubbles in the accent colour among the bar's ink.
private struct ChatDockButton: View {
    let id: String
    let isBook: Bool
    /// The chat is open beside the page.
    let open: Bool
    let compactHeight: Bool
    let action: () -> Void

    @Environment(\.palette) private var palette
    @Environment(\.coveredBySheet) private var coveredBySheet
    @Environment(\.isEnabled) private var enabled

    private var diameter: CGFloat { compactHeight ? 48 : 54 }
    private var piece: String { isBook ? "book" : "article" }

    var body: some View {
        let session = BookChatSession.of(id)
        let symbol = open ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right"
        Button(action: action) {
            // A fixed size, like the circle: a long press shows it large.
            Image(systemName: symbol)
                .font(.system(size: compactHeight ? 16 : 18, weight: .semibold))
                .foregroundStyle(enabled ? palette.accent : palette.ink4)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.pulse, options: .repeating, isActive: session.asking)
                .overlay(alignment: .topTrailing) {
                    // A conversation is waiting.
                    if !session.messages.isEmpty, !open {
                        Circle()
                            .fill(palette.accent)
                            .frame(width: 6, height: 6)
                            .offset(x: 3, y: -3)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.spring(duration: 0.3, bounce: 0.2), value: session.messages.isEmpty)
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
                .glassEffect(.regular.tint(palette.bg.opacity(0.45)).interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .shadow(color: palette.shadow.opacity(0.5), radius: 18, y: 8)
        .keyboardShortcut("l", modifiers: .command)
        .help("Chat with \(piece)")
        .accessibilityLabel("Chat with \(piece)")
        .accessibilityValue(session.asking ? "Answering" : session.messages.isEmpty ? "" : "Conversation started")
        .accessibilityHint("Ask questions about this \(piece)")
        .accessibilityAddTraits(open ? .isSelected : [])
        .accessibilityShowsLargeContentViewer { Label("Chat", systemImage: symbol) }
        .hiddenUnderSheet(coveredBySheet)
    }
}

/// Bottom-left Liquid Glass utility pill on the unfolded book canvas, keeping
/// Companion Outline and Book/Scroll layout switching comfortably under the left thumb.
private struct SpineUtilityPill: View {
    let status: String
    let spokenStatus: String
    let layoutMode: DuoReadingMode
    var compactHeight = true
    let onOpenContents: () -> Void
    let onToggleLayout: () -> Void

    @Environment(\.palette) private var palette
    @Environment(\.coveredBySheet) private var coveredBySheet

    private var height: CGFloat { compactHeight ? 40 : 46 }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onOpenContents) {
                HStack(spacing: 7) {
                    Image(systemName: "sidebar.left")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.ink2)
                        .accessibilityHidden(true)
                    Text(status)
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                }
                .padding(.leading, 14)
                .padding(.trailing, 12)
                .frame(height: height)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("\(spokenStatus). Contents")
            .accessibilityHint("Opens contents beside the text")

            Rectangle()
                .fill(palette.line.opacity(0.75))
                .frame(width: 0.5, height: 18)
                .accessibilityHidden(true)

            Button {
                Haptics.selection()
                onToggleLayout()
            } label: {
                Image(systemName: layoutMode.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(layoutMode == .book ? palette.accent : palette.ink2)
                    .frame(width: compactHeight ? 44 : 48, height: height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(layoutMode == .book ? "Book spread" : "Continuous scroll")
            .accessibilityHint(layoutMode == .book ? "Switch to continuous scroll" : "Switch to two-page book spread")
        }
        .hiddenUnderSheet(coveredBySheet)
        .padding(4)
        .glassEffect(.regular.tint(palette.bg.opacity(0.45)), in: .capsule)
        .shadow(color: palette.shadow.opacity(0.5), radius: 18, y: 8)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// Asks the reader for fresh contents each time the panel opens, and keeps them
/// in sync while the Companion Split pane stays open beside the article.
private struct ContentsLoader: View {
    let controller: ReaderController
    let title: String
    var embedded = false
    let onJump: (Int) -> Void
    let onTop: () -> Void
    @State private var sections: [SectionEntry]?

    private struct RefreshKey: Equatable {
        let articleID: String?
        let currentSection: Int?
        let sections: [SectionEntry]
    }

    var body: some View {
        ContentsSheet(title: title, sections: sections ?? controller.sections, embedded: embedded, onJump: onJump, onTop: onTop)
            .task(id: RefreshKey(articleID: controller.articleID, currentSection: controller.currentSection, sections: controller.sections)) {
                sections = await controller.contents()
            }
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
                .multilineTextAlignment(.leading)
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

private extension UIView {
    var holdsFirstResponder: Bool {
        isFirstResponder || subviews.contains { $0.holdsFirstResponder }
    }
}
