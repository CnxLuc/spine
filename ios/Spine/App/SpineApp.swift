import SwiftUI
import UniformTypeIdentifiers

@main
struct SpineApp: App {
    @Environment(\.scenePhase) private var phase

    init() {
        // iOS keeps the Keychain when an app is deleted, but not its settings,
        // so the ChatGPT sign-in would outlive a reinstall. The first launch
        // after installing starts signed out. An existing install, updated,
        // has been through the onboarding and stays signed in.
        let defaults = AppGroup.defaults
        if !defaults.bool(forKey: "installed") {
            if !defaults.bool(forKey: "onboarded") { ChatGPTAccount.forgetEarlierInstall() }
            Keychain.delete("librarySync")
            SiteSession.shared.reset()
            defaults.set(true, forKey: "installed")
        }
        Debug.prepare()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(Library.shared)
                .environment(ReaderSettings.shared)
                .environment(ChatGPTAccount.shared)
        }
        .onChange(of: phase) {
            switch phase {
            case .active:
                Library.shared.importInbox()
                LibrarySync.shared.refresh()
            case .background: Library.shared.saveNow()
            default: break
            }
        }
    }
}

/// Owns the live `ReaderController` above `NavigationSplitView` so folding,
/// unfolding, rotating, or toggling the Library sidebar never destroys the
/// `WKWebView`, aborts ChatGPT streams, or loses the reader's place.
/// All open/close transitions serialize through `inFlightTask` and are guarded
/// by a monotonic `generation` token so rapid switches or closing mid-load
/// can never race or leak an article open.
@Observable
final class ReaderSession {
    let controller: ReaderController
    private(set) var activeID: String?
    /// True once the active article has finished laying out and can fade in.
    var shown = false
    /// Incremented whenever the user explicitly opens an article that is not
    /// currently open, ensuring `ReaderView` always re-triggers opening even
    /// when `NavigationSplitView` retains its off-screen detail hosting controller
    /// across a compact Back -> reopen of the same article.
    private(set) var presentationEpoch = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var openingID: String?
    @ObservationIgnored private var inFlightTask: Task<Void, Never>?
    @ObservationIgnored private var inFlightIsClose = false

    init(controller: ReaderController = ReaderPool.take()) {
        self.controller = controller
    }

    /// Starts a serialized open/switch for `id`, owned by the session rather than
    /// a view `.task` so `NavigationSplitView` push/pop or fold/unfold transitions
    /// can never cancel an in-flight `open` and leave the reader stuck on Opening.
    func requestOpen(_ id: String, work: @escaping (_ stillCurrent: @escaping () -> Bool) async -> Void) {
        if activeID == id, controller.isOpen {
            if !shown { shown = true }
            return
        }
        if openingID == id, !inFlightIsClose { return }
        generation += 1
        let token = generation
        openingID = id
        let previous = inFlightTask
        if !inFlightIsClose { previous?.cancel() }
        inFlightIsClose = false
        let task = Task { [weak self] in
            await previous?.value
            guard let self, token == self.generation else { return }
            if self.activeID != id || self.controller.isOpen {
                if self.activeID != nil || self.controller.isOpen {
                    self.shown = false
                    await self.controller.close()
                    self.controller.resetTransientUI()
                }
                guard token == self.generation else { return }
                self.activeID = id
                self.shown = false
            }
            let stillCurrent: () -> Bool = { [weak self] in
                guard let self else { return false }
                return self.generation == token && self.activeID == id
            }
            await work(stillCurrent)
            if self.openingID == id, self.generation == token {
                self.openingID = nil
            }
            if token != self.generation {
                if self.controller.articleID == id || (self.controller.isOpen && self.activeID != self.controller.articleID) {
                    self.shown = false
                    await self.controller.close()
                    self.controller.resetTransientUI()
                }
            }
        }
        inFlightTask = task
    }

    /// A chapter uses the same web view and the same queue as opening a book.
    /// Ignore repeat turns until the new chapter has replaced the old page.
    func requestChapter(_ id: String, work: @escaping () async -> Void) {
        guard activeID == id, shown, controller.isBook, openingID == nil else { return }
        openingID = id
        let token = generation
        let previous = inFlightTask
        inFlightTask = Task { [weak self] in
            await previous?.value
            guard let self, generation == token else { return }
            await work()
            if generation == token { openingID = nil }
        }
    }

    /// Waits for any serialized open/close work currently in flight (useful for tests).
    func settle() async {
        await inFlightTask?.value
    }

    func isCurrent(_ id: String) -> Bool {
        activeID == id
    }

    func markPresentationIfNeeded(for id: String) {
        if activeID != id || !controller.isOpen || !shown {
            presentationEpoch += 1
        }
    }

    func waitForClose() async { await inFlightTask?.value }

    /// Saves and closes the active article when truly leaving the reader
    /// (for example, navigating back to the Library on compact width).
    func close() {
        generation += 1
        openingID = nil
        guard activeID != nil || controller.isOpen || inFlightTask != nil else { return }
        activeID = nil
        shown = false
        let previous = inFlightTask
        if !inFlightIsClose { previous?.cancel() }
        inFlightIsClose = true
        let controller = controller
        inFlightTask = Task {
            await previous?.value
            await controller.close()
            controller.resetTransientUI()
        }
    }
}

struct RootView: View {
    @Environment(Library.self) private var library
    @Environment(ReaderSettings.self) private var settings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var choosingBook = false
    @State private var importingBooks = 0
    @State private var importError: String?
    @State private var conflict: BookImportConflictError?
    @State private var session = ReaderSession()
    @State private var selectedID: String?
    @State private var directOpenCount = 0
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar
    @State private var rootSize: CGSize = .zero
    @AppStorage("onboarded", store: AppGroup.defaults) private var onboarded = false

    private var isPortraitWindow: Bool {
        rootSize.height > 0 && rootSize.width <= rootSize.height
    }

    var body: some View {
        let palette = settings.palette(scheme)
        NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
            LibraryView(selectedID: selectedID, directOpenCount: directOpenCount, onImport: { choosingBook = true }) { id in
                selectFromLibrary(id)
            }
            // Keep the sidebar cleanly left of the 475.5 pt vertical hinge on unfolded Duo
            // while leaving a roomy detail column on 669×951 upright portrait.
            .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 455)
        } detail: {
            if let id = selectedID {
                ReaderView(id: id, session: session, columnVisibility: $columnVisibility)
            } else {
                EmptyDetailView()
            }
        }
        .navigationSplitViewStyle(.automatic)
        .environment(\.palette, palette)
        .environment(\.openArticle) { id in
            // Straight from one article to the next, without the library in between.
            openDirectly(id)
        }
        .tint(palette.ink)
        .preferredColorScheme(settings.theme == .auto ? nil : palette.colorScheme)
        .fullScreenCover(isPresented: Binding(get: { !onboarded }, set: { onboarded = !$0 })) {
            OnboardingView { onboarded = true }
                .environment(\.palette, palette)
        }
        .chatGPTWelcome(over: .app, palette: palette)
        .overlay(alignment: .bottom) {
            if importingBooks > 0 {
                ProgressView("Importing book…").font(.footnote)
                    .padding().glassEffect().padding(.bottom, 12)
            }
        }
        .fileImporter(isPresented: $choosingBook, allowedContentTypes: [
            .epub, .pdf, .plainText, UTType(filenameExtension: "md") ?? .plainText
        ]) { result in
            do { handle(try result.get()) }
            catch { importError = error.localizedDescription }
        }
        .alert("Couldn’t import book", isPresented: Binding(
            get: { importError != nil }, set: { if !$0 { importError = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(importError ?? "") }
        .confirmationDialog("A book with this title already exists", isPresented: Binding(
            get: { conflict != nil }, set: { if !$0 { conflict = nil } }
        ), titleVisibility: .visible, presenting: conflict) { pending in
            Button("Keep Both") { resolve(pending, policy: .keepBoth) }
            Button("Replace Existing", role: .destructive) { resolve(pending, policy: .replace) }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text("“\(pending.existingTitle)” has different contents. Replacing it removes its notes, highlights and reading progress.")
        }
        .onOpenURL { url in handle(url) }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { old, next in
            rootSize = next
            // Rotating an iPad from landscape split into portrait keeps the open
            // article unobstructed rather than floating an overlay drawer over it.
            if horizontalSizeClass == .regular,
               selectedID != nil,
               old.width > old.height,
               old.width > 0,
               next.height >= next.width,
               columnVisibility != .detailOnly {
                columnVisibility = .detailOnly
            }
        }
        .onChange(of: horizontalSizeClass, initial: true) { old, next in
            if next == .regular {
                if selectedID != nil {
                    if old == .compact {
                        // Unfolding from an article open on the outer display expands straight into the book canvas.
                        columnVisibility = .detailOnly
                    }
                } else if let pick = library.current?.id ?? library.articles.first(where: { $0.inboxBookID == nil })?.id {
                    // Unfolding from the Library immediately reveals your current read on the right page.
                    session.markPresentationIfNeeded(for: pick)
                    selectedID = pick
                    columnVisibility = .all
                }
            } else if next == .compact {
                if columnVisibility == .detailOnly, selectedID != nil {
                    // Folding while focused on the article keeps the live reader on screen.
                    compactColumn = .detail
                } else if compactColumn == .sidebar, selectedID != nil {
                    // Folding from the unfolded Library+preview state returns cleanly to Library
                    // and saves/closes the background preview session.
                    selectedID = nil
                    session.close()
                }
            }
        }
        .onChange(of: columnVisibility) { _, next in
            // Collapsing the sidebar via the native toolbar toggle on unfolded width means the reader
            // is focused on the article, so a subsequent fold stays on the reader instead of Library.
            if horizontalSizeClass == .regular, next == .detailOnly, selectedID != nil {
                compactColumn = .detail
            }
        }
        .onChange(of: compactColumn) { _, next in
            // Tapping Back on compact width returns to the Library and saves the reader's place.
            if horizontalSizeClass == .compact, next == .sidebar, selectedID != nil {
                selectedID = nil
                session.close()
            }
        }
        .onChange(of: library.articles) {
            if let current = selectedID, library.record(current) == nil {
                if horizontalSizeClass == .regular, let replacement = library.current?.id ?? library.articles.first(where: { $0.inboxBookID == nil })?.id {
                    session.markPresentationIfNeeded(for: replacement)
                    selectedID = replacement
                } else {
                    selectedID = nil
                    compactColumn = .sidebar
                    session.close()
                }
            } else if horizontalSizeClass == .regular, selectedID == nil,
                      let first = library.current?.id ?? library.articles.first(where: { $0.inboxBookID == nil })?.id {
                session.markPresentationIfNeeded(for: first)
                selectedID = first
            }
        }
        .task {
            // Keep a spare reader warm once there's a window.
            ReaderPool.prewarm()
            library.importInbox()
            LibrarySync.shared.refresh()
            if let id = Debug.openOnLaunch(library) {
                openDirectly(id)
            } else if horizontalSizeClass == .regular, selectedID == nil,
                      let pick = library.current?.id ?? library.articles.first(where: { $0.inboxBookID == nil })?.id {
                session.markPresentationIfNeeded(for: pick)
                selectedID = pick
                columnVisibility = .all
            }
        }
    }

    private func selectFromLibrary(_ id: String) {
        session.markPresentationIfNeeded(for: id)
        if horizontalSizeClass == .regular {
            if selectedID == id || isPortraitWindow {
                // Tapping the active piece again (or choosing any piece from a
                // portrait overlay drawer) reveals the full reading canvas.
                if selectedID != id { selectedID = id }
                withAnimation(.spring(duration: 0.38, bounce: 0.08)) {
                    columnVisibility = .detailOnly
                }
            } else {
                selectedID = id
            }
            compactColumn = .detail
        } else {
            selectedID = id
            compactColumn = .detail
        }
    }

    private func openDirectly(_ id: String) {
        directOpenCount += 1
        choosingBook = false
        session.controller.link = nil
        session.controller.image = nil
        if session.activeID == id,
           let record = library.record(id),
           record.state == .finding || (session.controller.shownPreview != nil && !record.isPreview) {
            session.close()
        }
        session.markPresentationIfNeeded(for: id)
        selectedID = id
        compactColumn = .detail
        if horizontalSizeClass == .regular {
            columnVisibility = .detailOnly
        }
    }

    private func resolve(_ pending: BookImportConflictError, policy: BookImportConflictPolicy) {
        Task {
            if policy == .replace, selectedID == ArticleRecord.id(for: pending.imported.url) {
                session.close()
                await session.waitForClose()
            }
            do { openDirectly(try library.importBook(pending.imported, conflictPolicy: policy).id) }
            catch { importError = error.localizedDescription }
        }
    }

    /// spine://open?… opens a shared item ("Read now"), a Shortcuts link, or drains the inbox.
    private func handle(_ url: URL) {
        if url.isFileURL {
            importingBooks += 1
            Task {
                defer { importingBooks -= 1 }
                do {
                    let record = try await library.importBook(from: url)
                    openDirectly(record.id)
                } catch let pending as BookImportConflictError {
                    conflict = pending
                } catch { importError = error.localizedDescription }
            }
            return
        }
        guard let link = SpineDeepLink.parse(url, resolveURL: Links.first(in:)) else { return }
        switch link {
        case .article(let inboxID, let target):
            let record = library.openLinkedArticle(inboxID: inboxID, url: target)
            openDirectly(record.id)
        case .book(let inboxID):
            importingBooks += 1
            Task {
                defer { importingBooks -= 1 }
                if let recordID = await library.openLinkedBook(inboxID: inboxID) {
                    openDirectly(recordID)
                }
            }
        case .inbox:
            library.importInbox()
        }
    }
}

/// Quiet paper detail page shown beside an empty Library on wide canvases.
private struct EmptyDetailView: View {
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            palette.bg.ignoresSafeArea()
            VStack(spacing: 16) {
                SpineMark()
                    .frame(width: 56, height: 56)
                Text("Choose an article to read")
                    .font(.serif(19, relativeTo: .body))
                    .foregroundStyle(palette.ink2)
            }
            .padding(32)
        }
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
    }
}

private struct OpenArticleKey: EnvironmentKey {
    static let defaultValue: (String) -> Void = { _ in }
}

extension EnvironmentValues {
    /// Opens an article in the reader, in place of whatever is open.
    var openArticle: (String) -> Void {
        get { self[OpenArticleKey.self] }
        set { self[OpenArticleKey.self] = newValue }
    }
}

/// Launch options for testing in the simulator, in debug builds only:
///
///   -SpineReset YES            start from nothing
///   -SpineOnboarded YES        skip the first-run screens
///   -SpineAdd "<url> <url>"    add articles
///   -SpineOpen first|<id>      open an article straight away
///   -SpineLens <lens>          start in a lens
///   -SpineTheme <theme>        use a theme
///   -SpineRetryHold <seconds>  keep “Finding the article…” up this long
///                              after Try again on a page that fails at once
enum Debug {
    static func prepare() {
        #if DEBUG
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "SpineReset") {
            Library.shared.erase()
            Keychain.delete("record")
            SiteSession.shared.reset()
            for key in ["onboarded", "consent", "bookMapConsent", "chatgptWelcomed", "onboardLater"] { AppGroup.defaults.removeObject(forKey: key) }
            // The look too: a journey that left Night, size 21 and Supercut
            // behind gave every later one its look (final journeys, 54b1ee7).
            ReaderSettings.shared.reset()
        }
        if let onboarded = defaults.object(forKey: "SpineOnboarded") as? String {
            AppGroup.defaults.set(onboarded == "YES" || onboarded == "1", forKey: "onboarded")
        }
        if let consent = defaults.object(forKey: "SpineConsent") as? String {
            AppGroup.defaults.set(consent == "YES" || consent == "1", forKey: "consent")
        }
        if let lens = defaults.string(forKey: "SpineLens").flatMap(Lens.init(rawValue:)) { ReaderSettings.shared.lens = lens }
        if let theme = defaults.string(forKey: "SpineTheme").flatMap(ThemeChoice.init(rawValue:)) { ReaderSettings.shared.theme = theme }
        if let size = defaults.object(forKey: "SpineSize") as? String, let value = Int(size) { ReaderSettings.shared.size = value }
        // Several addresses, separated by spaces, oldest first.
        for address in (defaults.string(forKey: "SpineAdd") ?? "").split(separator: " ") {
            if let url = URL(string: String(address)) { Library.shared.add(url: url) }
        }
        #endif
    }

    /// How long Try again keeps “Finding the article…” up on a page that
    /// fails again at once: 2 seconds, or longer for a UI test that looks
    /// for it on a slow runner.
    static var retryHold: Duration {
        #if DEBUG
        if let seconds = UserDefaults.standard.string(forKey: "SpineRetryHold").flatMap(Double.init) { return .seconds(seconds) }
        #endif
        return .seconds(2)
    }

    static func openOnLaunch(_ library: Library) -> String? {
        #if DEBUG
        guard let target = UserDefaults.standard.string(forKey: "SpineOpen") else { return nil }
        if target == "first" { return library.reading.first?.id ?? library.articles.first(where: { $0.inboxBookID == nil })?.id }
        return library.record(target)?.id
        #else
        return nil
        #endif
    }
}
