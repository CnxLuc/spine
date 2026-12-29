import Foundation
import Observation
import UIKit
import WebKit

nonisolated struct ScreenImageContext: Equatable, Sendable {
    let index: Int
    let src: String
    let isDataUrl: Bool
    let alt: String
    let caption: String
    let heading: String
    let nearSentence: Int?
    let width: Double
    let height: Double
    let visibleFraction: Double
    let rect: CGRect

    init?(_ image: [String: Any]) {
        guard let index = image["index"] as? Int, index >= 0 else { return nil }
        self.index = index
        let source = image["src"] as? String ?? ""
        let embedded = source.prefix(5).lowercased() == "data:"
        isDataUrl = image["isDataUrl"] as? Bool == true || embedded
        src = embedded ? "inline:\(index)" : source
        alt = image["alt"] as? String ?? ""
        caption = image["caption"] as? String ?? ""
        heading = image["heading"] as? String ?? ""
        nearSentence = image["nearSentence"] as? Int
        width = (image["width"] as? NSNumber)?.doubleValue ?? 0
        height = (image["height"] as? NSNumber)?.doubleValue ?? 0
        visibleFraction = (image["visibleFraction"] as? NSNumber)?.doubleValue ?? 0
        if let box = image["rect"] as? [String: NSNumber],
           let x = box["x"]?.doubleValue, let y = box["y"]?.doubleValue,
           let w = box["width"]?.doubleValue, let h = box["height"]?.doubleValue,
           x.isFinite, y.isFinite, w.isFinite, h.isFinite, w > 0, h > 0 {
            rect = CGRect(x: x, y: y, width: w, height: h)
        } else {
            rect = .zero
        }
    }
}

/// A local description of the reader. No pairing code, WebKit objects or image bytes.
nonisolated struct ScreenContext: Equatable, Sendable {
    let url: String
    let kind: String
    let title: String
    let byline: String
    let siteName: String
    let chapterId: String?
    let chapterIndex: Int?
    let chapterTitle: String?
    let lens: String
    let layout: String
    let folio: [String: Int]?
    let ratio: Double
    let bookRatio: Double?
    let sectionIndex: Int?
    let sectionHeading: String?
    let firstSentence: Int?
    let lastSentence: Int?
    let visibleText: String
    let visibleImages: [ScreenImageContext]
    var open: Bool
    let device: String
    var updatedAt: Double

    init?(_ page: [String: Any], device: String = "iOS", now: Date = Date()) {
        guard let address = page["url"] as? String, !address.isEmpty else { return nil }
        url = URL(string: address).map { Canonical.syncURL($0).absoluteString } ?? address
        chapterId = page["chapterId"] as? String
        kind = page["kind"] as? String ?? (chapterId == nil ? "article" : "book")
        title = page["title"] as? String ?? ""
        byline = page["byline"] as? String ?? ""
        siteName = page["siteName"] as? String ?? ""
        chapterIndex = page["chapterIndex"] as? Int
        chapterTitle = page["chapterTitle"] as? String
        lens = page["lens"] as? String ?? "read"
        layout = page["layout"] as? String ?? "scroll"
        folio = page["folio"] as? [String: Int]
        ratio = (page["ratio"] as? NSNumber)?.doubleValue ?? 0
        bookRatio = (page["bookRatio"] as? NSNumber)?.doubleValue
        sectionIndex = page["sectionIndex"] as? Int
        sectionHeading = page["sectionHeading"] as? String
        firstSentence = page["firstSentence"] as? Int
        lastSentence = page["lastSentence"] as? Int
        visibleText = page["visibleText"] as? String ?? ""
        visibleImages = (page["visibleImages"] as? [[String: Any]] ?? []).compactMap(ScreenImageContext.init)
        open = page["open"] as? Bool ?? true
        self.device = device
        updatedAt = now.timeIntervalSince1970 * 1000
    }
}

@Observable
final class ReadingPresence {
    static let shared = ReadingPresence()
    private(set) var current: ScreenContext?
    private(set) var lastPublishedAt: Date?
    private static let key = "mcpPresenceEnabled"
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var capture: Task<Void, Never>?
    @ObservationIgnored private var lastUpload: Upload?
    @ObservationIgnored private var lastSnapshots: [Int: (mimeType: String, data: String)] = [:]

    var sharingEnabled: Bool {
        didSet {
            defaults.set(sharingEnabled, forKey: Self.key)
            guard sharingEnabled != oldValue else { return }
            // Take back whatever was shared last, even before the app restarted.
            if !sharingEnabled {
                LibrarySync.shared.publishPresence(["open": false, "updatedAt": Date().timeIntervalSince1970 * 1000])
            }
            lastUpload = nil
            lastSnapshots = [:]
        }
    }

    init(defaults: UserDefaults = AppGroup.defaults) {
        self.defaults = defaults
        sharingEnabled = defaults.object(forKey: Self.key) as? Bool ?? true
    }

    /// Ignore scroll jitter within the same sentences, including while a write is in flight.
    struct Upload {
        let url: String
        let chapter: String?
        let lens: String
        let first: Int?
        let last: Int?
        let images: [(Int, String)]
        let open: Bool
        let time: Date

        init(_ context: ScreenContext, at time: Date = Date()) {
            url = context.url
            chapter = context.chapterId
            lens = context.lens
            first = context.firstSentence
            last = context.lastSentence
            images = context.visibleImages.map { ($0.index, $0.caption) }
            open = context.open
            self.time = time
        }

        func matches(_ context: ScreenContext, at now: Date = Date()) -> Bool {
            now.timeIntervalSince(time) <= 30 && showsSameScreen(as: context)
        }

        func showsSameScreen(as context: ScreenContext) -> Bool {
            open == context.open && url == context.url &&
                chapter == context.chapterId && lens == context.lens &&
                first == context.firstSentence && last == context.lastSentence &&
                images.elementsEqual(context.visibleImages) { $0.0 == $1.index && $0.1 == $1.caption }
        }
    }

    func scheduleCapture(from controller: ReaderController, delay: Duration = .milliseconds(450), leaving: Bool = false) {
        capture?.cancel()
        capture = Task { [weak controller] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let controller, let page = await controller.captureScreenContext(), !Task.isCancelled,
                  let context = ScreenContext(page, device: DeviceCopy.modelName) else { return }
            current = context
            guard sharingEnabled, LibrarySync.shared.connected, lastUpload?.matches(context) != true else { return }
            if leaving {
                if lastUpload?.showsSameScreen(as: context) == true { return }
                // iOS may stop drawing at any moment: send the words before the charts.
                publish(context)
                guard context.visibleImages.contains(where: { !$0.isDataUrl }) else { return }
                // If the charts don't make it, coming back must send this screen again.
                lastUpload = nil
            }
            var snapshots: [Int: (mimeType: String, data: String)] = [:]
            let view = controller.webView
            var attempts = 0
            for image in context.visibleImages where !image.isDataUrl {
                let clipped = view.bounds.intersection(image.rect)
                guard !clipped.isEmpty, !clipped.isInfinite, clipped.width >= 1, clipped.height >= 1 else { continue }
                let config = WKSnapshotConfiguration()
                config.rect = clipped
                config.snapshotWidth = NSNumber(value: min(Int(clipped.width * 2), 960))
                let snapshot = try? await view.takeSnapshot(configuration: config)
                guard !Task.isCancelled, sharingEnabled, LibrarySync.shared.connected, controller.hasScreen else { return }
                if let snapshot, var jpeg = snapshot.jpegData(compressionQuality: 0.72) {
                    if jpeg.count > 110_000 { jpeg = snapshot.jpegData(compressionQuality: 0.55) ?? jpeg }
                    if jpeg.count <= 140_000 { snapshots[image.index] = ("image/jpeg", jpeg.base64EncodedString()) }
                }
                attempts += 1
                if attempts == 2 { break }
            }
            publish(context, snapshots: snapshots)
        }
    }

    private func publish(_ context: ScreenContext, snapshots: [Int: (mimeType: String, data: String)] = [:]) {
        guard LibrarySync.shared.connected else { return }
        lastUpload = Upload(context)
        lastSnapshots = snapshots
        LibrarySync.shared.publishPresence(Self.wirePayload(from: context, snapshots: snapshots)) { [weak self] in
            self?.lastPublishedAt = Date()
        }
    }

    /// Leaving Spine or locking the phone keeps the last screen shared, so an
    /// assistant can go on talking about it. Upload it before iOS suspends us.
    func keepLastScreen() {
        guard sharingEnabled, LibrarySync.shared.connected, let controller = LibrarySync.shared.reader else { return }
        scheduleCapture(from: controller, delay: .zero, leaving: true)
        let pending = capture
        var background = UIBackgroundTaskIdentifier.invalid
        func finish() {
            guard background != .invalid else { return }
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        background = UIApplication.shared.beginBackgroundTask(withName: "Sharing the last screen") {
            MainActor.assumeIsolated { finish() }
        }
        Task {
            await pending?.value
            await LibrarySync.shared.presenceSent()
            finish()
        }
    }

    /// The article closed. Its last screen stays shared, as a recent one.
    func markClosed() {
        capture?.cancel()
        capture = nil
        guard var context = current, context.open else { return }
        context.open = false
        context.updatedAt = Date().timeIntervalSince1970 * 1000
        current = context
        if sharingEnabled { publish(context, snapshots: lastSnapshots) }
    }

    static func wirePayload(from context: ScreenContext, snapshots: [Int: (mimeType: String, data: String)] = [:]) -> [String: Any] {
        var payload: [String: Any] = [
            "url": context.url, "kind": context.kind,
            "open": context.open, "device": context.device, "updatedAt": context.updatedAt
        ]
        payload["chapterId"] = context.chapterId
        payload["title"] = context.title
        payload["byline"] = context.byline
        payload["siteName"] = context.siteName
        payload["lens"] = context.lens
        payload["layout"] = context.layout
        payload["ratio"] = context.ratio
        payload["chapterIndex"] = context.chapterIndex
        payload["chapterTitle"] = context.chapterTitle
        payload["folio"] = context.folio
        payload["bookRatio"] = context.bookRatio
        payload["sectionIndex"] = context.sectionIndex
        payload["sectionHeading"] = context.sectionHeading
        payload["firstSentence"] = context.firstSentence
        payload["lastSentence"] = context.lastSentence
        payload["visibleText"] = context.visibleText
        payload["visibleImages"] = context.visibleImages.map { image in
            var row: [String: Any] = [
                "index": image.index, "src": image.src, "isDataUrl": image.isDataUrl, "alt": image.alt,
                "caption": image.caption, "heading": image.heading, "width": image.width, "height": image.height,
                "visibleFraction": image.visibleFraction,
                "rect": ["x": image.rect.minX, "y": image.rect.minY, "width": image.rect.width, "height": image.rect.height]
            ]
            row["nearSentence"] = image.nearSentence
            if !image.isDataUrl, let snapshot = snapshots[image.index] {
                row["snapshot"] = ["mimeType": snapshot.mimeType, "data": snapshot.data]
            }
            return row
        }
        return payload
    }
}
