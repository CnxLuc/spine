import Foundation
import Observation
import WebKit

/// A separate local page runs the same merge and encryption as the browser.
/// Only that page can ask for library files. The reader never gets the code.
@Observable
final class LibrarySync: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    static let shared: LibrarySync = {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "SpineMemorySyncVault") {
            var stored: Data?
            return LibrarySync(vault: Vault(
                read: { stored },
                write: { stored = $0; return true },
                delete: { stored = nil }
            ))
        }
        #endif
        return LibrarySync()
    }()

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
    /// While the server signs for a new library, before the first sync.
    private(set) var turningOn = false
    private(set) var status = ""
    @ObservationIgnored weak var reader: ReaderController?
    @ObservationIgnored private var page: WKWebView?
    @ObservationIgnored private var presencePage: WKWebView?
    @ObservationIgnored private var presenceReady = false
    @ObservationIgnored private var publishing = false
    @ObservationIgnored private var queuedPresence: (payload: [String: Any], didPublish: () -> Void)?
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var lastKnownVersion: String?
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

    /// Starts a library of this device's own, with a code nobody had to paste.
    func turnOn(_ newCode: () async throws -> String) async {
        guard !connected, !busy, !turningOn else { return }
        turningOn = true
        status = "Turning on sync…"
        defer { turningOn = false }
        do {
            pair(try await newCode())
        } catch {
            status = error.localizedDescription
        }
    }

    func disconnect() {
        pending?.cancel()
        stopLivePolling()
        discardPresencePage()
        queuedPresence = nil
        lastKnownVersion = nil
        stop()
        vault.delete()
        connected = false
        status = ""
        AppGroup.defaults.removeObject(forKey: "syncRemoved")
        AppGroup.defaults.removeObject(forKey: "syncSession")
    }

    private var pairingCode: String? {
        guard connected, let data = vault.read(),
              let code = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !code.isEmpty else { return nil }
        return code
    }

    func pairingCodeForCopy() -> String? { pairingCode }

    /// Only a full sync can ask Swift to read or change library files.
    private func syncPage(libraryAccess: Bool) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        if libraryAccess {
            configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "library")
        }
        #if DEBUG
        if let server = UserDefaults.standard.string(forKey: "SpineShareServer"), !server.isEmpty {
            configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "debugFetch")
            configuration.userContentController.addUserScript(WKUserScript(
                source: """
                window.fetch = async (url, init = {}) => {
                  const res = await window.webkit.messageHandlers.debugFetch.postMessage({
                    url: String(url),
                    method: init.method || 'GET',
                    headers: init.headers || {},
                    body: init.body ?? null
                  });
                  return new Response(res.status === 204 || res.status === 304 ? null : res.body, {
                    status: res.status,
                    headers: res.headers
                  });
                };
                """,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ))
        }
        #endif
        prepare(configuration)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        return view
    }

    private func warmPresencePage() {
        guard connected, presencePage == nil, let folder = WebBundle.folder else { return }
        let view = syncPage(libraryAccess: false)
        presencePage = view
        view.loadFileURL(folder.appendingPathComponent("sync.html"), allowingReadAccessTo: folder)
    }

    private func discardPresencePage() {
        presencePage?.navigationDelegate = nil
        #if DEBUG
        presencePage?.configuration.userContentController.removeScriptMessageHandler(forName: "debugFetch", contentWorld: .page)
        #endif
        presencePage?.stopLoading()
        presencePage = nil
        presenceReady = false
        publishing = false
    }

    func publishPresence(_ payload: [String: Any], didPublish: @escaping () -> Void = {}) {
        guard connected else { return }
        queuedPresence = (payload, didPublish)
        warmPresencePage()
        sendNextPresence()
    }

    /// Waits for queued presence to upload, for as long as iOS lets a closing app run.
    func presenceSent() async {
        for _ in 0..<200 where publishing || queuedPresence != nil {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
    }

    /// Serialize writes so a slow upload can't replace a newer page or a close.
    private func sendNextPresence() {
        guard !publishing, presenceReady, let view = presencePage,
              let next = queuedPresence, let code = pairingCode else { return }
        queuedPresence = nil
        publishing = true
        Task {
            guard view === presencePage else { return }
            let sent = try? await view.callAsyncJavaScript("return await window.publishPresence(code, payload)",
                arguments: ["code": code, "payload": next.payload], contentWorld: .page) as? Bool
            guard view === presencePage else { return }
            if sent == true { next.didPublish() }
            publishing = false
            sendNextPresence()
        }
    }

    func startLivePolling() {
        guard connected, polling == nil else { return }
        warmPresencePage()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                guard let self, self.connected, !Task.isCancelled else { return }
                await self.checkForRemoteChanges()
            }
        }
    }

    func stopLivePolling() {
        polling?.cancel()
        polling = nil
    }

    func checkForRemoteChanges() async {
        warmPresencePage()
        guard !busy, presenceReady, let view = presencePage, let code = pairingCode else { return }
        let version = lastKnownVersion
        let result = try? await view.callAsyncJavaScript("return await window.checkIndexChanged(code, knownVersion)",
            arguments: ["code": code, "knownVersion": version as Any? ?? NSNull()], contentWorld: .page) as? [String: Any]
        guard !Task.isCancelled, view === presencePage, !busy, version == lastKnownVersion, let result else { return }
        if result["version"] != nil { lastKnownVersion = result["version"] as? String }
        if result["changed"] as? Bool == true { refresh() }
    }

    func refresh() {
        guard connected || candidate != nil else { return }
        guard !busy else { again = true; return }
        guard let folder = WebBundle.folder else { status = "Sync is missing from this build."; return }
        pending?.cancel()
        busy = true
        status = "Syncing…"
        let view = syncPage(libraryAccess: true)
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
        #if DEBUG
        page?.configuration.userContentController.removeScriptMessageHandler(forName: "debugFetch", contentWorld: .page)
        #endif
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
            lastKnownVersion = nil
            status = connected ? "Sync paused. Spine will try again." : "Couldn’t pair. Check the code and your connection."
        }
        schedule(after: repeatSoon ? .seconds(2) : .seconds(60))
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let folder = WebBundle.folder, navigationAction.targetFrame?.isMainFrame == true,
              navigationAction.request.url == folder.appendingPathComponent("sync.html") else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let folder = WebBundle.folder, webView.url == folder.appendingPathComponent("sync.html") else { return }
        if webView === presencePage {
            presenceReady = true
            sendNextPresence()
            return
        }
        guard webView === page else { return }
        guard let code = candidate ?? pairingCode else {
            finish(false)
            return
        }
        Task {
            do {
                guard page === webView else { return }
                let version = try await webView.callAsyncJavaScript(
                    "await window.syncLibrary(code); return window.lastSyncedIndexVersion ?? null",
                    arguments: ["code": code], contentWorld: .page)
                guard page === webView else { return }
                lastKnownVersion = version as? String
                finish(true)
            } catch {
                if page === webView { finish(false) }
            }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if presencePage === webView { discardPresencePage() }
        if page === webView { finish(false) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if presencePage === webView { discardPresencePage() }
        if page === webView { finish(false) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if presencePage === webView { discardPresencePage() }
        if page === webView { finish(false) }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        #if DEBUG
        if message.name == "debugFetch",
           let server = UserDefaults.standard.string(forKey: "SpineShareServer"),
           let body = message.body as? [String: Any],
           let raw = body["url"] as? String,
           let parsed = URL(string: raw),
           let base = URL(string: server) {
            var comps = URLComponents(url: parsed, resolvingAgainstBaseURL: false)
            comps?.scheme = base.scheme
            comps?.host = base.host
            comps?.port = base.port
            guard let target = comps?.url else { replyHandler(nil, "Bad URL"); return }
            var req = URLRequest(url: target)
            req.httpMethod = body["method"] as? String ?? "GET"
            for (k, v) in body["headers"] as? [String: String] ?? [:] { req.setValue(v, forHTTPHeaderField: k) }
            if let text = body["body"] as? String { req.httpBody = Data(text.utf8) }
            Task {
                do {
                    let (data, response) = try await URLSession.shared.data(for: req)
                    let http = response as? HTTPURLResponse
                    var hdrs: [String: String] = [:]
                    for (k, v) in http?.allHeaderFields ?? [:] { hdrs[String(describing: k)] = String(describing: v) }
                    replyHandler([
                        "status": http?.statusCode ?? 500,
                        "headers": hdrs,
                        "body": String(data: data, encoding: .utf8) ?? ""
                    ], nil)
                } catch {
                    replyHandler(nil, error.localizedDescription)
                }
            }
            return
        }
        #endif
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
