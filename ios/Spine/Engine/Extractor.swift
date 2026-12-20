import Foundation
import WebKit

/// Where the reader's web files live in the app.
enum WebBundle {
    /// The folder, or nil when the build left the reader out. That should never
    /// happen, so it's logged as a fault.
    static let folder: URL? = {
        let folder = Bundle.main.url(forResource: "Web", withExtension: nil)
        if folder == nil { log.fault("Spine’s reader is missing: the app has no Web folder.") }
        return folder
    }()

    /// Loads the reader into a web view. False when the app has no reader.
    @discardableResult
    static func load(into webView: WKWebView) -> Bool {
        guard let folder else { return false }
        webView.loadFileURL(folder.appendingPathComponent("reader.html"), allowingReadAccessTo: folder)
        return true
    }
}

/// Why the hidden reader couldn't look for an article.
enum ExtractError: LocalizedError {
    /// The build left the reader out.
    case noReader
    /// The reader didn't load, even when built again.
    case notReady

    var errorDescription: String? {
        switch self {
        case .noReader: "This copy of Spine is missing its reader. Install Spine again."
        case .notReady: "Spine couldn’t get ready to read this page. Try again."
        }
    }
}

/// Structured metadata from a full-page subscriber barrier or verification gate,
/// so Spine can show the real headline and prompt the reader to sign in rather
/// than saving subscription copy as an article.
struct BarrierInfo {
    let kind: String
    let meta: [String: Any]

    var isChallenge: Bool { kind == "challenge" }

    func string(_ key: String) -> String? {
        guard let value = meta[key] as? String, !value.isEmpty else { return nil }
        return value
    }
}

enum ExtractionOutcome {
    case article(ArticleContent)
    case barrier(BarrierInfo)
    case none
}

/// Finds the article in a page's HTML, with the extension's own extraction
/// (Readability, then a rebuild from an allowlist), in a web view of its own
/// that nobody sees. iOS can end that web view's process, often while Spine is
/// in the background, so a web view that fails is dropped and built again.
final class Extractor: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    static let shared = Extractor()

    private var webView: WKWebView?
    private var isReady = false
    private var waiting: [UUID: CheckedContinuation<Bool, Never>] = [:]

    /// The article in html, which came from url, or nil when there isn't one.
    func extract(html: String, url: URL, force: Bool = false) async throws -> ArticleContent? {
        if case .article(let content) = try await extractOutcome(html: html, url: url, force: force) {
            return content
        }
        return nil
    }

    /// Extracts an article or detects a subscriber barrier / verification gate.
    func extractOutcome(html: String, url: URL, force: Bool = false) async throws -> ExtractionOutcome {
        do {
            return try await attempt(html: html, url: url, force: force)
        } catch let error where error is WKError || error as? ExtractError == .notReady {
            // WebKit lost the reader, or it never loaded: build it again, once.
            log.notice("Extracting failed, with a new reader next: \(error.localizedDescription, privacy: .public)")
            return try await attempt(html: html, url: url, force: force)
        }
    }

    private func attempt(html: String, url: URL, force: Bool) async throws -> ExtractionOutcome {
        let webView = try await ready()
        do {
            let result = try await webView.callAsyncJavaScript(
                "return window.spine.command('extract', args)",
                arguments: ["args": ["html": html, "url": url.absoluteString, "force": force]],
                contentWorld: .page
            )
            guard let json = result as? [String: Any] else { return .none }
            if json["barrier"] as? Bool == true {
                let kind = json["kind"] as? String ?? "paywall"
                let meta = json["meta"] as? [String: Any] ?? [:]
                return .barrier(BarrierInfo(kind: kind, meta: meta))
            }
            guard json["html"] is String else { return .none }
            return .article(ArticleContent(json: json))
        } catch {
            drop(webView)
            throw error
        }
    }

    /// The hidden reader, once it has loaded, building it first if need be.
    private func ready() async throws -> WKWebView {
        if let webView, isReady { return webView }
        guard WebBundle.folder != nil else { throw ExtractError.noReader }
        let view = webView ?? build()
        let id = UUID()
        let loaded = await withCheckedContinuation { continuation in
            waiting[id] = continuation
            Task {
                try? await Task.sleep(for: .seconds(10))
                self.waiting.removeValue(forKey: id)?.resume(returning: false)
            }
        }
        guard loaded, view === webView else {
            drop(view)
            throw ExtractError.notReady
        }
        return view
    }

    private func build() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(self, name: "spine")
        // Nothing in a page it reads may load or run.
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), configuration: configuration)
        view.navigationDelegate = self
        webView = view
        isReady = false
        WebBundle.load(into: view)
        return view
    }

    /// Forgets a web view that failed, so the next extraction builds another.
    private func drop(_ view: WKWebView) {
        guard view === webView else { return }
        view.navigationDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "spine")
        webView = nil
        isReady = false
        settle(loaded: false)
    }

    private func settle(loaded: Bool) {
        let continuations = waiting.values
        waiting.removeAll()
        for continuation in continuations { continuation.resume(returning: loaded) }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        if type == "ready", let sender = message.webView, sender === webView {
            isReady = true
            settle(loaded: true)
        } else if type == "log" {
            log.debug("extractor: \(String(describing: body["message"] ?? ""), privacy: .public)")
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        log.notice("The extractor’s web view stopped; the next extraction builds another.")
        drop(webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        drop(webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        drop(webView)
    }
}

/// Opens a page in a hidden web view sharing the reader's on-device site
/// session, lets scripts and automatic checks settle, and captures the DOM.
final class Renderer {
    struct RenderedPage {
        let html: String
        let url: URL
        let challenged: Bool
    }

    static let shared = Renderer()

    func render(_ url: URL) async throws -> String {
        try await renderPage(url).html
    }

    func renderPage(_ url: URL) async throws -> RenderedPage {
        let job = RenderJob()
        return try await job.run(url)
    }
}

private final class RenderJob: NSObject, WKNavigationDelegate {
    private var finished: CheckedContinuation<Void, Error>?
    private var webView: WKWebView?
    private var settledOnce = false

    func run(_ url: URL) async throws -> Renderer.RenderedPage {
        let configuration = SiteSession.shared.makeConfiguration()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 402, height: 874), configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView
        defer {
            webView.stopLoading()
            webView.navigationDelegate = nil
            self.webView = nil
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            finished = continuation
            webView.load(URLRequest(url: url))
            Task {
                try? await Task.sleep(for: .seconds(25))
                self.finish(.failure(URLError(.timedOut)))
            }
        }
        settledOnce = true

        // Local/inline test pages need no network settling or challenge polling.
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "data" || scheme == "file" {
            let html = try await webView.callAsyncJavaScript(SiteSession.captureScript, contentWorld: .defaultClient) as? String ?? ""
            return Renderer.RenderedPage(html: html, url: webView.url ?? url, challenged: false)
        }

        // Poll briefly so JS-rendered articles hydrate and automatic Cloudflare
        // checks have a chance to clear and reload before we snapshot the DOM.
        var lastChallenged = false
        let start = ContinuousClock.now
        let deadline = start + .seconds(10)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(400))
            if webView.isLoading { continue }
            guard let probe = try? await webView.callAsyncJavaScript(SiteSession.readinessScript, contentWorld: .defaultClient) as? [String: Any] else {
                continue
            }
            let readyState = probe["readyState"] as? String ?? "loading"
            let challenged = probe["challenged"] as? Bool ?? false
            let paragraphs = (probe["paragraphs"] as? NSNumber)?.intValue ?? 0
            let hasBarrier = probe["hasBarrier"] as? Bool ?? false
            lastChallenged = challenged
            if challenged { continue }
            let elapsed = ContinuousClock.now - start
            if readyState == "complete", paragraphs >= 4 || hasBarrier || elapsed >= .milliseconds(1600) {
                break
            }
        }

        // In a world of its own, so nothing the page changed gets in the way.
        let html = try await webView.callAsyncJavaScript(SiteSession.captureScript, contentWorld: .defaultClient) as? String ?? ""
        return Renderer.RenderedPage(html: html, url: webView.url ?? url, challenged: lastChallenged)
    }

    private func finish(_ result: Result<Void, Error>) {
        finished?.resume(with: result)
        finished = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""
        return ["http", "https", "about", "data", "file"].contains(scheme) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // WebKit won't connect to some ports, such as 127.0.0.1:9. It shows an
        // empty page instead of failing, so the page itself never loaded.
        guard let url = webView.url, url.scheme != "about" else {
            return finish(.failure(URLError(.cannotConnectToHost)))
        }
        finish(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        // Ignore cancellations caused by a secondary redirect during settling.
        if settledOnce, (error as NSError).code == NSURLErrorCancelled { return }
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if settledOnce, (error as NSError).code == NSURLErrorCancelled { return }
        // iOS 27 WebKit rejects restricted ports (such as 127.0.0.1:9) with
        // WebKitErrorDomain 103 instead of landing on about:blank; report it
        // as the same connection failure so Library shows the unreachable copy.
        let nsError = error as NSError
        if nsError.domain == "WebKitErrorDomain", nsError.code == 103 {
            return finish(.failure(URLError(.cannotConnectToHost)))
        }
        finish(.failure(error))
    }
}
