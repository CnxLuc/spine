import SwiftUI
import XCTest
@testable import Spine

/// The reader's own pace. The numbers marked as the extension's come from
/// running src/shared/reading-speed.js on the same samples.
@MainActor
final class ReadingSpeedTests: XCTestCase {
    private let paper = "35ef3936"

    private func sample(_ id: String, at: Double = 1_800_000_000_000, words: Int = 200, wpm: Double = 238,
                        lens: String = "read", doc: String? = nil) -> ReadingSample {
        ReadingSample(id: id, at: at, words: words, seconds: 60 * Double(words) / wpm, lens: lens,
                      weight: ReadingSpeed.lensWeights[lens] ?? 1, doc: doc)
    }

    /// Samples a minute apart, the last one the newest.
    private func profile(_ paces: [Double], prefix: String = "s", words: Int = 200, doc: String? = nil,
                         from start: Double = 1_800_000_000_000) -> ReadingSpeedProfile {
        ReadingSpeedProfile(samples: paces.enumerated().map { index, wpm in
            sample("\(prefix)\(index)", at: start + Double(index) * 60_000, words: words, wpm: wpm, doc: doc)
        })
    }

    private func raw(_ changes: [String: Any] = [:]) -> [String: Any] {
        ["type": "readingSample", "id": "a", "at": 1_800_000_000_000.0, "words": 200, "seconds": 40.0, "lens": "read", "weight": 1.0]
            .merging(changes) { _, new in new }
    }

    private func store() -> (ReadingSpeedStore, URL) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return (ReadingSpeedStore(fileURL: file), file)
    }

    // MARK: The estimate

    func testANewReaderStartsAtTheAveragePace() {
        let estimate = ReadingSpeed.estimate(ReadingSpeedProfile())
        XCTAssertEqual(estimate.wpm, 238, accuracy: 1e-9)
        XCTAssertEqual(estimate.roundedAccountWpm, 238)
        XCTAssertEqual(estimate.sampleCount, 0)
        XCTAssertEqual(estimate.confidence, 0)
        XCTAssertFalse(estimate.personalized)
    }

    func testTheEstimateMovesToTheReadersOwnPace() {
        for own in [140.0, 420.0] {
            var gap = abs(own - 238)
            for count in [1, 5, 20, 60] {
                let estimate = ReadingSpeed.estimate(profile(Array(repeating: own, count: count)))
                XCTAssertLessThan(abs(own - estimate.accountWpm), gap, "\(count) samples at \(own)")
                gap = abs(own - estimate.accountWpm)
            }
            XCTAssertLessThan(gap / own, 0.08, "Still far from \(own) after 12,000 words")
        }
    }

    func testAPaceIsTheReadersOnlyAfterEnoughReading() {
        XCTAssertFalse(ReadingSpeed.estimate(profile([300], words: 900)).personalized, "One sample")
        XCTAssertFalse(ReadingSpeed.estimate(profile([300, 300], words: 124)).personalized, "248 words")
        XCTAssertTrue(ReadingSpeed.estimate(profile([300, 300], words: 125)).personalized, "250 words")
    }

    /// Twice as fast and half as fast are equally far from the usual pace.
    func testSkimmingAndDistractionAreBothRefused() {
        let steady = Array(repeating: 300.0, count: 12)
        let usual = ReadingSpeed.estimate(profile(steady)).accountWpm
        for odd in [600.0, 150.0] {
            // Oldest, so the steady samples keep the ranks they had.
            let mixed = ReadingSpeed.estimate(profile([odd, odd] + steady))
            XCTAssertEqual(mixed.accountWpm, usual, accuracy: 1e-9, "\(odd) words a minute counted")
            XCTAssertEqual(mixed.sampleCount, 14)
        }
        // Ordinary variation counts in full.
        XCTAssertGreaterThan(ReadingSpeed.estimate(profile([400, 400] + steady)).accountWpm, usual)
    }

    func testADensePaperHasItsOwnPace() {
        let usual = profile(Array(repeating: 300, count: 20))
        let dense = profile(Array(repeating: 120, count: 8), prefix: "d", doc: paper, from: 1_800_100_000_000)
        let before = ReadingSpeed.estimate(usual).accountWpm
        let both = ReadingSpeed.merge(usual, dense)
        let estimate = ReadingSpeed.estimate(both, doc: paper)
        XCTAssertLessThan(estimate.wpm, 200, "The paper is still timed at the usual pace")
        XCTAssertGreaterThan(estimate.accountWpm, before * 0.9, "The paper slowed everything else")
        XCTAssertEqual(ReadingSpeed.estimate(both, doc: "00000000").wpm, estimate.accountWpm)
        XCTAssertEqual(ReadingSpeed.estimate(both).wpm, estimate.accountWpm)
    }

    func testTheEstimateIsTheExtensions() {
        let lenses = ["read", "supercut", "skim"]
        let samples = (0..<30).map { i in
            sample("s" + (i < 10 ? "0" : "") + "\(i)", at: 1.8e12 + Double(i) * 60_000, words: 60 + (i * 37) % 400,
                   wpm: i % 9 == 4 ? 640 : i % 11 == 5 ? 95 : Double(260 + (i * 53) % 90),
                   lens: lenses[i % 3], doc: i % 4 == 0 ? paper : nil)
        }
        let estimate = ReadingSpeed.estimate(ReadingSpeedProfile(samples: samples), doc: paper)
        XCTAssertEqual(estimate.accountWpm, 286.0444912918544, accuracy: 1e-6)
        XCTAssertEqual(estimate.wpm, 292.86069185106504, accuracy: 1e-6)
        XCTAssertEqual(estimate.confidence, 0.8385361931313772, accuracy: 1e-9)
        XCTAssertEqual(estimate.totalSeconds, 1709.9, accuracy: 1e-6)
        XCTAssertEqual(estimate.totalWords, 7095)
        XCTAssertEqual(estimate.roundedWpm, 293)
        XCTAssertEqual(estimate.roundedAccountWpm, 286)
    }

    func testMinutes() {
        XCTAssertEqual(ReadingSpeed.minutes(words: 1000, wpm: 300), 3)
        XCTAssertEqual(ReadingSpeed.minutes(words: 10), 1)
        XCTAssertEqual(ReadingSpeed.scaleMinutes(17, wpm: 400), 10)
        XCTAssertEqual(ReadingSpeed.scaleMinutes(17), 17)
        XCTAssertEqual(ReadingSpeed.minutesLeft(words: 2380, progress: 0.4, wpm: 300), 5)
        XCTAssertEqual(ReadingSpeed.minutesLeft(words: 2380, progress: 1.2), 1)
        XCTAssertEqual(ReadingSpeed.minutesLeft(words: 2380, progress: .nan), 10)
        // A pace nobody reads at falls back on the average, or the nearest limit.
        XCTAssertEqual(ReadingSpeed.minutes(words: 2380, wpm: 0), 10)
        XCTAssertEqual(ReadingSpeed.minutes(words: 2380, wpm: .infinity), 10)
        XCTAssertEqual(ReadingSpeed.minutes(words: 7500, wpm: 5000), 10)
    }

    // MARK: Samples

    func testADocumentsHashIsTheExtensions() {
        XCTAssertEqual(ReadingSpeed.docHash("https://example.com/article"), "c6b6abde")
        XCTAssertEqual(ReadingSpeed.docHash("https://example.com/café/📚"), "3193f5f9")
        XCTAssertEqual(ReadingSpeed.docHash("a"), "e40c292c")
        XCTAssertEqual(ReadingSpeed.docHash("https://example.com/paper"), paper)
        XCTAssertNil(ReadingSpeed.docHash(""))
    }

    func testOnlyBelievableSamplesCount() {
        XCTAssertNotNil(ReadingSpeed.sanitizeSample(raw()))
        let refused: [[String: Any]] = [
            ["id": ""], ["id": String(repeating: "a", count: 65)], ["id": 4], ["at": 0], ["at": -1], ["at": Double.nan], ["at": "1"],
            ["words": 39], ["words": 901], ["words": true], ["seconds": 4.9], ["seconds": 240.1], ["seconds": Double.infinity],
            ["lens": "outline"], ["lens": NSNull()], ["weight": "1"], ["weight": Double.nan],
            ["words": 900, "seconds": 60.0], ["words": 40, "seconds": 60.0],
        ]
        for changes in refused { XCTAssertNil(ReadingSpeed.sanitizeSample(raw(changes)), "\(changes)") }
        for key in ["id", "at", "words", "seconds"] {
            var sample = raw()
            sample[key] = nil
            XCTAssertNil(ReadingSpeed.sanitizeSample(sample), "Without \(key)")
        }
    }

    func testSamplesAreRoundedThenChecked() throws {
        let clean = try XCTUnwrap(ReadingSpeed.sanitizeSample(raw(["words": 200.4, "seconds": 40.04, "weight": 0.555, "doc": paper])))
        XCTAssertEqual(clean.words, 200)
        XCTAssertEqual(clean.seconds, 40)
        XCTAssertEqual(clean.weight, 0.56)
        XCTAssertEqual(clean.doc, paper)
        XCTAssertEqual(ReadingSpeed.sanitize(clean), clean, "Read back, it changes")

        // 100 words in 8.04 seconds is 746 a minute, but 750 once rounded.
        XCTAssertNotNil(ReadingSpeed.sanitizeSample(raw(["words": 100, "seconds": 8.04])))
        // 748 a minute as it came, 752 once rounded.
        XCTAssertNil(ReadingSpeed.sanitizeSample(raw(["words": 99, "seconds": 7.94])))

        XCTAssertEqual(ReadingSpeed.sanitizeSample(raw(["weight": 7]))?.weight, 1)
        XCTAssertEqual(ReadingSpeed.sanitizeSample(raw(["weight": 0]))?.weight, 0.1)
        XCTAssertEqual(ReadingSpeed.sanitizeSample(raw(["weight": NSNull(), "lens": "skim"]))?.weight, 0.5)
        for doc in ["35EF3936", "35ef393", "https://example.com/paper"] {
            XCTAssertNil(try XCTUnwrap(ReadingSpeed.sanitizeSample(raw(["doc": doc]))).doc)
        }
    }

    // MARK: Merging

    func testDevicesMergeInAnyOrder() {
        let a = profile([200, 250, 300], prefix: "a")
        let b = ReadingSpeedProfile(resetAt: 1_800_000_060_000, samples: profile([220, 260, 310], prefix: "b", from: 1_800_000_030_000).samples)
        let c = ReadingSpeedProfile(samples: profile(Array(repeating: 280, count: 79), prefix: "c", from: 1_800_000_090_000).samples + a.samples)
        let ab = ReadingSpeed.merge(a, b)
        XCTAssertEqual(ab, ReadingSpeed.merge(b, a))
        XCTAssertEqual(ReadingSpeed.merge(ab, c), ReadingSpeed.merge(a, ReadingSpeed.merge(b, c)))
        XCTAssertEqual(ReadingSpeed.merge(ab, ab), ab)
        XCTAssertEqual(ReadingSpeed.merge(ab, a), ab)
        XCTAssertEqual(ab.resetAt, 1_800_000_060_000)
        XCTAssertEqual(ab.samples.map(\.id), ["b2", "a2", "b1", "a1"], "Newest first, without what came before the reset")
        XCTAssertEqual(ReadingSpeed.merge(ab, c).samples.count, 80)
    }

    func testOnlyTheNewestEightyAreKept() {
        let all = ReadingSpeed.sanitizeProfile(profile(Array(repeating: 250, count: 100)))
        XCTAssertEqual(all.samples.count, 80)
        XCTAssertEqual(all.samples.first?.id, "s99")
        XCTAssertEqual(all.samples.last?.id, "s20")
    }

    /// Copies of one sample that differ: every device keeps the same one, and
    /// the extension's pick is the 90 words.
    func testCopiesOfASampleSettleOnOne() {
        let copies = [(100, 30.0), (90, 30.0), (100, 9.5)].map { words, seconds in
            ReadingSpeedProfile(samples: [ReadingSample(id: "x", at: 5, words: words, seconds: seconds, lens: "read", weight: 1)])
        }
        for order in [[0, 1, 2], [2, 1, 0], [1, 0, 2]] {
            let merged = order.reduce(ReadingSpeedProfile()) { ReadingSpeed.merge($0, copies[$1]) }
            XCTAssertEqual(merged.samples.map(\.words), [90])
        }
        let later = ReadingSpeedProfile(samples: [ReadingSample(id: "x", at: 6, words: 50, seconds: 12, lens: "read", weight: 1)])
        XCTAssertEqual(ReadingSpeed.merge(copies[1], later).samples.map(\.words), [50])
    }

    func testAProfileFromJSONIsCleaned() {
        let clean = ReadingSpeed.sanitizeProfile(dictionary: ["v": 1, "resetAt": 10.9, "samples": [raw(), raw(["id": "b", "words": 3]), "junk", raw(["id": "c", "at": 9])]])
        XCTAssertEqual(clean.resetAt, 10)
        XCTAssertEqual(clean.samples.map(\.id), ["a"])
        XCTAssertEqual(ReadingSpeed.sanitizeProfile(dictionary: ["resetAt": -4, "samples": "none"]), ReadingSpeedProfile())
    }

    // MARK: The store

    func testThePaceIsKept() {
        let (store, file) = store()
        XCTAssertNil(store.syncPayload())
        XCTAssertFalse(store.record(raw: raw(["words": 3])))
        XCTAssertTrue(store.record(raw: raw(["doc": paper])))
        XCTAssertTrue(store.record(raw: raw(["id": "b", "at": 1_800_000_060_000.0])))
        XCTAssertEqual(store.profile.samples.map(\.id), ["b", "a"])
        XCTAssertTrue(store.estimate.personalized)
        XCTAssertGreaterThan(store.estimate.accountWpm, 238)
        XCTAssertEqual(ReadingSpeedStore(fileURL: file).profile, store.profile)
        XCTAssertEqual(ReadingSpeedStore(fileURL: file).estimate, store.estimate)
    }

    func testResettingStartsOverOnEveryDevice() throws {
        let (store, file) = store()
        let (other, _) = self.store()
        store.record(raw: raw())
        XCTAssertTrue(other.applySynced(try XCTUnwrap(store.syncPayload())))
        XCTAssertEqual(other.profile, store.profile)

        store.reset(now: Date(timeIntervalSince1970: 1_800_000_001.5))
        XCTAssertEqual(store.profile, ReadingSpeedProfile(resetAt: 1_800_000_001_500))
        XCTAssertEqual(ReadingSpeedStore(fileURL: file).profile, store.profile)
        XCTAssertEqual(store.estimate.roundedAccountWpm, 238)
        // What the other device still has doesn't bring the pace back.
        XCTAssertFalse(store.applySynced(try XCTUnwrap(other.syncPayload())))
        XCTAssertTrue(other.applySynced(try XCTUnwrap(store.syncPayload())))
        XCTAssertEqual(other.profile, store.profile)
        XCTAssertFalse(other.applySynced(try XCTUnwrap(store.syncPayload())), "Nothing new the second time")

        store.erase()
        XCTAssertNil(store.syncPayload())
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    /// As sync carries it: through JSON, with the piece's hash and no address.
    func testWhatSyncSendsComesBackWhole() throws {
        let (store, _) = store()
        store.record(raw: raw(["doc": paper, "seconds": 41.3, "lens": "supercut", "weight": 0.85]))
        let data = try JSONSerialization.data(withJSONObject: XCTUnwrap(store.syncPayload()))
        let back = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(ReadingSpeed.sanitizeProfile(dictionary: back), store.profile)
    }

    func testAPieceIsTimedAtTheReadersPaceInIt() throws {
        let (store, _) = store()
        // The page hashes the address as sync writes it, without how it was shared.
        let url = try XCTUnwrap(URL(string: "https://example.com/paper?utm_source=mail#top"))
        let elsewhere = try XCTUnwrap(URL(string: "https://example.com/other"))
        XCTAssertEqual(store.effectiveWPM(for: url, enabled: true), 238, accuracy: 1e-9)
        for i in 0..<12 { store.record(raw: raw(["id": "u\(i)", "at": 1.8e12 + Double(i)])) }
        for i in 0..<6 { store.record(raw: raw(["id": "d\(i)", "at": 1.9e12 + Double(i), "seconds": 100.0, "doc": paper])) }
        let usual = store.activeWPM(enabled: true)
        XCTAssertLessThan(store.effectiveWPM(for: url, enabled: true), usual)
        XCTAssertEqual(store.effectiveWPM(for: elsewhere, enabled: true), usual)
        XCTAssertEqual(store.effectiveWPM(enabled: true), usual)
        XCTAssertEqual(store.effectiveWPM(for: url, enabled: false), 238)
        XCTAssertEqual(store.activeWPM(enabled: false), 238)
    }

    // MARK: The page

    /// What the page is told, and what it tells Spine back.
    func testThePageLearnsThePaceAndTeachesIt() async throws {
        let speeds = ReadingSpeedStore.shared, settings = ReaderSettings.shared
        let learned = settings.learnReadingSpeed
        speeds.erase()
        settings.learnReadingSpeed = true
        defer {
            speeds.erase()
            settings.learnReadingSpeed = learned
        }
        let controller = ReaderController()
        await controller.ready()
        // Hears every command, and answers the two about pace itself.
        _ = try await controller.webView.callAsyncJavaScript("""
            const command = window.spine.command;
            window.heard = [];
            window.spine.command = (name, args) => {
              window.heard.push({ name, args: name === 'open' ? args.readingSpeed : args });
              return ['active', 'readingSpeed'].includes(name) ? null : command(name, args);
            };
            """, contentWorld: .page)
        func heard(_ name: String) async throws -> [[String: Any]] {
            try await Task.sleep(for: .milliseconds(200))
            let all = try await controller.webView.callAsyncJavaScript("return window.heard", contentWorld: .page) as? [[String: Any]] ?? []
            return all.filter { $0["name"] as? String == name }.compactMap { $0["args"] as? [String: Any] }
        }
        func post(_ changes: [String: Any]) async throws {
            _ = try await controller.webView.callAsyncJavaScript("window.webkit.messageHandlers.spine.postMessage(body)",
                                                                 arguments: ["body": raw(changes)], contentWorld: .page)
        }

        // Under a sheet before the page has opened.
        controller.setReadingActive(false)
        let url = try XCTUnwrap(URL(string: "https://example.com/paper?utm_source=mail"))
        let content = ArticleContent(json: ["html": "<p>One sentence. Another one.</p>", "words": 4, "meta": ["title": "A paper", "url": url.absoluteString]])
        await controller.open(.placeholder(for: url, title: "A paper"), content: content, notes: nil, position: nil,
                              settings: settings.web(.light), access: ["ready": false, "consent": false],
                              insets: EdgeInsets(top: 107, leading: 0, bottom: 108, trailing: 0))
        let opened = try await heard("open")
        XCTAssertEqual(opened.first?["wpm"] as? Double ?? 0, 238, accuracy: 1e-9)
        XCTAssertEqual(opened.first?["enabled"] as? Bool, true)
        XCTAssertEqual(opened.first?["docKey"] as? String, "https://example.com/paper")
        var active = try await heard("active")
        XCTAssertEqual(active.map { $0["active"] as? Bool }, [false])
        controller.setReadingActive(true)
        active = try await heard("active")
        XCTAssertEqual(active.last?["active"] as? Bool, true)

        // A sample changes the pace, and the page hears of it once.
        try await post(["doc": paper])
        var paces = try await heard("readingSpeed")
        XCTAssertEqual(speeds.profile.samples.map(\.id), ["a"])
        XCTAssertEqual(paces.count, 1)
        XCTAssertEqual(paces.last?["wpm"] as? Double ?? 0, speeds.effectiveWPM(for: url, enabled: true), accuracy: 1e-9)
        controller.refreshReadingSpeed()
        paces = try await heard("readingSpeed")
        XCTAssertEqual(paces.count, 1, "The page was told the same pace twice")

        // Turned off, nothing is learned and the times go back to the average.
        settings.learnReadingSpeed = false
        controller.refreshReadingSpeed()
        try await post(["id": "b"])
        paces = try await heard("readingSpeed")
        XCTAssertEqual(paces.last?["enabled"] as? Bool, false)
        XCTAssertEqual(paces.last?["wpm"] as? Double, 238)
        XCTAssertEqual(speeds.profile.samples.count, 1)
        await controller.close()
    }

    // MARK: The library's times

    func testTheLibrarysTimesFollowThePace() throws {
        var record = ArticleRecord.placeholder(for: try XCTUnwrap(URL(string: "https://example.com/essay")), title: "An essay")
        XCTAssertNil(record.minutes(at: 300))
        XCTAssertNil(record.minutesLeft(at: 300))
        XCTAssertNil(record.supercutMinutes(at: 300))
        record.words = 4760
        XCTAssertEqual(record.minutes, 20)
        XCTAssertEqual(record.minutes(at: 476), 10)
        XCTAssertEqual(record.readingTime(at: 119), "40 min")
        record.read(to: 0.5)
        XCTAssertEqual(record.minutesLeft, 10)
        XCTAssertEqual(record.minutesLeft(at: 476), 5)
        XCTAssertEqual(record.readingTime(at: 476), "5 min left")

        // Notes from before Spine kept the Supercut's words have its minutes.
        record.supercutMinutes = 6
        XCTAssertEqual(record.supercutMinutes(at: 238), 6)
        XCTAssertEqual(record.supercutMinutes(at: 476), 3)
        record.supercutWords = 952
        XCTAssertEqual(record.supercutMinutes(at: 238), 4)
        XCTAssertEqual(record.supercutMinutes(at: 476), 2)

        record.kind = .book
        record.progress = 0
        record.chapterCount = 3
        record.words = 238 * 260
        XCTAssertEqual(record.bookProgressLabel(at: 476), "3 chapters · 2h 10m")
        XCTAssertEqual(record.estimatedHoursText, "4h 20m")
    }

    /// An index saved before Spine kept those words still loads.
    func testAnOlderRecordLoadsWithoutTheNewWords() throws {
        var record = ArticleRecord.placeholder(for: try XCTUnwrap(URL(string: "https://example.com/essay")), title: "An essay")
        record.supercutMinutes = 3
        let data = try JSONEncoder().encode(record)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("supercutWords"))
        XCTAssertEqual(try JSONDecoder().decode(ArticleRecord.self, from: data), record)
    }

    func testNotesKeepTheirWords() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        var record = ArticleRecord.placeholder(for: try XCTUnwrap(URL(string: "https://example.com/essay")), title: "An essay")
        record.state = .ready
        try JSONEncoder().encode([record]).write(to: folder.appendingPathComponent("index.json"))
        let library = Library(folder: folder)
        library.saveNotes(record.id, ["notes": ["keySentences": ["s1"]]], supercut: 2, outline: 1, supercutWords: 500, outlineWords: 90)
        XCTAssertEqual(library.record(record.id)?.supercutWords, 500)
        XCTAssertEqual(library.record(record.id)?.outlineWords, 90)
        library.saveNotes(record.id, ["notes": ["keySentences": ["s2"]]], supercut: 3, outline: 1)
        XCTAssertNil(library.record(record.id)?.supercutWords, "The new notes are timed by the old ones’ words")
    }
}
