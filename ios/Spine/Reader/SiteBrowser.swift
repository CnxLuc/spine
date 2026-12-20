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

    init(url: URL, recordID: String? = nil, previewWords: Int? = nil, siteName: String? = nil) {
        self.url = url
        self.recordID = recordID
        self.previewWords = previewWords
        self.siteName = siteName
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
            Text(target.recordID != nil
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
                            .frame(minWidth: 96, minHeight: 38)
                    } else {
                        Text("Save article")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 38)
                    }
                }
                .foregroundStyle(palette.bg)
                .background(palette.ink, in: Capsule())
                .buttonStyle(PressStyle())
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
    var statusNote: String?

    @ObservationIgnored var onCaptured: ((ArticleRecord) -> Void)?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var autoCheckTask: Task<Void, Never>?
    @ObservationIgnored private var visitedAuth = false
    @ObservationIgnored private var returnedToTarget = false
    @ObservationIgnored private var loadedInitial = false

    init(target: SiteBrowserTarget) {
        self.target = target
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
        webView.load(URLRequest(url: target.url))
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { webView.reload() }

    func teardown() {
        autoCheckTask?.cancel()
        autoCheckTask = nil
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    /// Saves the current page on explicit user tap.
    func captureManually() async {
        guard !capturing, !captured, let url = webView.url ?? currentURL else { return }
        capturing = true
        statusNote = nil
        defer { capturing = false }

        guard let html = try? await webView.callAsyncJavaScript(SiteSession.captureScript, contentWorld: .defaultClient) as? String,
              !html.isEmpty else {
            statusNote = "Couldn’t read this page yet. Wait for it to finish loading."
            return
        }
        do {
            switch try await Extractor.shared.extractOutcome(html: html, url: url) {
            case .article(let content):
                if content.isPreview, target.recordID != nil,
                   let existing = target.previewWords, content.words <= existing {
                    statusNote = "This page is still only a preview. Sign in first, then save."
                    return
                }
                completeCapture(url: url, html: html, content: content)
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

    /// Records the site in `SiteSession` when leaving Settings sign-in if the
    /// reader finished signing in (visited an auth page or holds cookies).
    func recordSessionIfSignedIn() async {
        let candidateURL = webView.url ?? target.url
        let keys = Set([SiteSession.siteKey(for: target.url), SiteSession.siteKey(for: candidateURL)].compactMap { $0 })
        for key in keys {
            if visitedAuth && !SiteSession.isAuthURL(candidateURL) {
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
            webView.load(URLRequest(url: target.url))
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
        guard let targetID = target.recordID, let url = webView.url, !SiteSession.isAuthURL(url) else { return false }
        guard let html = try? await webView.callAsyncJavaScript(SiteSession.captureScript, contentWorld: .defaultClient) as? String,
              !html.isEmpty else { return false }
        guard let outcome = try? await Extractor.shared.extractOutcome(html: html, url: url) else { return false }
        guard case .article(let content) = outcome, !content.isPreview else { return false }
        if let existing = target.previewWords, content.words <= existing { return false }
        completeCapture(id: targetID, url: url, html: html, content: content)
        return true
    }

    private func completeCapture(id: String? = nil, url: URL, html: String, content: ArticleContent) {
        SiteSession.shared.recordSignIn(for: url)
        SiteSession.shared.recordSignIn(for: target.url)
        let saved: ArticleRecord?
        if let recordID = id ?? target.recordID {
            saved = Library.shared.applyCaptured(id: recordID, html: html, url: url, content: content)
        } else {
            saved = Library.shared.addCaptured(url: url, html: html, content: content)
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
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url else { return }
        currentURL = url
        scheduleAutoCheck(for: url)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""
        guard ["http", "https", "about", "data"].contains(scheme) else { return .cancel }

        // Keep same-site GET link taps inside this WebView so Universal Links
        // (e.g. ft.com/content/*) don't bounce the reader out to the publisher's app.
        if navigationAction.navigationType == .linkActivated,
           navigationAction.targetFrame?.isMainFrame == true,
           (navigationAction.request.httpMethod ?? "GET").uppercased() == "GET",
           let tappedKey = SiteSession.siteKey(for: url),
           let targetKey = SiteSession.siteKey(for: target.url),
           tappedKey == targetKey {
            webView.load(navigationAction.request)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url,
           ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            webView.load(navigationAction.request)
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
