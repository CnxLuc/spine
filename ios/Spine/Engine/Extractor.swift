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
        do {
            return try await attempt(html: html, url: url, force: force)
        } catch let error where error is WKError || error as? ExtractError == .notReady {
            // WebKit lost the reader, or it never loaded: build it again, once.
            log.notice("Extracting failed, with a new reader next: \(error.localizedDescription, privacy: .public)")
            return try await attempt(html: html, url: url, force: force)
        }
    }

    private func attempt(html: String, url: URL, force: Bool) async throws -> ArticleContent? {
        let webView = try await ready()
        do {
            let result = try await webView.callAsyncJavaScript(
                "return window.spine.command('extract', args)",
                arguments: ["args": ["html": html, "url": url.absoluteString, "force": force]],
                contentWorld: .page
            )
            guard let json = result as? [String: Any], json["html"] is String else { return nil }
            return ArticleContent(json: json)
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

/// Opens a page in a hidden web view and lets its scripts run, for articles a
/// page only builds once it's loaded.
final class Renderer {
    static let shared = Renderer()

    func render(_ url: URL) async throws -> String {
        let job = RenderJob()
        return try await job.run(url)
    }
}

private final class RenderJob: NSObject, WKNavigationDelegate {
    /// The page's HTML, with the divs it shows inline marked, as the share
    /// extension marks them (ShareExtension/Preprocess.js): in the HTML alone,
    /// every div is a block.
    private static let pageScript = """
        const inline = [...document.getElementsByTagName('div')].filter(div => getComputedStyle(div).display === 'inline');
        for (const div of inline) div.setAttribute('data-spine-inline', '');
        return document.documentElement.outerHTML;
        """

    private var finished: CheckedContinuation<Void, Error>?
    private var webView: WKWebView?

    func run(_ url: URL) async throws -> String {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 402, height: 874), configuration: configuration)
        webView.customUserAgent = Fetcher.userAgent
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
        // Give the page's scripts a moment to put the article in place.
        try await Task.sleep(for: .seconds(1.2))
        // In a world of its own, so nothing the page changed gets in the way.
        let html = try await webView.callAsyncJavaScript(Self.pageScript, contentWorld: .defaultClient)
        return html as? String ?? ""
    }

    private func finish(_ result: Result<Void, Error>) {
        finished?.resume(with: result)
        finished = nil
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
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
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
