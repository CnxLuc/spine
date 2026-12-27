import Foundation
import Observation
import WebKit

/// A separate local page runs the same merge and encryption as the browser.
/// Only that page can ask for library files. The reader never gets the code.
@Observable
final class LibrarySync: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    static let shared = LibrarySync()

    /// Where the pairing code is kept. The unit tests keep it in memory: a
    /// build that isn't signed, as on GitHub, has no Keychain.
    struct Vault {
        var read: () -> Data?
        var write: (Data) -> Bool
        var delete: () -> Void

        static let keychain = Vault(
            read: { Keychain.read("librarySync") },
            write: { Keychain.write($0, "librarySync") },
            delete: { Keychain.delete("librarySync") }
        )
    }

    private(set) var connected: Bool
    private(set) var busy = false
    private(set) var status = ""
    @ObservationIgnored weak var reader: ReaderController?
    @ObservationIgnored private var page: WKWebView?
    @ObservationIgnored private var candidate: String?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var again = false
    @ObservationIgnored private let vault: Vault
    /// Tests answer for the server from here, before the sync page loads.
    @ObservationIgnored var prepare: (WKWebViewConfiguration) -> Void = { _ in }

    init(vault: Vault = .keychain) {
        self.vault = vault
        connected = vault.read() != nil
        super.init()
    }

    func schedule(after delay: Duration = .seconds(2)) {
        guard connected else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            refresh()
        }
    }

    func pair(_ code: String) {
        guard !connected, !busy else { return }
        candidate = code
        refresh()
    }

    func disconnect() {
        pending?.cancel()
        stop()
        vault.delete()
        connected = false
        status = ""
        AppGroup.defaults.removeObject(forKey: "syncRemoved")
        AppGroup.defaults.removeObject(forKey: "syncSession")
    }

    func refresh() {
        guard connected || candidate != nil else { return }
        guard !busy else { again = true; return }
        guard let folder = WebBundle.folder else { status = "Sync is missing from this build."; return }
        pending?.cancel()
        busy = true
        status = "Syncing…"
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "library")
        prepare(configuration)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        page = view
        view.loadFileURL(folder.appendingPathComponent("sync.html"), allowingReadAccessTo: folder)
        watchdog = Task {
            try? await Task.sleep(for: .seconds(300))
            if !Task.isCancelled, page === view { finish(false) }
        }
    }

    /// Triggers an immediate sync pass and suspends until it settles, for pull-to-refresh.
    func refreshAndWait() async {
        guard connected else { return }
        refresh()
        while busy && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(80))
        }
    }

    private func stop() {
        watchdog?.cancel()
        watchdog = nil
        page?.navigationDelegate = nil
        page?.configuration.userContentController.removeScriptMessageHandler(forName: "library", contentWorld: .page)
        page = nil
        candidate = nil
        busy = false
        again = false
    }

    private func finish(_ success: Bool) {
        let repeatSoon = again
        stop()
        if success {
            status = "Last synced " + Date().formatted(date: .abbreviated, time: .shortened)
        } else {
            status = connected ? "Sync paused. Spine will try again." : "Couldn’t pair. Check the code and your connection."
        }
        schedule(after: repeatSoon ? .seconds(2) : .seconds(60))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === page else { return }
        guard let code = candidate ?? vault.read().flatMap({ String(data: $0, encoding: .utf8) }) else {
            finish(false)
            return
        }
        Task {
            do {
                _ = try await webView.callAsyncJavaScript("return await window.syncLibrary(code)",
                    arguments: ["code": code], contentWorld: .page)
                guard page === webView else { return }
                finish(true)
            } catch {
                if page === webView { finish(false) }
            }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if page === webView { finish(false) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if page === webView { finish(false) }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        guard let page, message.webView === page, message.frameInfo.isMainFrame,
              page.url?.isFileURL == true, page.url?.lastPathComponent == "sync.html",
              let body = message.body as? [String: Any], let type = body["type"] as? String else {
            replyHandler(nil, "Unavailable")
            return
        }
        let library = Library.shared
        do {
            switch type {
            case "scan":
                replyHandler(library.syncRows(), nil)
            case "paired":
                if let candidate {
                    guard vault.write(Data(candidate.utf8)) else { throw CocoaError(.fileWriteUnknown) }
                    connected = true
                    self.candidate = nil
                }
                replyHandler(true, nil)
            case "read":
                guard let url = (body["url"] as? String).flatMap(URL.init(string:)),
                      let content = library.content(ArticleRecord.id(for: url)) else { throw CocoaError(.fileReadUnknown) }
                replyHandler(content.json, nil)
            case "readNotes", "readBookManifest", "readBookChapter", "readBookMap", "readChapterNotes":
                guard let url = body["url"] as? String else { throw CocoaError(.fileReadUnknown) }
                let value: Any?
                switch type {
                case "readNotes": value = library.syncReadNotes(url: url)
                case "readBookManifest": value = library.syncReadBookManifest(url: url)
                case "readBookMap": value = library.syncReadBookMap(url: url)
                default:
                    guard let key = body["chapterId"] as? String else { throw CocoaError(.fileReadUnknown) }
                    value = type == "readBookChapter" ? library.syncReadBookChapter(url: url, chapterId: key)
                        : library.syncReadChapterNotes(url: url, chapterId: key)
                }
                replyHandler(value ?? NSNull(), nil)
            case "readReadingSpeed":
                replyHandler(ReadingSpeedStore.shared.syncPayload() ?? NSNull(), nil)
            case "applyReadingSpeed":
                guard connected, let profile = body["profile"] as? [String: Any] else { throw CocoaError(.fileWriteUnknown) }
                let changed = ReadingSpeedStore.shared.applySynced(profile)
                if changed { reader?.refreshReadingSpeed() }
                replyHandler(changed, nil)
            case "apply":
                guard connected else { throw CocoaError(.fileWriteUnknown) }
                replyHandler(try library.applySync(body), nil)
            default: replyHandler(nil, "Unknown request")
            }
        } catch { replyHandler(nil, "Couldn’t sync this item.") }
    }
}
