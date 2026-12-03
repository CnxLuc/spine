import Foundation
import WebKit

/// Where the reader's web files live in the app.
enum WebBundle {
    static var folder: URL { Bundle.main.url(forResource: "Web", withExtension: nil)! }
    static var page: URL { folder.appendingPathComponent("reader.html") }
}

/// Finds the article in a page's HTML, with the extension's own extraction
/// (Readability, then a rebuild from an allowlist), in a web view of its own
/// that nobody sees.
final class Extractor: NSObject, WKScriptMessageHandler {
    static let shared = Extractor()

    private var webView: WKWebView?
    private var isReady = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private func ready() async -> WKWebView {
        if let webView, isReady { return webView }
        if webView == nil {
            let configuration = WKWebViewConfiguration()
            configuration.userContentController.add(self, name: "spine")
            // Nothing in a page it reads may load or run.
            configuration.websiteDataStore = .nonPersistent()
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), configuration: configuration)
            view.loadFileURL(WebBundle.page, allowingReadAccessTo: WebBundle.folder)
            webView = view
        }
        await withCheckedContinuation { waiting.append($0) }
        return webView!
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        if type == "ready" {
            isReady = true
            let continuations = waiting
            waiting = []
            for continuation in continuations { continuation.resume() }
        } else if type == "log" {
            log.debug("extractor: \(String(describing: body["message"] ?? ""), privacy: .public)")
        }
    }

    /// The article in html, which came from url, or nil when there isn't one.
    func extract(html: String, url: URL, force: Bool = false) async throws -> ArticleContent? {
        let webView = await ready()
        let result = try await webView.callAsyncJavaScript(
            "return window.spine.command('extract', args)",
            arguments: ["args": ["html": html, "url": url.absoluteString, "force": force]],
            contentWorld: .page
        )
        guard let json = result as? [String: Any], json["html"] is String else { return nil }
        return ArticleContent(json: json)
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
        finish(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }
}
