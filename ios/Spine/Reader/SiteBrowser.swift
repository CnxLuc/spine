import Observation
import SwiftUI
import WebKit

/// Target for opening Spine's in-app subscriber browser over an article.
struct SiteBrowserTarget: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let recordID: String?
    let previewWords: Int?
    let siteName: String?
    let isGiftLink: Bool

    init(
        url: URL,
        recordID: String? = nil,
        previewWords: Int? = nil,
        siteName: String? = nil,
        isGiftLink: Bool? = nil
    ) {
        self.url = url
        self.recordID = recordID
        self.previewWords = previewWords
        self.siteName = siteName
        self.isGiftLink = isGiftLink ?? SiteSession.isGiftLink(url)
    }
}

/// Visible in-app browser sharing `SiteSession.shared.dataStore` with the
/// hidden renderer. Readers sign in to their own subscriptions here; Spine
/// captures the article they see and keeps the session cookies on-device so
/// future links from the site open in full automatically.
struct SiteBrowser: View {
    let target: SiteBrowserTarget
    var onCaptured: ((ArticleRecord) -> Void)? = nil
    var onSignedIn: ((String) -> Void)? = nil

    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var model: SiteBrowserModel
    @State private var showTip = true

    init(
        target: SiteBrowserTarget,
        onCaptured: ((ArticleRecord) -> Void)? = nil,
        onSignedIn: ((String) -> Void)? = nil
    ) {
        self.target = target
        self.onCaptured = onCaptured
        self.onSignedIn = onSignedIn
        _model = State(initialValue: SiteBrowserModel(target: target))
    }

    private var headerTitle: String {
        if let host = model.currentURL?.host() ?? target.url.host() {
            if let key = SiteSession.siteKey(forHost: host) {
                let display = SiteSession.displayName(for: key)
                return display
            }
            return host.replacingOccurrences(of: "www.", with: "")
        }
        return target.siteName ?? "Sign in"
    }

    private var isSecure: Bool {
        (model.currentURL ?? target.url).scheme?.lowercased() == "https"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.isLoading || model.progress < 1 {
                    ProgressView(value: max(0.08, model.progress))
                        .tint(palette.accent)
                        .progressViewStyle(.linear)
                        .frame(height: 2)
                }

                if showTip && !model.captured {
                    tipBanner
                }

                SiteBrowserWebView(model: model)
                    .ignoresSafeArea(edges: .horizontal)

                bottomBar
            }
            .background(palette.bg.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(target.recordID == nil ? "Done" : "Close") {
                        finishAndDismiss()
                    }
                }
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 5) {
                        if isSecure {
                            Image(systemName: "lock.fill")
                                .font(.caption2)
                                .foregroundStyle(palette.ink3)
                                .accessibilityHidden(true)
                        }
                        Text(headerTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { model.goBack() } label: { Image(systemName: "chevron.backward") }
                        .disabled(!model.canGoBack)
                        .accessibilityLabel("Back")
                    Button { model.goForward() } label: { Image(systemName: "chevron.forward") }
                        .disabled(!model.canGoForward)
                        .accessibilityLabel("Forward")
                    Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Reload")
                }
            }
        }
        .onAppear {
            model.onCaptured = { record in
                onCaptured?(record)
                Task {
                    try? await Task.sleep(for: .milliseconds(650))
                    dismiss()
                }
            }
            model.loadInitial()
        }
        .onDisappear {
            model.teardown()
        }
    }

    private var tipBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(target.isGiftLink
                 ? "Opening your gift article. Spine saves it automatically once the page loads, with no sign-in needed."
                 : target.recordID != nil
                 ? "Sign in to your account below. Spine never sees your password, and future links from this site will open in full. For Google-linked accounts, use email sign-in."
                 : "Sign in to your subscription below. Spine keeps cookies on this \(DeviceCopy.noun) only and never sees your password. For Google-linked accounts, use email sign-in.")
                .font(.footnote)
                .foregroundStyle(palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                withAnimation(.easeOut(duration: 0.2)) { showTip = false }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.ink3)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss hint")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(palette.surface)
        .overlay(alignment: .bottom) {
            Divider().overlay(palette.line)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            if model.captured {
                Label("Saved full article", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.accent)
            } else if let note = model.statusNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(palette.ink2)
                    .lineLimit(2)
            } else {
                Text(target.recordID != nil
                     ? "Spine saves automatically once the full article loads."
                     : "Tap Done once signed in, or open an article to save it.")
                    .font(.footnote)
                    .foregroundStyle(palette.ink3)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            if !model.captured {
                Button {
                    Task { await model.captureManually() }
                } label: {
                    if model.capturing {
                        ProgressView()
                            .controlSize(.small)
                            .tint(palette.bg)
                            .frame(minWidth: 72)
                    } else {
                        Text("Save article")
                    }
                }
                .buttonStyle(SpineButtonStyle(.primary, size: .compact, active: model.currentURL != nil))
                .disabled(model.capturing || model.currentURL == nil)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(palette.bg)
        .overlay(alignment: .top) {
            Divider().overlay(palette.line)
        }
    }

    private func finishAndDismiss() {
        Task {
            await model.recordSessionIfSignedIn()
            if let key = SiteSession.siteKey(for: model.currentURL ?? target.url),
               SiteSession.shared.sites.contains(key) {
                onSignedIn?(key)
                if let recordID = target.recordID, !model.filledTarget {
                    Library.shared.find(recordID)
                }
            }
            dismiss()
        }
    }
}

@Observable
final class SiteBrowserModel: NSObject {
    let target: SiteBrowserTarget
    let webView: WKWebView

    var currentURL: URL?
    var progress: Double = 0
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var capturing = false
    var captured = false
    /// The page saved was the article the browser opened for, not another one.
    private(set) var filledTarget = false
    var statusNote: String?

    @ObservationIgnored var onCaptured: ((ArticleRecord) -> Void)?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var autoCheckTask: Task<Void, Never>?
    @ObservationIgnored private var visitedAuth = false
    @ObservationIgnored private var returnedToTarget = false
    @ObservationIgnored private var loadedInitial = false
    /// Tracks a URL we just scheduled via programmatic `webView.load(...)` so
    /// `decidePolicyFor` lets that gesture-free load pass without triggering
    /// iOS Universal Links or looping.
    @ObservationIgnored private var programmaticURL: URL?
    @ObservationIgnored private var recentBounces: [URL: ContinuousClock.Instant] = [:]
    /// Goes up each time another page takes the place of the one on screen.
    @ObservationIgnored private var page = 0
    /// The load of the target's own address. WebKit keeps the same navigation
    /// through a server's redirects and starts another for anything else, so
    /// the page this one brings up is where the reader's link leads.
    @ObservationIgnored private var openingNavigation: WKNavigation?
    /// That page, until it finishes loading.
    @ObservationIgnored private var landing: (navigation: WKNavigation, entry: WKBackForwardListItem?)?
    /// The addresses known to be the target's: its own, and where that led.
    @ObservationIgnored private var targetURLs: [URL]
    @ObservationIgnored private var onSignInPage = false

    init(target: SiteBrowserTarget) {
        self.target = target
        targetURLs = [target.url]
        let configuration = SiteSession.shared.makeConfiguration()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        self.webView = webView
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self

        observations = [
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.progress = view.estimatedProgress }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.isLoading = view.isLoading }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoBack = view.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoForward = view.canGoForward }
            },
            webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.currentURL = view.url }
            },
        ]
    }

    func loadInitial() {
        guard !loadedInitial else { return }
        loadedInitial = true
        currentURL = target.url
        if SiteSession.isAuthURL(target.url) { visitedAuth = true }
        openTarget()
    }

    private func openTarget() {
        openingNavigation = loadProgrammatically(target.url)
    }

    /// Whether a page is the article the browser opened for. Only its address
    /// says so: any page can name another as its canonical one. Any other
    /// article must stay out of that record, which holds the reader's
    /// highlights and notes.
    private func isTarget(_ url: URL) -> Bool {
        let id = ArticleRecord.id(for: url)
        return id == target.recordID || targetURLs.contains { ArticleRecord.id(for: $0) == id }
    }

    /// What sites add to an article's address on the way back from sign-in, as
    /// in "?login=email". Any other parameter can choose a different article.
    private static func isSignIn(_ parameter: String) -> Bool {
        ["login", "auth", "token"].contains(parameter.lowercased()) || parameter.lowercased().hasPrefix("return")
    }

    /// Whether an address is a known one with nothing added but sign-in or
    /// tracking parameters. One it had already must be there once, unchanged:
    /// "?id=1&id=2" shows either article, depending on the site.
    static func addsOnlySignIn(_ url: URL, to known: URL) -> Bool {
        guard let new = URLComponents(url: Canonical.url(url), resolvingAgainstBaseURL: false),
              let old = URLComponents(url: Canonical.url(known), resolvingAgainstBaseURL: false) else { return false }
        let had = old.queryItems ?? []
        let kept = (new.queryItems ?? []).filter { item in
            !isSignIn(item.name) || had.contains { $0.name.lowercased() == item.name.lowercased() }
        }
        return new.scheme?.lowercased() == old.scheme?.lowercased() && new.host?.lowercased() == old.host?.lowercased()
            && new.port == old.port && new.percentEncodedPath == old.percentEncodedPath && kept == had
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { webView.reload() }

    private func loadProgrammatically(_ url: URL) -> WKNavigation? {
        programmaticURL = url
        return webView.load(URLRequest(url: url))
    }

    private func scheduleProgrammaticLoad(_ url: URL, referer: String? = nil, opensTarget: Bool = false) {
        let now = ContinuousClock.now
        recentBounces = recentBounces.filter { now - $0.value < .seconds(3) }
        recentBounces[url] = now
        programmaticURL = url
        var request = URLRequest(url: url)
        if let referer, !referer.isEmpty {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        // Dispatch to the next MainActor turn so WebKit finishes cancelling the
        // user-gesture-tainted navigation before starting the clean programmatic
        // load (which never hands off to external Universal Link apps like FT).
        Task { @MainActor [weak self] in
            guard let self, self.programmaticURL == url else { return }
            let navigation = self.webView.load(request)
            if opensTarget { self.openingNavigation = navigation }
        }
    }

    /// Decides whether a main-frame GET navigation should be cancelled and
    /// re-issued via programmatic `webView.load` to strip WebKit's user-gesture
    /// taint and prevent iOS Universal Links (such as `ft.com/content/*`) from
    /// bouncing the reader out into the publisher's native app mid-login.
    nonisolated static func shouldReissueProgrammatically(
        url: URL,
        currentURL: URL?,
        method: String?,
        isMainFrame: Bool,
        navigationType: WKNavigationType,
        visitedAuth: Bool
    ) -> Bool {
        guard isMainFrame else { return false }
        guard (method ?? "GET").uppercased() == "GET" else { return false }
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else { return false }

        let currentHost = (currentURL?.host() ?? "").lowercased()
        let nextHost = (url.host() ?? "").lowercased()
        let crossedHost = !nextHost.isEmpty && !currentHost.isEmpty && nextHost != currentHost
        let userTriggered = navigationType == .linkActivated || navigationType == .formSubmitted
        let leavingAuth = visitedAuth && !SiteSession.isAuthURL(url)
        return userTriggered || crossedHost || leavingAuth
    }

    func teardown() {
        autoCheckTask?.cancel()
        autoCheckTask = nil
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    private struct PageOnScreen {
        let html: String
        let url: URL
        let page: Int
    }

    /// The page on screen and its own address, read in one go. `webView.url`
    /// won't do: it names the next page while this one still shows.
    private func readPage() async -> PageOnScreen? {
        let page = page
        let script = "const url = location.href; const html = (() => { \(SiteSession.captureScript) })(); return { html, url };"
        guard let read = try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient) as? [String: Any],
              let html = read["html"] as? String, !html.isEmpty,
              let url = (read["url"] as? String).flatMap(URL.init(string:)) else { return nil }
        return PageOnScreen(html: html, url: url, page: page)
    }

    /// Whether that page is still the one on screen, at that address.
    private func isOnScreen(_ read: PageOnScreen) -> Bool {
        read.page == page && webView.url.map(ArticleRecord.id(for:)) == ArticleRecord.id(for: read.url)
    }

    /// Saves the current page on explicit user tap.
    func captureManually() async {
        guard !capturing, !captured else { return }
        capturing = true
        statusNote = nil
        defer { capturing = false }

        guard let read = await readPage() else {
            statusNote = "Couldn’t read this page yet. Wait for it to finish loading."
            return
        }
        do {
            let outcome = try await Extractor.shared.extractOutcome(html: read.html, url: read.url)
            guard isOnScreen(read) else {
                statusNote = "The page changed before Spine could save it. Try again."
                return
            }
            switch outcome {
            case .article(let content):
                if content.isPreview, target.recordID != nil, isTarget(read.url),
                   let existing = target.previewWords, content.words <= existing {
                    statusNote = "This page is still only a preview. Sign in first, then save."
                    return
                }
                completeCapture(read, content: content)
            case .barrier(let barrier):
                statusNote = barrier.isChallenge
                    ? "Finish the security check first, then save."
                    : "Sign in on the page first so the full article is visible."
            case .none:
                statusNote = "No article found on this page. Open the article you want to save."
            }
        } catch {
            statusNote = "Couldn’t read this page. Try again."
        }
    }

    /// Records the site in `SiteSession` when leaving sign-in if the reader
    /// finished signing in (left an auth page, holds a subscriber session cookie,
    /// or navigated through login in Settings).
    func recordSessionIfSignedIn() async {
        let candidateURL = webView.url ?? target.url
        let keys = Set([SiteSession.siteKey(for: target.url), SiteSession.siteKey(for: candidateURL)].compactMap { $0 })
        for key in keys {
            if visitedAuth && !SiteSession.isAuthURL(candidateURL) {
                SiteSession.shared.recordSignIn(site: key)
            } else if await SiteSession.shared.hasAuthSessionCookie(for: key) {
                SiteSession.shared.recordSignIn(site: key)
            } else if await SiteSession.shared.hasCookies(for: key), target.recordID == nil {
                // Only record from Settings browser if the reader actually navigated past login
                // or already holds cookies on the destination site.
                if visitedAuth || webView.canGoBack {
                    SiteSession.shared.recordSignIn(site: key)
                }
            }
        }
    }

    private func scheduleAutoCheck(for url: URL) {
        autoCheckTask?.cancel()
        guard !captured else { return }

        if SiteSession.isAuthURL(url) {
            visitedAuth = true
            return
        }

        // If a login flow redirected to the site's homepage instead of back to
        // the article the reader wanted, navigate straight back to the article once.
        if let targetID = target.recordID, !targetID.isEmpty,
           visitedAuth, !returnedToTarget,
           let targetKey = SiteSession.siteKey(for: target.url),
           SiteSession.siteKey(for: url) == targetKey,
           isHomePage(url), !isHomePage(target.url) {
            returnedToTarget = true
            statusNote = "Signed in. Returning to the article…"
            SiteSession.shared.recordSignIn(site: targetKey)
            openTarget()
            return
        }

        // In Settings mode, record sign-in once the reader leaves the login page
        // onto the destination site.
        if target.recordID == nil, visitedAuth, let key = SiteSession.siteKey(for: url) {
            SiteSession.shared.recordSignIn(site: key)
            statusNote = "Signed in to \(SiteSession.displayName(for: key)). Tap Done or open an article."
            return
        }

        guard target.recordID != nil else { return }
        autoCheckTask = Task { [weak self] in
            // Check once quickly, then once more after client hydration.
            for delay in [Duration.milliseconds(450), Duration.milliseconds(1300)] {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, !self.captured, !self.capturing else { return }
                if await self.tryAutoCapture() { return }
            }
        }
    }

    private func tryAutoCapture() async -> Bool {
        guard target.recordID != nil, let read = await readPage(), isTarget(read.url), !SiteSession.isAuthURL(read.url),
              let outcome = try? await Extractor.shared.extractOutcome(html: read.html, url: read.url),
              case .article(let content) = outcome, !content.isPreview else { return false }
        if let existing = target.previewWords, content.words <= existing { return false }
        guard isOnScreen(read), !captured, !capturing else { return false }
        completeCapture(read, content: content)
        return true
    }

    private func completeCapture(_ read: PageOnScreen, content: ArticleContent) {
        // Don't falsely mark a non-subscriber as "Signed in" when they merely
        // opened a friend's gift link without signing in.
        if !target.isGiftLink || visitedAuth {
            SiteSession.shared.recordSignIn(for: read.url)
            SiteSession.shared.recordSignIn(for: target.url)
        }
        let saved: ArticleRecord?
        if let recordID = target.recordID, isTarget(read.url) {
            saved = Library.shared.applyCaptured(id: recordID, html: read.html, url: read.url, content: content)
            filledTarget = saved != nil
        } else {
            saved = Library.shared.addCaptured(url: read.url, html: read.html, content: content)
        }
        guard let saved else { return }
        captured = true
        statusNote = nil
        Haptics.tap("success")
        onCaptured?(saved)
    }

    private func isHomePage(_ url: URL) -> Bool {
        let path = url.path().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return path.isEmpty || path == "myft" || path == "home"
    }
}

extension SiteBrowserModel: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        page += 1
        landing = nil
        guard let url = webView.url else { return }
        let backFromSignIn = onSignInPage
        onSignInPage = SiteSession.isAuthURL(url)
        if let opening = openingNavigation, opening === navigation {
            openingNavigation = nil
            guard !onSignInPage, !isHomePage(url) else { return }
            targetURLs.append(url)
            landing = (opening, webView.backForwardList.currentItem)
        } else if backFromSignIn, targetURLs.contains(where: { Self.addsOnlySignIn(url, to: $0) }) {
            targetURLs.append(url)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if navigation === openingNavigation { openingNavigation = nil }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        recentBounces.removeAll()
        guard let url = webView.url else { return }
        currentURL = url
        // A site may tidy its article's address as it loads. A link followed
        // inside the page adds to the history instead.
        if let landing, landing.navigation === navigation, landing.entry === webView.backForwardList.currentItem, !isHomePage(url) {
            targetURLs.append(url)
        }
        landing = nil
        scheduleAutoCheck(for: url)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""
        guard ["http", "https", "about", "data"].contains(scheme) else { return .cancel }
        guard scheme == "http" || scheme == "https" else { return .allow }

        // Track auth pages even before didFinish (e.g. during redirects).
        if SiteSession.isAuthURL(url) { visitedAuth = true }

        // A programmatic load we just issued carries no user gesture, so iOS
        // keeps it inside this WKWebView instead of opening Universal Link apps.
        if programmaticURL == url {
            programmaticURL = nil
            return .allow
        }

        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let current = webView.url ?? currentURL
        let now = ContinuousClock.now
        let recentlyBounced = recentBounces[url].map { now - $0 < .seconds(3) } ?? false

        if !recentlyBounced,
           Self.shouldReissueProgrammatically(
               url: url,
               currentURL: current,
               method: navigationAction.request.httpMethod,
               isMainFrame: isMainFrame,
               navigationType: navigationAction.navigationType,
               visitedAuth: visitedAuth
           ) {
            // Still loading, the target's address can only be redirecting:
            // WebKit ends its navigation before it asks about any other.
            scheduleProgrammaticLoad(url, referer: navigationAction.request.value(forHTTPHeaderField: "Referer"),
                                     opensTarget: openingNavigation != nil && navigationAction.navigationType == .other)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url,
           ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            scheduleProgrammaticLoad(url, referer: navigationAction.request.value(forHTTPHeaderField: "Referer"))
        }
        return nil
    }
}

private struct SiteBrowserWebView: UIViewRepresentable {
    let model: SiteBrowserModel

    func makeUIView(context: Context) -> WKWebView {
        model.webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}
