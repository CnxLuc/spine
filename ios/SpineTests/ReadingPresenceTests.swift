import SwiftUI
import WebKit
import XCTest
@testable import Spine

@MainActor
final class ReadingPresenceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var article: [String: Any] { [
        "url": "https://EXAMPLE.org:443/paper?utm_source=news&z=2&a=1#results",
        "title": "The experiment", "kind": "article", "byline": "A. Writer", "siteName": "Science",
        "chapterId": NSNull(), "folio": NSNull(), "ratio": 0.3, "lens": "supercut", "layout": "scroll",
        "sectionIndex": 2, "sectionHeading": "Results", "firstSentence": 8, "lastSentence": 12,
        "visibleText": "The chart shows the results.",
        "visibleImages": [
            ["index": 3, "src": "https://example.org/chart", "alt": "A chart", "caption": "Figure 1",
             "heading": "Results", "nearSentence": 10, "width": 800, "height": 500, "visibleFraction": 0.5,
             "rect": ["x": 5, "y": 90, "width": 300, "height": 120]],
            ["index": 7, "src": "inline:7", "isDataUrl": true],
            ["index": 8, "src": "svg:8"]
        ] as [[String: Any]]
    ] }

    func testArticleAndVisibleImages() throws {
        let context = try XCTUnwrap(ScreenContext(article, device: "iPad", now: now))
        XCTAssertEqual(context.url, "https://example.org/paper?a=1&z=2")
        XCTAssertEqual(context.title, "The experiment")
        XCTAssertNil(context.chapterId)
        XCTAssertNil(context.folio)
        XCTAssertEqual(context.sectionHeading, "Results")
        XCTAssertEqual(context.firstSentence, 8)
        XCTAssertEqual(context.lastSentence, 12)
        XCTAssertEqual(context.visibleImages.map(\.index), [3, 7, 8])
        let chart = try XCTUnwrap(context.visibleImages.first)
        XCTAssertFalse(chart.isDataUrl)
        XCTAssertEqual(chart.nearSentence, 10)
        XCTAssertEqual(chart.rect, CGRect(x: 5, y: 90, width: 300, height: 120))
        XCTAssertEqual(chart.visibleFraction, 0.5)
        XCTAssertTrue(context.visibleImages[1].isDataUrl)
        XCTAssertEqual(context.device, "iPad")
        XCTAssertEqual(context.updatedAt, 1_800_000_000_000)
        XCTAssertNil(ScreenContext(["url": NSNull()]))
    }

    func testBookChapterAndSpread() throws {
        let context = try XCTUnwrap(ScreenContext([
            "url": "https://example.org/book", "kind": "book", "title": "The Crossing",
            "chapterId": "ch2", "chapterIndex": 1, "chapterTitle": "The bridge",
            "ratio": 0.5, "bookRatio": 0.15, "layout": "book",
            "folio": ["spread": 1, "leftPage": 3, "rightPage": 4, "totalPages": 12],
            "firstSentence": NSNull(), "lastSentence": NSNull()
        ]))
        XCTAssertEqual(context.chapterId, "ch2")
        XCTAssertEqual(context.chapterIndex, 1)
        XCTAssertEqual(context.chapterTitle, "The bridge")
        XCTAssertEqual(context.folio?["rightPage"], 4)
        XCTAssertEqual(context.ratio, 0.5)
        XCTAssertEqual(context.bookRatio, 0.15)
        XCTAssertNil(context.firstSentence)
        XCTAssertTrue(context.visibleImages.isEmpty)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(ReadingPresence.wirePayload(from: context)))
    }

    func testSnapshotsUseImageIndexAndNeverIncludeEmbeddedBytesAndAClosedPageKeepsItsText() throws {
        var context = try XCTUnwrap(ScreenContext(article))
        let snapshots = [3: ("image/jpeg", "chart"), 7: ("image/jpeg", "embedded"), 55: ("image/jpeg", "offscreen")]
        let payload = ReadingPresence.wirePayload(from: context, snapshots: snapshots)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(payload))
        XCTAssertEqual(payload["url"] as? String, "https://example.org/paper?a=1&z=2")
        XCTAssertEqual(payload["open"] as? Bool, true)
        let rows = try XCTUnwrap(payload["visibleImages"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0]["snapshot"] as? [String: String], ["mimeType": "image/jpeg", "data": "chart"])
        XCTAssertEqual(rows[1]["src"] as? String, "inline:7")
        XCTAssertNil(rows[1]["snapshot"])
        XCTAssertNil(rows[2]["snapshot"])
        XCTAssertEqual(ScreenImageContext(["index": 4, "src": "data:image/png;base64,SECRET"])?.src, "inline:4")

        context.open = false
        let closed = ReadingPresence.wirePayload(from: context, snapshots: snapshots)
        XCTAssertEqual(closed["open"] as? Bool, false)
        XCTAssertEqual(closed["firstSentence"] as? Int, 8)
        XCTAssertEqual(closed["lastSentence"] as? Int, 12)
        XCTAssertEqual(closed["visibleText"] as? String, "The chart shows the results.")
        let kept = try XCTUnwrap(closed["visibleImages"] as? [[String: Any]])
        XCTAssertEqual(kept[0]["snapshot"] as? [String: String], ["mimeType": "image/jpeg", "data": "chart"])
    }

    func testDeduplicationExpiresAndDetectsPageChanges() throws {
        let upload = ReadingPresence.Upload(try XCTUnwrap(ScreenContext(article)), at: now)
        func matches(_ changes: [String: Any], after seconds: Double = 1) throws -> Bool {
            let page = article.merging(changes) { _, new in new }
            return upload.matches(try XCTUnwrap(ScreenContext(page)), at: now.addingTimeInterval(seconds))
        }
        XCTAssertTrue(try matches(["ratio": 0.31], after: 30))
        XCTAssertFalse(try matches([:], after: 31))
        XCTAssertTrue(upload.showsSameScreen(as: try XCTUnwrap(ScreenContext(article))))
        XCTAssertFalse(try matches(["lastSentence": 13]))
        XCTAssertFalse(try matches(["chapterId": "ch1"]))
        XCTAssertFalse(try matches(["lens": "read"]))
        XCTAssertFalse(try matches(["open": false]))
        var images = try XCTUnwrap(article["visibleImages"] as? [[String: Any]])
        images[0]["caption"] = "Updated"
        XCTAssertFalse(try matches(["visibleImages": images]))
    }

    func testSharingDefaultsOnAndPersists() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        defer { defaults.removeObject(forKey: "mcpPresenceEnabled") }
        let presence = ReadingPresence(defaults: defaults)
        XCTAssertTrue(presence.sharingEnabled)
        presence.sharingEnabled = false
        XCTAssertFalse(ReadingPresence(defaults: defaults).sharingEnabled)
        presence.sharingEnabled = true
        XCTAssertEqual(defaults.object(forKey: "mcpPresenceEnabled") as? Bool, true)
    }

    func testLocalPresenceFollowsRealReaderAndCancelsPendingCaptureOnClose() async throws {
        try XCTSkipIf(LibrarySync.shared.connected, "This simulator is paired with a library")
        let controller = ReaderController()
        let url = try XCTUnwrap(URL(string: "https://example.org/article?utm_medium=test"))
        let content = ArticleContent(json: [
            "html": "<p>One sentence. Another one.</p>", "words": 4,
            "meta": ["url": url.absoluteString, "title": "A paper"]
        ])
        await controller.open(.placeholder(for: url, title: "A paper"), content: content, notes: nil, position: nil,
                              settings: ReaderSettings.shared.web(.light), access: ["ready": false, "consent": false],
                              insets: EdgeInsets())
        let presence = ReadingPresence.shared
        for _ in 0..<60 where presence.current?.open != true || presence.current?.url != "https://example.org/article" {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(presence.current?.url, "https://example.org/article")
        XCTAssertEqual(presence.current?.open, true)
        presence.scheduleCapture(from: controller, delay: .milliseconds(50))
        await controller.close()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(presence.current?.open, false)
        XCTAssertNil(presence.lastPublishedAt)
    }

    func testWarmPageCoalescesWritesAndRefreshesOnlyOnVersionChange() async throws {
        try XCTSkipIf(LibrarySync.shared.connected, "This simulator is paired with a library")
        let sync = LibrarySync(vault: .init(read: { Data("  test-code\n".utf8) }, write: { _ in false }, delete: {}))
        defer { sync.disconnect() }
        XCTAssertEqual(sync.pairingCodeForCopy(), "test-code")
        let log = SyncLog()
        var pages = 0
        sync.prepare = { configuration in
            pages += 1
            let scripts = configuration.userContentController
            scripts.add(log, name: "events")
            scripts.addUserScript(WKUserScript(source: """
                const record = event => window.webkit.messageHandlers.events.postMessage(event);
                window.syncLibrary = async () => {
                    record('sync');
                    window.lastSyncedIndexVersion = 'v1';
                    return false;
                };
                window.publishPresence = async (code, payload) => {
                    record(window.webkit.messageHandlers.library ? 'unexpected library access' : payload.name);
                    await new Promise(resolve => setTimeout(resolve, 150));
                    return true;
                };
                let checks = 0;
                window.checkIndexChanged = async (code, version) => {
                    record('check ' + version);
                    return { changed: ++checks === 2, version: checks === 2 ? 'v2' : version };
                };
                """, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        func waitForEvent(_ event: String) async throws {
            for _ in 0..<100 where !log.events.contains(event) { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertTrue(log.events.contains(event), "Got \(log.events)")
        }
        sync.publishPresence(["name": "first"])
        try await waitForEvent("first")
        sync.publishPresence(["name": "middle"])
        sync.publishPresence(["name": "last"])
        try await waitForEvent("last")
        XCTAssertEqual(log.events, ["first", "last"])
        XCTAssertFalse(sync.busy)
        XCTAssertEqual(sync.status, "")
        XCTAssertEqual(pages, 1)
        await sync.refreshAndWait()
        XCTAssertTrue(sync.status.hasPrefix("Last synced"))
        await sync.checkForRemoteChanges()
        XCTAssertEqual(log.events.last, "check v1")
        XCTAssertEqual(pages, 2)
        await sync.checkForRemoteChanges()
        XCTAssertEqual(pages, 3)
        for _ in 0..<100 where sync.busy { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(log.events, ["first", "last", "sync", "check v1", "check v1", "sync"])
    }
}

@MainActor
private final class SyncLog: NSObject, WKScriptMessageHandler {
    var events: [String] = []

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let event = message.body as? String { events.append(event) }
    }
}
