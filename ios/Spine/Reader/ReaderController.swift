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
    /// A page is in the air.
    var turning = false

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

/// The pace the page works out its times at.
private struct ReadingPace: Equatable {
    let wpm: Double
    let enabled: Bool

    init(for url: URL?) {
        enabled = ReaderSettings.shared.learnReadingSpeed
        wpm = ReadingSpeedStore.shared.effectiveWPM(for: url, enabled: enabled)
    }

    var payload: [String: Any] { ["wpm": wpm, "enabled": enabled] }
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
    var canJump: Bool = true

    static func message(_ body: [String: Any]) -> Footnote {
        Footnote(anchor: body["anchor"] as? String ?? "", number: (body["number"] as? NSNumber)?.intValue,
                 label: body["label"] as? String ?? "", text: body["text"] as? String ?? "",
                 canJump: body["canJump"] as? Bool ?? true)
    }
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

    private(set) var manifest: BookManifest?
    private(set) var bookMap: BookMapData?
    private(set) var bookMode: BookMode = .nonfiction
    var isBook: Bool { manifest != nil }
    private(set) var currentChapterID: String?
    private(set) var currentChapterIndex = 0
    var chapterCount: Int { manifest?.chapters.count ?? 0 }
    var currentChapterTitle: String { manifest?.chapters[currentChapterIndex].title ?? "" }
    var currentBookPart: String? { manifest?.chapters[currentChapterIndex].part }
    private(set) var bookRatio: Double = 0
    private(set) var currentSentenceN: Int?
    private var currentLetter: Int?
    private var chapterRatio = 0.0
    var chapterBoundaryEvent: (direction: String, trigger: String, token: UUID)?
    var jumpBackStack: [BookPlace] = []
    private(set) var marksRevision = 0
    private(set) var editionRevision = 0

    // Stop the outgoing page's final writes from undoing a synced reset.
    func invalidateEdition() {
        articleID = nil
        editionRevision += 1
    }

    @ObservationIgnored private var openingChapter = false
    @ObservationIgnored private var upcomingChapter: BookChapterContent?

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
    /// Words the reader chose Ask for, on their way to the chat.
    var pendingAsk: ChatPassage?
    var link: URL?
    var signInRequestToken: UUID?

    @ObservationIgnored private var readyWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var asks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var offsetObservation: NSKeyValueObservation?
    @ObservationIgnored private var lastOffset: CGFloat = 0
    @ObservationIgnored private var travel: CGFloat = 0
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var reflowWatchdog: Task<Void, Never>?
    @ObservationIgnored private var lastSentLayout: ReaderWebLayout?
    /// The address of the piece that's open, to time it at the reader's pace in it.
    @ObservationIgnored private var activeDocURL: URL?
    @ObservationIgnored private var lastSentSpeed: ReadingPace?
    /// Whether the page is in front of the reader, not under a sheet or away
    /// in the background. Only then does reading time count.
    @ObservationIgnored private var readingActive = true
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
              layout: ReaderWebLayout? = nil, book: [String: Any]? = nil) async -> Int? {
        guard WebBundle.folder != nil else {
            showToast(Toast(message: ExtractError.noReader.localizedDescription), for: 8)
            return nil
        }
        reflowWatchdog?.cancel()
        reflowWatchdog = nil
        isReflowing = false
        spread = SpreadState()
        updateScrollBehavior(spreadActive: layout?.turnsPages ?? false)
        await ready()
        guard !Task.isCancelled else { return nil }
        articleID = record.id
        activeDocURL = record.url
        LibrarySync.shared.reader = self
        let speed = ReadingPace(for: record.url)
        lastSentSpeed = speed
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
            "readingSpeed": speed.payload.merging(["docKey": Canonical.syncURL(record.url).absoluteString]) { _, new in new },
        ]
        payload["sharedBy"] = record.sharedBy
        if let book, let chapter = currentChapterID {
            payload["book"] = book
            let marks = payload["highlights"] as? [[String: Any]] ?? []
            payload["highlights"] = marks.filter { $0["chapter"] as? String == chapter }
        }
        if let layout {
            payload["layout"] = layout.payload
            lastSentLayout = layout
        }
        let opened = await command("open", payload) as? [String: Any]
        isOpen = opened != nil
        // A sheet may already be over the page, or have gone while it opened.
        if isOpen { send("active", ["active": readingActive]) }
        // As may the pace have changed, with a sync.
        refreshReadingSpeed()
        if Task.isCancelled {
            await close()
            resetTransientUI()
            return nil
        }
        let words = (opened?["words"] as? NSNumber)?.intValue
        shownPreview = content.isPreview ? words ?? content.words : nil
        if isOpen { ReadingPresence.shared.scheduleCapture(from: self, delay: .milliseconds(300)) }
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
        if LibrarySync.shared.reader === self { ReadingPresence.shared.markClosed() }
        _ = await command("save")
        _ = await command("close")
        isOpen = false
    }

    /// Resets per-article chrome state when switching articles or returning to the library.
    func resetTransientUI() {
        reflowWatchdog?.cancel()
        reflowWatchdog = nil
        articleID = nil
        activeDocURL = nil
        manifest = nil
        bookMap = nil
        bookMode = .nonfiction
        currentChapterID = nil
        currentChapterIndex = 0
        currentSentenceN = nil
        currentLetter = nil
        chapterRatio = 0
        bookRatio = 0
        chapterBoundaryEvent = nil
        jumpBackStack = []
        upcomingChapter = nil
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
        signInRequestToken = nil
        requestedPanel = nil
        pendingAsk = nil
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

    /// An open article, even while Spine is leaving the screen.
    var hasScreen: Bool {
        isOpen && articleID != nil && LibrarySync.shared.reader === self
    }

    var canCaptureScreen: Bool { hasScreen && readingActive }

    func captureScreenContext() async -> [String: Any]? {
        guard hasScreen, var page = await command("screenContext") as? [String: Any],
              hasScreen, page["articleID"] as? String == articleID,
              page["chapterId"] as? String == currentChapterID else { return nil }
        // The saved address can differ from the publisher's canonical link in the article.
        page["url"] = activeDocURL?.absoluteString
        if let manifest, let ratio = (page["ratio"] as? NSNumber)?.doubleValue {
            page["bookRatio"] = manifest.ratio(index: currentChapterIndex, through: ratio)
        }
        return page
    }

    func send(_ name: String, _ args: [String: Any] = [:]) {
        if name == "synced", isBook {
            marksRevision += 1
            upcomingChapter = nil
            updateBookContext()
        }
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
        updateScrollBehavior(spreadActive: layout.turnsPages)
        if isReady { send("layout", layout.payload) }
    }

    /// Tells the page the reader's pace, when it's no longer what the page has.
    func refreshReadingSpeed() {
        guard isOpen else { return }
        let speed = ReadingPace(for: activeDocURL)
        guard speed != lastSentSpeed else { return }
        lastSentSpeed = speed
        send("readingSpeed", speed.payload)
    }

    func setReadingActive(_ active: Bool) {
        readingActive = active
        if isOpen { send("active", ["active": active]) }
    }

    private func updateScrollBehavior(spreadActive: Bool) {
        // Pages turn inside the page itself; lock the outer WKScrollView so it never
        // rubber-bands or glides sideways during a page-turn drag.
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
        case "screenChanged":
            if canCaptureScreen { ReadingPresence.shared.scheduleCapture(from: self) }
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
                totalPages: (body["totalPages"] as? NSNumber)?.intValue ?? 0,
                turning: spread.turning
            )
            if next != spread {
                withAnimation(.easeInOut(duration: 0.2)) { spread = next }
            }
            updateScrollBehavior(spreadActive: next.active)
        case "turning":
            withAnimation(.easeOut(duration: 0.15)) { spread.turning = body["active"] as? Bool ?? false }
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
        case "chapterBoundary":
            guard isBook, let direction = body["direction"] as? String, ["prev", "next"].contains(direction),
                  let trigger = body["trigger"] as? String else { return }
            chapterBoundaryEvent = (direction, trigger, UUID())
        case "position":
            if isBook {
                guard !openingChapter, let chapter = currentChapterID, chapter == body["chapterId"] as? String,
                      let ratio = body["ratio"] as? Double else { return }
                if body["moved"] as? Bool == false { return }
                saveBookPlace(n: body["n"] as? Int, letter: body["letter"] as? Int, ratio: ratio)
                return
            }
            guard body["chapterId"] == nil else { return }
            if body["moved"] as? Bool == false && LibrarySync.shared.connected { return }
            // Skip saving if the article was just deleted from the library.
            guard let id = articleID, Library.shared.record(id) != nil else { return }
            let ratio = (body["ratio"] as? NSNumber)?.doubleValue ?? 0
            Library.shared.savePosition(id, n: (body["n"] as? NSNumber)?.intValue, letter: (body["letter"] as? NSNumber)?.intValue, ratio: ratio, preview: shownPreview)
        case "highlights":
            guard let id = articleID, body["articleID"] as? String == id,
                  Library.shared.record(id) != nil, let items = body["items"] as? [[String: Any]] else { return }
            do {
                if isBook {
                    guard let chapter = body["chapterId"] as? String else { return }
                    try Library.shared.saveHighlights(id, chapterId: chapter, items: items)
                    marksRevision += 1
                } else if body["chapterId"] == nil {
                    try Library.shared.saveHighlights(id, items)
                }
                Haptics.tap("soft")
            } catch {
                showToast(Toast(message: "Couldn’t save highlights on this device."), for: 4)
            }
        case "askSelection":
            guard let id = articleID, body["articleID"] as? String == id else { return }
            pendingAsk = passage(body)
        case "articleTitle":
            guard !isBook, let id = articleID, body["articleID"] as? String == id,
                  let title = (body["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { return }
            Library.shared.updateUntitledTitle(id, title)
        case "notes":
            guard let id = articleID, let notes = body["notes"] else { return }
            if isBook {
                guard let chapter = body["chapterId"] as? String else { return }
                Library.shared.saveChapterNotes(id, chapterId: chapter, notes: notes)
                return
            }
            guard body["chapterId"] == nil else { return }
            Library.shared.saveNotes(id, notes, supercut: (body["supercut"] as? NSNumber)?.intValue, outline: (body["outline"] as? NSNumber)?.intValue,
                                     supercutWords: (body["supercutWords"] as? NSNumber)?.intValue,
                                     outlineWords: (body["outlineWords"] as? NSNumber)?.intValue,
                                     title: body["title"] as? String)
        case "readingSample":
            guard ReaderSettings.shared.learnReadingSpeed else { return }
            if ReadingSpeedStore.shared.record(raw: body) { refreshReadingSpeed() }
        case "setting":
            if body["name"] as? String == "lens", let value = body["value"] as? String, let lens = Lens(rawValue: value) {
                if isBook, let id = articleID, let chapter = body["chapterId"] as? String {
                    let saved = Library.shared.chapterProgress(id)[chapter]
                    Library.shared.saveChapterProgress(id, chapterId: chapter, ratio: saved?.ratio ?? 0,
                        finished: saved?.finished ?? false, lens: value)
                } else if !isBook, body["chapterId"] == nil {
                    ReaderSettings.shared.lens = lens
                }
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
            if let manifest, let target = url.fragment, let base = URL(string: manifest.meta.url),
               url.absoluteString.split(separator: "#").first.map(String.init) == base.absoluteString,
               manifest.chapters.contains(where: { $0.id == target }) {
                chapterBoundaryEvent = (target, "link", UUID())
            } else {
                link = url
            }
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
            footnote = Footnote.message(body)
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
        case "signIn":
            Haptics.tap("light")
            signInRequestToken = UUID()
        case "ask":
            guard let id = (body["id"] as? NSNumber)?.intValue, let kind = body["kind"] as? String, let user = body["user"] as? String else { return }
            if isBook {
                guard articleID != nil else { return }
                let access = BookAnalysisAccess.current
                guard access.canRead && (body["approved"] as? Bool == true || access.canStartAutomatically) else {
                    deliver(id, ["type": "error", "code": "consent", "message": "Book reading is paused."])
                    return
                }
            }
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

    /// The words chosen on the page, and where they are.
    private func passage(_ body: [String: Any]) -> ChatPassage? {
        guard let quote = (body["quote"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !quote.isEmpty else { return nil }
        var passage = ChatPassage(quote: quote)
        passage.firstSentence = (body["firstSentence"] as? NSNumber)?.intValue
        passage.lastSentence = (body["lastSentence"] as? NSNumber)?.intValue
        if let note = body["note"] as? String, !note.isEmpty { passage.note = note }
        passage.truncated = body["truncated"] as? Bool ?? false
        if let id = body["chapterId"] as? String, let entry = manifest?.chapters.first(where: { $0.id == id }) {
            passage.chapterId = id
            passage.chapterIndex = entry.index
            passage.chapterTitle = entry.title
        }
        return passage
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

// MARK: - Books

struct BookPlace: Equatable {
    let chapterId: String
    let chapterIndex: Int
    let chapterTitle: String
    let n: Int?
    var letter: Int?
    let ratio: Double

    var position: [String: Any] {
        var value: [String: Any] = ["chapter": chapterId, "ratio": ratio]
        if let n { value["n"] = n }
        if let letter { value["letter"] = letter }
        return value
    }
}

extension ReaderController {
    var currentPlace: BookPlace? {
        guard let chapter = currentChapterID else { return nil }
        return BookPlace(chapterId: chapter, chapterIndex: currentChapterIndex, chapterTitle: currentChapterTitle,
                         n: currentSentenceN, letter: currentLetter, ratio: chapterRatio)
    }

    func remember(_ place: BookPlace) {
        if jumpBackStack.last != place { jumpBackStack.append(place) }
    }

    private func saveBookPlace(n: Int?, letter: Int?, ratio: Double) {
        guard let id = articleID, let chapter = currentChapterID else { return }
        currentSentenceN = n
        currentLetter = letter
        chapterRatio = ratio
        Library.shared.saveBookPosition(id, chapterId: chapter, chapterIndex: currentChapterIndex,
                                        n: n, letter: letter, ratio: ratio)
        bookRatio = Library.shared.record(id)?.progress ?? 0
    }

    func openBookChapter(_ record: ArticleRecord, manifest: BookManifest, index: Int,
                         position: [String: Any]? = nil, startAtEnd: Bool = false,
                         settings: [String: Any], access: [String: Any], insets: EdgeInsets,
                         layout: ReaderWebLayout?) async -> Bool {
        guard manifest.chapters.indices.contains(index) else { return false }
        let entry = manifest.chapters[index]
        let id = record.id
        let library = Library.shared
        let cached = upcomingChapter?.chapterId == entry.id && articleID == id ? upcomingChapter : nil
        guard let chapter = cached ?? library.bookChapter(id, chapterId: entry.id) else { return false }
        let saved = position?["chapter"] as? String == entry.id && !startAtEnd ? position : nil
        let atEnd = startAtEnd || (saved?["ratio"] as? Double ?? 0) > ArticleRecord.end
        let switching = isBook && isOpen
        self.manifest = manifest
        bookMap = library.bookMap(id)
        bookMode = library.bookMode(id)
        currentChapterID = entry.id
        currentChapterIndex = index
        currentSentenceN = saved?["n"] as? Int
        currentLetter = saved?["letter"] as? Int
        chapterRatio = atEnd ? 1 : saved?["ratio"] as? Double ?? 0
        bookRatio = record.progress
        meter = Meter()
        sections = []
        currentSection = nil
        pastTitle = false
        lenses = [:]
        ai = AIStatus()
        toast = nil
        let meta = manifest.meta
        let header: [String: Any] = [
            "isBook": true, "chapterId": entry.id, "title": chapter.title, "url": meta.url,
            "byline": meta.byline ?? "", "siteName": meta.title, "lang": meta.lang, "dir": meta.dir
        ]
        let content = ArticleContent(json: ["html": chapter.blocks.joined(), "meta": header,
                                            "words": chapter.words, "synced": true])
        var book: [String: Any] = [
            "bookID": id, "bookTitle": meta.title, "bookByline": meta.byline ?? "",
            "chapterId": entry.id, "chapterIndex": index, "chapterCount": chapterCount,
            "chapterTitle": chapter.title, "part": chapter.part ?? entry.part ?? "",
            "footnotes": chapter.footnotes.mapValues { ["label": $0.label, "text": $0.text] },
            "startAtEnd": atEnd
        ]
        if index > 0 {
            let previous = manifest.chapters[index - 1]
            book["prevChapter"] = ["id": previous.id, "title": previous.title, "words": previous.words]
        }
        book.merge(contextPayload(manifest)) { _, new in new }
        var preferences = settings
        if let lens = library.chapterProgress(id)[entry.id]?.lens {
            preferences["lens"] = lens
        } else if bookMode == .fiction {
            preferences["lens"] = Lens.read.rawValue
        }
        // JS open closes the old page first, flushing its position again.
        // That save can even have the same chapter ID when returning within a chapter.
        openingChapter = true
        defer { openingChapter = false }
        let words = await open(record, content: content, notes: library.chapterNotes(id, chapterId: entry.id),
                               position: atEnd ? nil : saved, settings: preferences, access: access,
                               insets: insets, layout: layout, book: book)
        guard words != nil, !Task.isCancelled else { return false }
        // Restored pages don't emit a movement event. Save intentional turns
        // immediately, including a turn to the beginning of a fresh chapter.
        if switching { saveBookPlace(n: currentSentenceN, letter: currentLetter, ratio: chapterRatio) }
        if !atEnd, chapterRatio > 0, chapterRatio < 0.03, let n = currentSentenceN {
            jumpToSentence(n, highlight: false)
        }
        upcomingChapter = nil
        return true
    }

    func prepareNextChapter() {
        guard let id = articleID, let manifest, currentChapterIndex + 1 < chapterCount else { return }
        upcomingChapter = Library.shared.bookChapter(id, chapterId: manifest.chapters[currentChapterIndex + 1].id)
    }

    func jumpToSentence(_ n: Int, highlight: Bool = true) {
        send("jumpSentence", ["n": n, "highlight": highlight])
    }

    func currentChapterSentences() async -> [String] {
        guard let chapter = currentChapterID else { return [] }
        // The actual numbered text, including sentences split across inline
        // formatting. Never fall back to approximating boundaries from HTML.
        let result = try? await webView.callAsyncJavaScript("""
            const r = window.spine.reader;
            if (r.book?.chapterId !== chapter) return [];
            const items = r.article.sentences;
            if (!items.every((s, i) => s.n === i + 1 && typeof s.text === 'string')) return [];
            return items.map(s => s.text);
            """, arguments: ["chapter": chapter], contentWorld: .page)
        return result as? [String] ?? []
    }

    /// What the page shows now, asked of the page itself. The saved place is
    /// only its top line, and there is none until the reader moves. Nil if the
    /// page doesn't answer, or is still on another chapter. An article is one
    /// page of its own, without a chapter.
    func currentVisiblePage() async -> BookChatPlace? {
        let asked = articleID
        guard let page = await command("visiblePage") as? [String: Any], articleID == asked else { return nil }
        // JavaScript's null comes through as NSNull, which is not nil.
        let chapter = page["chapterId"] as? String
        guard isBook ? chapter != nil && chapter == currentChapterID : chapter == nil && asked != nil else { return nil }
        let sentences = page["sentences"] as? [String] ?? []
        var place = BookChatPlace(chapterIndex: currentChapterIndex, sentenceN: currentSentenceN, sentences: sentences)
        if let first = (page["firstSentence"] as? NSNumber)?.intValue, let last = (page["lastSentence"] as? NSNumber)?.intValue,
           1 <= first, first <= last, last <= sentences.count {
            place.visibleRange = first...last
        }
        place.ratio = (page["chapterRatio"] as? NSNumber)?.doubleValue ?? chapterRatio
        if let manifest {
            place.bookRatio = manifest.ratio(index: currentChapterIndex, through: place.ratio)
        } else {
            place.bookRatio = place.ratio
            place.sections = sections.filter { !$0.back }.map { .init(heading: $0.heading, summary: $0.summary) }
        }
        place.lens = (page["lens"] as? String).flatMap(Lens.init(rawValue:))
        if let folio = page["folio"] as? [String: Any] {
            func number(_ key: String) -> Int { (folio[key] as? NSNumber)?.intValue ?? 0 }
            let label = SpreadState(active: true, spread: number("spread"), spreads: number("spreads"), leftPage: number("leftPage"),
                                    rightPage: number("rightPage"), totalPages: number("totalPages")).folioLabel
            place.folio = label.isEmpty ? nil : label
        }
        return place
    }

    func updateBookContext() {
        guard let id = articleID, let manifest else { return }
        bookMap = Library.shared.bookMap(id)
        bookMode = Library.shared.bookMode(id)
        send("updateBookContext", contextPayload(manifest))
        if bookMode == .fiction, let chapter = currentChapterID,
           Library.shared.chapterProgress(id)[chapter]?.lens == nil, lens != .read {
            setLens(.read)
        }
    }

    private func contextPayload(_ manifest: BookManifest) -> [String: Any] {
        let index = currentChapterIndex
        var payload: [String: Any] = [
            "bookMode": bookMode.rawValue,
            "bookContext": Self.bookContext(manifest, map: bookMap, mode: bookMode, index: index)
        ]
        if index + 1 < chapterCount {
            let entry = manifest.chapters[index + 1]
            payload["nextChapter"] = Self.nextChapter(entry, digest: bookMap?.chapters[entry.id], mode: bookMode)
        }
        return payload
    }

    static func nextChapter(_ entry: BookChapterEntry, digest: BookChapterDigest?, mode: BookMode) -> [String: Any] {
        var next: [String: Any] = ["id": entry.id, "title": entry.title, "words": entry.words, "index": entry.index]
        if mode != .fiction, let digest {
            next["summary"] = digest.summary
            next["role"] = digest.role
            next["recommendedLens"] = digest.recommendedLens
        }
        return next
    }

    /// Mirrors buildBookContext in src/shared/book-analysis.js. Prioritize
    /// callbacks, use recent definitions and omit the thesis for fiction.
    static func bookContext(_ manifest: BookManifest, map: BookMapData?, mode: BookMode, index: Int) -> [String: Any] {
        func shorten(_ text: String, _ count: Int) -> String {
            let words = text.split(whereSeparator: \.isWhitespace)
            let prefix = words.prefix(count).joined(separator: " ")
            if prefix.count > count * 10 {
                return String(prefix.prefix(count * 10)).replacingOccurrences(of: #"\s+\S*$"#, with: "", options: .regularExpression) + "…"
            }
            return prefix + (words.count > count ? "…" : "")
        }
        let current = manifest.chapters[index]
        let digests = map?.chapters ?? [:]
        let callbacks = Set(digests[current.id]?.callbacks.map(\.chapterId) ?? [])
        let prior = manifest.chapters.prefix(index).reversed().filter { digests[$0.id]?.summary.isEmpty == false }
        let selected = prior.filter { callbacks.contains($0.id) } + prior.filter { !callbacks.contains($0.id) }
        let summaries = selected.prefix(4).sorted { $0.index < $1.index }.map { entry in
            ["title": shorten(entry.title, 8), "summary": shorten(BookPrompt.shortSummary(digests[entry.id]?.summary ?? ""), 32)]
        }
        var terms: [[String: String]] = []
        var seen = Set<String>()
        for entry in prior {
            for term in digests[entry.id]?.keyTerms ?? [] where seen.insert(term.term).inserted {
                terms.append(["term": shorten(term.term, 6), "definition": shorten(term.definition, 17)])
                if terms.count == 4 { break }
            }
            if terms.count == 4 { break }
        }
        return [
            "bookTitle": manifest.meta.title, "bookByline": manifest.meta.byline ?? "", "bookMode": mode.rawValue,
            "bookThesis": mode == .fiction ? "" : shorten(map?.synthesis.thesis ?? "", 65),
            "chapterIndex": index, "chapterCount": manifest.chapters.count, "chapterTitle": current.title,
            "priorSummaries": summaries, "keyTerms": terms
        ]
    }
}
