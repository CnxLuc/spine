import SwiftUI
import WebKit

struct LensInfo: Equatable {
    var minutes: Int?
    var waiting = false
    var unavailable = false
    var empty = false
}

/// Where ChatGPT is with this article, as the reader reports it.
struct AIStatus: Equatable {
    var state = "idle"
    var progress: Double?
    var phase: String?
    var message: String?
    var code: String?
    var model: String?
    var at: Date?
    var cached = false
    var supercut: Int?
    var words = 0

    var working: Bool { state == "reading" || state == "bridging" }
}

struct Meter: Equatable {
    var fraction: Double = 0
    var left = 0
    var finished = false
}

/// Where the reader sits in a two-page book spread, as `reader.js` reports it.
struct SpreadState: Equatable, Sendable {
    var active = false
    var spread = 0
    var spreads = 0
    var leftPage = 0
    var rightPage = 0
    var totalPages = 0

    /// Compact folio label for the chrome, e.g. “p. 3–4 / 18” or “p. 1 / 1”.
    var folioLabel: String {
        guard active, totalPages > 0, leftPage > 0 else { return "" }
        if rightPage > leftPage, rightPage <= totalPages {
            return "p. \(leftPage)–\(rightPage) / \(totalPages)"
        }
        return "p. \(leftPage) / \(totalPages)"
    }

    /// Spoken folio label for VoiceOver.
    var spokenFolio: String {
        guard active, totalPages > 0, leftPage > 0 else { return "" }
        if rightPage > leftPage, rightPage <= totalPages {
            return "Pages \(leftPage) to \(rightPage) of \(totalPages)"
        }
        return "Page \(leftPage) of \(totalPages)"
    }
}

struct SectionEntry: Identifiable, Equatable, Hashable {
    let index: Int
    let heading: String
    let synthetic: Bool
    let back: Bool
    let summary: String?
    let minutes: Int?
    let done: Double
    let current: Bool
    var id: Int { index }
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    var action: String?
    var label: String?
}

struct ImageItem: Identifiable {
    let id = UUID()
    let src: URL
    let preview: URL?
    let caption: String
    let alt: String
    let rect: CGRect
}

/// The groupings a list can show in, as the reader offers them.
struct RegroupChoice: Identifiable, Equatable {
    struct Option: Identifiable, Equatable {
        let index: Int
        let name: String
        let about: String
        let checked: Bool
        var id: Int { index }
    }

    let id = UUID()
    let list: Int
    let sentence: String
    let options: [Option]
}

struct Footnote: Identifiable, Equatable {
    let id = UUID()
    let anchor: String
    var number: Int?
    let label: String
    let text: String
}

/// The reader's web view and everything it reports, for the SwiftUI chrome
/// around it. It also carries the reader's requests to ChatGPT and streams
/// the replies back, so tokens never enter the web view.
@Observable
final class ReaderController: NSObject {
    let webView: WKWebView

    private(set) var isReady = false
    private(set) var isOpen = false
    private(set) var articleID: String?

    var lens: Lens = .read
    var lenses: [Lens: LensInfo] = [:]
    var ai = AIStatus()
    var pastTitle = false
    var meter = Meter()
    var spread = SpreadState()
    var isReflowing = false
    var sections: [SectionEntry] = []
    var currentSection: Int?
    var chromeHidden = false
    var toast: Toast?
    var image: ImageItem?
    var footnote: Footnote?
    var regroup: RegroupChoice?
    var requestedPanel: String?
    var link: URL?

    @ObservationIgnored private var readyWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var asks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var offsetObservation: NSKeyValueObservation?
    @ObservationIgnored private var lastOffset: CGFloat = 0
    @ObservationIgnored private var travel: CGFloat = 0
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var reflowWatchdog: Task<Void, Never>?
    @ObservationIgnored private var lastSentLayout: ReaderWebLayout?
    /// What a tap on Up next at the end of the page does.
    @ObservationIgnored var onNext: (() -> Void)?
    /// The words of the preview the reader shows, if it shows one: the whole
    /// piece can replace it in the library while the page is open.
    @ObservationIgnored private(set) var shownPreview: Int?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.dataDetectorTypes = []
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.suppressesIncrementalRendering = false
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: Self.screenBounds, configuration: configuration)
        webView.isOpaque = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.keyboardDismissMode = .onDrag
        webView.allowsLinkPreview = true
        webView.allowsBackForwardNavigationGestures = false
        #if DEBUG
        webView.isInspectable = true
        #endif
        self.webView = webView
        super.init()
        configuration.userContentController.add(MessageProxy(self), name: "spine")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        WebBundle.load(into: webView)
        offsetObservation = webView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
            MainActor.assumeIsolated { self?.scrolled(scrollView) }
        }
    }

    deinit {
        offsetObservation?.invalidate()
    }

    /// The screen's size, to lay the reader out before it's on screen.
    private static var screenBounds: CGRect {
        let screen = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.screen }.first
        return screen?.bounds ?? CGRect(x: 0, y: 0, width: 402, height: 874)
    }

    func ready() async {
        // A build without its reader never gets ready, and says so where it opens.
        if isReady || WebBundle.folder == nil { return }
        await withCheckedContinuation { readyWaiters.append($0) }
    }

    // MARK: Driving the reader

    /// Opens an article and returns how many words the reader counts in it.
    @discardableResult
    func open(_ record: ArticleRecord, content: ArticleContent, notes: Any?, position: [String: Any]?,
              settings: [String: Any], access: [String: Any], insets: EdgeInsets,
              layout: ReaderWebLayout? = nil) async -> Int? {
        guard WebBundle.folder != nil else {
            showToast(Toast(message: ExtractError.noReader.localizedDescription), for: 8)
            return nil
        }
        reflowWatchdog?.cancel()
        reflowWatchdog = nil
        isReflowing = false
        spread = SpreadState()
        updateScrollBehavior(spreadActive: layout?.mode == "spread")
        await ready()
        guard !Task.isCancelled else { return nil }
        articleID = record.id
        LibrarySync.shared.reader = self
        var payload: [String: Any] = [
            "content": content.json,
            "articleID": record.id,
            "highlights": Library.shared.highlights(record.id),
            "notes": notes ?? NSNull(),
            "position": position ?? NSNull(),
            "settings": settings,
            "access": access,
            "insets": [
                "top": insets.top,
                "bottom": insets.bottom,
                "left": insets.leading,
                "right": insets.trailing,
            ],
        ]
        if let layout {
            payload["layout"] = layout.payload
            lastSentLayout = layout
        }
        let opened = await command("open", payload) as? [String: Any]
        isOpen = true
        if Task.isCancelled {
            await close()
            resetTransientUI()
            return nil
        }
        let words = (opened?["words"] as? NSNumber)?.intValue
        shownPreview = content.isPreview ? words ?? content.words : nil
        return words
    }

    /// Closes the article, saving where the reader got to.
    func close() async {
        reflowWatchdog?.cancel()
        reflowWatchdog = nil
        isReflowing = false
        for task in asks.values { task.cancel() }
        asks.removeAll()
        updateBackgroundTask()
        lastSentLayout = nil
        guard isOpen else { return }
        _ = await command("save")
        _ = await command("close")
        isOpen = false
    }

    /// Resets per-article chrome state when switching articles or returning to the library.
    func resetTransientUI() {
        reflowWatchdog?.cancel()
        reflowWatchdog = nil
        articleID = nil
        shownPreview = nil
        onNext = nil
        lens = ReaderSettings.shared.lens
        lenses = [:]
        ai = AIStatus()
        pastTitle = false
        meter = Meter()
        spread = SpreadState()
        updateScrollBehavior(spreadActive: false)
        isReflowing = false
        sections = []
        currentSection = nil
        chromeHidden = false
        footnote = nil
        regroup = nil
        requestedPanel = nil
        image = nil
        link = nil
        toastTask?.cancel()
        toast = nil
        lastSentLayout = nil
        lastOffset = 0
        travel = 0
    }

    @discardableResult
    func command(_ name: String, _ args: [String: Any] = [:]) async -> Any? {
        do {
            return try await webView.callAsyncJavaScript(
                "return window.spine.command(name, args)",
                arguments: ["name": name, "args": args],
                contentWorld: .page
            )
        } catch {
            log.error("Reader command \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func send(_ name: String, _ args: [String: Any] = [:]) {
        Task { _ = await command(name, args) }
    }

    func setLens(_ lens: Lens) {
        guard lens != self.lens else { return }
        self.lens = lens
        send("lens", ["lens": lens.rawValue])
    }

    func setInsets(_ insets: EdgeInsets) {
        send("insets", [
            "top": insets.top,
            "bottom": insets.bottom,
            "left": insets.leading,
            "right": insets.trailing,
        ])
    }

    func setLayout(_ layout: ReaderWebLayout, force: Bool = false) {
        guard force || layout != lastSentLayout else { return }
        lastSentLayout = layout
        updateScrollBehavior(spreadActive: layout.mode == "spread")
        send("layout", layout.payload)
    }

    private func updateScrollBehavior(spreadActive: Bool) {
        // In Book Spread mode, page turns pivot directly around the center spine;
        // lock the outer WKScrollView so it never rubber-bands or glides sideways
        // during a page-turn drag.
        webView.scrollView.isScrollEnabled = !spreadActive
        webView.scrollView.bounces = !spreadActive
    }

    func turnPage(_ delta: Int) {
        send("turnPage", ["delta": delta])
    }

    func contents() async -> [SectionEntry] {
        guard let list = await command("contents") as? [[String: Any]] else { return sections }
        return list.compactMap(Self.section)
    }

    func exportText(_ kind: String) async -> String {
        await command("export", ["kind": kind]) as? String ?? ""
    }

    func capabilities() async -> (supercut: Bool, outline: Bool) {
        let result = await command("capabilities") as? [String: Any]
        return (result?["supercut"] as? Bool ?? false, result?["outline"] as? Bool ?? false)
    }

    func showToast(_ toast: Toast, for seconds: Double = 3.2) {
        toastTask?.cancel()
        withAnimation(.spring(duration: 0.35)) { self.toast = toast }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { self.toast = nil }
        }
    }

    func setChrome(hidden: Bool) {
        guard hidden != chromeHidden else { return }
        withAnimation(.spring(duration: 0.38, bounce: 0.05)) { chromeHidden = hidden }
    }

    // MARK: Scrolling

    private func scrolled(_ scrollView: UIScrollView) {
        // Fold/unfold reflows and horizontal book-spread paging should never flicker chrome.
        guard !isReflowing, !spread.active else {
            lastOffset = scrollView.contentOffset.y
            travel = 0
            return
        }
        let y = scrollView.contentOffset.y
        let end = scrollView.contentSize.height - scrollView.bounds.height
        let delta = y - lastOffset
        lastOffset = y
        // Near the top and at the very end, the chrome is always there.
        if y < 80 || y > end - 80 {
            travel = 0
            setChrome(hidden: false)
            return
        }
        guard scrollView.isTracking || scrollView.isDecelerating || scrollView.isDragging else { return }
        if delta > 0 {
            travel = max(0, travel) + delta
            if travel > 28 { setChrome(hidden: true) }
        } else if delta < 0 {
            travel = min(0, travel) + delta
            if travel < -44 { setChrome(hidden: false) }
        }
    }

    // MARK: Messages from the reader

    fileprivate func receive(_ body: [String: Any]) {
        guard let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            isReady = true
            let waiters = readyWaiters
            readyWaiters = []
            waiters.forEach { $0.resume() }
        case "log":
            log.notice("reader: \(String(describing: body["message"] ?? ""), privacy: .public)")
        case "lenses":
            if let name = body["lens"] as? String, let lens = Lens(rawValue: name) { self.lens = lens }
            if let info = body["lenses"] as? [String: [String: Any]] {
                var next: [Lens: LensInfo] = [:]
                for (key, value) in info {
                    guard let lens = Lens(rawValue: key) else { continue }
                    next[lens] = LensInfo(
                        minutes: (value["minutes"] as? NSNumber)?.intValue,
                        waiting: value["waiting"] as? Bool ?? false,
                        unavailable: value["unavailable"] as? Bool ?? false,
                        empty: value["empty"] as? Bool ?? false
                    )
                }
                if next != lenses { withAnimation(.easeOut(duration: 0.2)) { lenses = next } }
            }
        case "ai":
            var status = AIStatus()
            status.state = body["state"] as? String ?? "idle"
            status.progress = (body["progress"] as? NSNumber)?.doubleValue
            status.phase = body["phase"] as? String
            status.message = body["message"] as? String
            status.code = body["code"] as? String
            status.model = body["model"] as? String
            status.at = (body["at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
            status.cached = body["cached"] as? Bool ?? false
            status.supercut = (body["supercut"] as? NSNumber)?.intValue
            status.words = (body["words"] as? NSNumber)?.intValue ?? 0
            withAnimation(.spring(duration: 0.4)) { ai = status }
        case "meter":
            meter = Meter(
                fraction: (body["fraction"] as? NSNumber)?.doubleValue ?? 0,
                left: (body["left"] as? NSNumber)?.intValue ?? 0,
                finished: body["finished"] as? Bool ?? false
            )
        case "spread":
            let next = SpreadState(
                active: body["active"] as? Bool ?? false,
                spread: (body["spread"] as? NSNumber)?.intValue ?? 0,
                spreads: (body["spreads"] as? NSNumber)?.intValue ?? 0,
                leftPage: (body["leftPage"] as? NSNumber)?.intValue ?? 0,
                rightPage: (body["rightPage"] as? NSNumber)?.intValue ?? 0,
                totalPages: (body["totalPages"] as? NSNumber)?.intValue ?? 0
            )
            if next != spread {
                withAnimation(.easeInOut(duration: 0.2)) { spread = next }
            }
            updateScrollBehavior(spreadActive: next.active)
        case "reflow":
            let active = body["active"] as? Bool ?? false
            reflowWatchdog?.cancel()
            reflowWatchdog = nil
            isReflowing = active
            if active {
                reflowWatchdog = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, let self, self.isReflowing else { return }
                    self.isReflowing = false
                    self.lastOffset = self.webView.scrollView.contentOffset.y
                    self.travel = 0
                }
            } else {
                lastOffset = webView.scrollView.contentOffset.y
                travel = 0
            }
        case "title":
            withAnimation(.easeInOut(duration: 0.25)) { pastTitle = body["past"] as? Bool ?? false }
        case "sections":
            sections = (body["sections"] as? [[String: Any]] ?? []).compactMap(Self.section)
        case "section":
            currentSection = (body["index"] as? NSNumber)?.intValue
        case "position":
            if body["moved"] as? Bool == false && LibrarySync.shared.connected { return }
            // Skip saving if the article was just deleted from the library.
            guard let id = articleID, Library.shared.record(id) != nil else { return }
            let ratio = (body["ratio"] as? NSNumber)?.doubleValue ?? 0
            Library.shared.savePosition(id, n: (body["n"] as? NSNumber)?.intValue, letter: (body["letter"] as? NSNumber)?.intValue, ratio: ratio, preview: shownPreview)
        case "highlights":
            guard let id = articleID, body["articleID"] as? String == id,
                  Library.shared.record(id) != nil, let items = body["items"] as? [[String: Any]] else { return }
            do {
                try Library.shared.saveHighlights(id, items)
                Haptics.tap("soft")
            } catch {
                showToast(Toast(message: "Couldn’t save highlights on this device."), for: 4)
            }
        case "notes":
            guard let id = articleID, let notes = body["notes"] else { return }
            Library.shared.saveNotes(id, notes, supercut: (body["supercut"] as? NSNumber)?.intValue, outline: (body["outline"] as? NSNumber)?.intValue)
        case "setting":
            if body["name"] as? String == "lens", let value = body["value"] as? String, let lens = Lens(rawValue: value) {
                ReaderSettings.shared.lens = lens
            }
        case "toast":
            guard let message = body["message"] as? String else { return }
            showToast(Toast(message: message, action: body["action"] as? String, label: body["label"] as? String), for: body["action"] == nil ? 3.2 : 5)
        case "haptic":
            Haptics.tap(body["style"] as? String ?? "light")
        case "link":
            guard let href = body["href"] as? String, let url = URL(string: href), ["http", "https"].contains(url.scheme ?? "") else {
                if let href = body["href"] as? String, let url = URL(string: href), url.scheme == "mailto" { UIApplication.shared.open(url) }
                return
            }
            link = url
        case "image":
            guard let src = (body["src"] as? String).flatMap(URL.init(string:)) else { return }
            let rect = body["rect"] as? [String: Any] ?? [:]
            func number(_ key: String) -> CGFloat { CGFloat((rect[key] as? NSNumber)?.doubleValue ?? 0) }
            image = ImageItem(
                src: src,
                preview: (body["preview"] as? String).flatMap(URL.init(string:)),
                caption: body["caption"] as? String ?? "",
                alt: body["alt"] as? String ?? "",
                rect: CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
            )
        case "regroup":
            let options = (body["options"] as? [[String: Any]] ?? []).enumerated().map { index, option in
                RegroupChoice.Option(index: index, name: option["name"] as? String ?? "", about: option["about"] as? String ?? "", checked: option["checked"] as? Bool ?? false)
            }
            regroup = RegroupChoice(list: (body["list"] as? NSNumber)?.intValue ?? 0, sentence: body["sentence"] as? String ?? "", options: options)
        case "footnote":
            footnote = Footnote(
                anchor: body["anchor"] as? String ?? "",
                number: (body["number"] as? NSNumber)?.intValue,
                label: body["label"] as? String ?? "",
                text: body["text"] as? String ?? ""
            )
            Haptics.tap("light")
        case "tap":
            setChrome(hidden: !chromeHidden)
        case "panel":
            if let name = body["panel"] as? String { requestedPanel = name }
        case "escape":
            requestedPanel = "escape"
        case "next":
            Haptics.tap("light")
            onNext?()
        case "ask":
            guard let id = (body["id"] as? NSNumber)?.intValue, let kind = body["kind"] as? String, let user = body["user"] as? String else { return }
            ask(id: id, kind: kind, user: user)
        case "cancel":
            if let id = (body["id"] as? NSNumber)?.intValue {
                asks[id]?.cancel()
                asks[id] = nil
                updateBackgroundTask()
            }
        default:
            break
        }
    }

    private static func section(_ entry: [String: Any]) -> SectionEntry? {
        guard let index = (entry["index"] as? NSNumber)?.intValue else { return nil }
        return SectionEntry(
            index: index,
            heading: entry["heading"] as? String ?? "",
            synthetic: entry["synthetic"] as? Bool ?? false,
            back: entry["back"] as? Bool ?? false,
            summary: entry["summary"] as? String,
            minutes: (entry["minutes"] as? NSNumber)?.intValue,
            done: (entry["done"] as? NSNumber)?.doubleValue ?? 0,
            current: entry["current"] as? Bool ?? false
        )
    }

    // MARK: ChatGPT

    private func ask(id: Int, kind: String, user: String) {
        asks[id] = Task { [weak self] in
            do {
                let reply = try await ChatGPTClient.read(kind: kind, user: user) { delta in
                    self?.deliver(id, ["type": "delta", "text": delta])
                }
                self?.deliver(id, ["type": "done", "text": reply.text, "model": reply.model])
            } catch is CancellationError {
                // The reader stopped it.
            } catch let error as ReadError {
                self?.deliver(id, ["type": "error", "code": error.code, "message": error.message])
            } catch {
                self?.deliver(id, ["type": "error", "code": "network", "message": "ChatGPT couldn’t be reached. Check your connection and try again."])
            }
            self?.asks[id] = nil
            self?.updateBackgroundTask()
        }
        updateBackgroundTask()
    }

    private func deliver(_ id: Int, _ message: [String: Any]) {
        webView.callAsyncJavaScript(
            "window.spineNative.deliver(id, message)",
            arguments: ["id": id, "message": message],
            in: nil,
            in: .page
        ) { _ in }
    }

    /// A read that's under way keeps going for a while if the reader switches apps.
    private func updateBackgroundTask() {
        if !asks.isEmpty, backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Reading with ChatGPT") { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    UIApplication.shared.endBackgroundTask(self.backgroundTask)
                    self.backgroundTask = .invalid
                }
            }
        } else if asks.isEmpty, backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}

// MARK: - Navigation

extension ReaderController: WKNavigationDelegate, WKUIDelegate {
    /// The reader's own page loads; anything else opens in Safari's sheet.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        if url.isFileURL || url.scheme == "about" { return .allow }
        if ["http", "https"].contains(url.scheme ?? "") { link = url }
        return .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, ["http", "https"].contains(url.scheme ?? "") { link = url }
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The phone reclaimed the reader's memory; load it again.
        reflowWatchdog?.cancel()
        reflowWatchdog = nil
        isReady = false
        isOpen = false
        isReflowing = false
        spread = SpreadState()
        updateScrollBehavior(spreadActive: false)
        lastSentLayout = nil
        WebBundle.load(into: webView)
    }
}

/// Holds the controller weakly, so the web view's handlers don't keep it alive.
private final class MessageProxy: NSObject, WKScriptMessageHandler {
    weak var controller: ReaderController?

    init(_ controller: ReaderController) {
        self.controller = controller
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        controller?.receive(body)
    }
}

/// One reader kept warm, so an article opens without waiting for the web view.
enum ReaderPool {
    private static var warm: ReaderController?

    static func prewarm() {
        if warm == nil { warm = ReaderController() }
    }

    static func take() -> ReaderController {
        let controller = warm ?? ReaderController()
        warm = nil
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            prewarm()
        }
        return controller
    }
}
