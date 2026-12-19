import Foundation
import XCTest
@testable import Spine

@MainActor
final class BookModelTests: XCTestCase {
    private let url = "https://example.org/books/rivers"
    private let cover = Data([0x89, 0x50, 0x4e, 0x47])
    private let note: [String: Any] = ["fingerprint": "abc", "createdAt": 1700000000123.0, "notes": ["keySentences": ["s1"]]]

    private func library() throws -> Library {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: folder.appendingPathComponent("index.json"))
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return Library(folder: folder)
    }

    private var manifest: BookManifest {
        let meta = BookMeta(url: url, title: "Rivers: A History", subtitle: "Headwaters", byline: "A. Writer",
            publisher: "River Press", published: "2025", sourceFormat: "epub",
            cover: "data:image/png;base64," + cover.base64EncodedString(), words: 4000, chapterCount: 2)
        return BookManifest(meta: meta, chapters: [
            BookChapterEntry(id: "ch-001", index: 0, title: "Origins", part: "Part I", words: 1000, fingerprint: "a"),
            BookChapterEntry(id: "ch-002", index: 1, title: "The delta", words: 3000, fingerprint: "b")
        ])
    }

    private var chapters: [BookChapterContent] {
        [
            BookChapterContent(bookUrl: url, chapterId: "ch-001", index: 0, title: "Origins", part: "Part I", words: 1000,
                blocks: ["<h2>Origins</h2>", "<p>A spring rose. The <em>river</em> &amp; the valley changed.</p>"],
                footnotes: ["fn-1": BookFootnote(label: "1", text: "Source")]),
            BookChapterContent(bookUrl: url, chapterId: "ch-002", index: 1, title: "The delta", words: 3000,
                blocks: ["<p>A RIVER&#x2019;s end.</p>", "<p>The flood came.</p>"])
        ]
    }

    private var map: BookMapData {
        let synthesis = BookSynthesis(bookMode: .nonfiction, thesis: "Water shapes trade.", arc: "From spring to sea.",
            readingPaths: BookReadingPaths(fastPath: BookReadingPath(minutes: 4, chapters: ["ch-001"], note: "Read Origins."),
                deepPath: BookReadingPath(minutes: 17, note: "Read both.")),
            coreConcepts: [BookConcept(name: "Erosion", summary: "Water moves soil.", chapters: ["ch-001"])],
            tensionsAndLimits: ["The evidence is seasonal."], parts: [])
        var digests: [String: BookChapterDigest] = [:]
        for entry in manifest.chapters {
            digests[entry.id] = BookChapterDigest(chapterId: entry.id, summary: entry.index == 0 ? "The spring rose." : "A future flood.",
                role: "evidence", recommendedLens: "read", recommendedWhy: "The sequence matters.", keyClaims: ["Soil moves."],
                keyTerms: [BookTerm(term: "Silt", definition: "Fine sediment")], callbacks: [])
        }
        return BookMapData(model: "test", createdAt: 1700000000000, synthesis: synthesis, chapters: digests)
    }

    private var marks: [[String: Any]] {
        [
            ["id": "b", "chapter": "ch-002", "color": "blue", "quote": "The flood came.", "note": "Second margin",
             "parts": [["n": 2, "frag": 0, "start": 0, "end": 15, "hash": "b"]], "at": 200],
            ["id": "a", "chapter": "ch-001", "color": "yellow", "quote": "A spring rose.", "note": "First margin",
             "parts": [["n": 1, "frag": 0, "start": 0, "end": 14, "hash": "a"]], "at": 100]
        ]
    }

    // Fixed outputs from share/lib/book-schema.js, including NFKC, whitespace,
    // JSON escaping, the fallback slug and the 64-character cut before trim.
    func testCanonicalURL() {
        let prefix = "https://read-with-spine.vercel.app/books/"
        XCTAssertEqual(BookCanonical.url(title: "The Revenge of Geography", byline: "Robert D. Kaplan", sourceFormat: "epub"),
                       prefix + "the-revenge-of-geography-4e74e37ead4f60ef")
        XCTAssertEqual(BookCanonical.url(title: " Ａ / \"Bird\"\u{00a0}  &  Café  ", byline: "J. DE\nLEŸ", sourceFormat: "pdf"),
                       prefix + "a-bird-caf-dd9ed4eca6d963b2")
        XCTAssertEqual(BookCanonical.url(title: "日本", byline: nil, sourceFormat: "markdown"), prefix + "book-e056e30cbb7cab17")
        let name = String(repeating: "a", count: 63)
        XCTAssertEqual(BookCanonical.url(title: name + " b", byline: "", sourceFormat: "web"), prefix + name + "-c8be0af651c711e2")
    }

    func testBookStorageAndProgress() throws {
        let library = try library()
        let book = try library.saveBook(manifest: manifest, chapters: chapters)
        let id = book.id
        XCTAssertEqual(book.readingTime, "2 chapters · 17 min")
        XCTAssertEqual(library.bookManifest(id), manifest)
        XCTAssertEqual(library.bookChapter(id, chapterId: "ch-001"), chapters[0])
        XCTAssertEqual(library.bookCoverImageData(id), cover)
        XCTAssertTrue(library.articleItems.isEmpty)
        XCTAssertNil(library.currentBook)
        library.saveBookMap(id, map)
        library.saveChapterNotes(id, chapterId: "ch-001", notes: note)
        library.saveChapterProgress(id, chapterId: "ch-002", ratio: 0, finished: false, lens: "outline")
        library.saveBookPosition(id, chapterId: "ch-002", chapterIndex: 1, n: 3, letter: 0, ratio: 0.5)
        XCTAssertEqual(library.currentBook?.id, id)
        XCTAssertEqual(library.currentBook?.currentChapterTitle, "The delta")
        XCTAssertEqual(library.currentBook?.progress, 0.625)
        XCTAssertEqual(library.currentBook?.readingTime, "Ch. 2 of 2 · 63%")
        XCTAssertEqual(library.position(id)?["bookRatio"] as? Double, 0.625)
        XCTAssertEqual(library.position(id)?["letter"] as? Int, 0)
        XCTAssertEqual(library.chapterProgress(id)["ch-002"]?.lens, "outline")
        XCTAssertEqual(library.bookMap(id), map)
        XCTAssertEqual(library.books.first?.hasBookMap, true)
        XCTAssertEqual((library.chapterNotes(id, chapterId: "ch-001") as? NSDictionary), note as NSDictionary)
        library.setBookMode(id, .fiction)
        XCTAssertEqual(library.bookMode(id), .fiction)
        library.saveBookPosition(id, chapterId: "ch-002", chapterIndex: 1, n: nil, letter: nil, ratio: 1)
        XCTAssertEqual(library.books.first?.bookProgressLabel, "Finished")
        library.setFinished(id, false)
        XCTAssertEqual(library.books.first?.progress, 0)
        XCTAssertEqual(library.position(id)?["chapter"] as? String, "ch-001")
        var long = book
        long.words = 238 * 260
        XCTAssertEqual(long.estimatedHoursText, "4h 20m")
        XCTAssertEqual(try Library.decodeIndex(Library.encodeIndex([long])), [long])
    }

    func testSearchAndExport() throws {
        let library = try library()
        let id = try library.saveBook(manifest: manifest, chapters: chapters, bookMap: map).id
        try library.saveHighlights(id, marks)
        let highlights = library.bookHighlights(id)
        XCTAssertEqual(highlights.map(\.id), ["a", "b"])
        XCTAssertEqual(highlights.first?.note, "First margin")
        XCTAssertEqual(highlights.last?.sentenceN, 2)
        try library.saveHighlights(id, chapterId: "ch-002", items: [])
        XCTAssertEqual(library.bookHighlights(id).map(\.id), ["a"])
        try library.saveHighlights(id, chapterId: "ch-002", items: [marks[0]])
        let hits = library.searchBook(id, query: " riVer ")
        XCTAssertEqual(hits.map(\.chapterId), ["ch-001", "ch-002"])
        XCTAssertEqual(hits.map(\.sentenceN), [2, 1])
        XCTAssertEqual(hits.first?.snippet, "A spring rose. The river & the valley changed.")
        XCTAssertEqual(hits.last?.snippet, "A RIVER’s end.")
        XCTAssertTrue(library.searchBook(id, query: "<em>").isEmpty)
        XCTAssertTrue(library.searchBook(id, query: "  ").isEmpty)
        let markdown = library.exportBookObsidianMarkdown(id)
        XCTAssertTrue(markdown.hasPrefix("---\nkind: book\ntitle: \"Rivers: A History\""))
        var rest = markdown[...]
        for text in ["## Book Spine", "Water shapes trade.", "From spring to sea.", "Erosion", "The evidence is seasonal.",
                     "### Origins", "The spring rose.", "> A spring rose.", "First margin", "### The delta", "A future flood.",
                     "> The flood came.", "Second margin"] {
            rest = rest[try XCTUnwrap(rest.range(of: text), text).upperBound...]
        }
    }

    func testBookSyncRoundTripAndStaleRevision() throws {
        let source = try library()
        let destination = try library()
        let id = try source.saveBook(manifest: manifest, chapters: chapters, bookMap: map).id
        source.saveChapterNotes(id, chapterId: "ch-001", notes: note)
        source.saveChapterProgress(id, chapterId: "ch-001", ratio: 1, finished: true, lens: "supercut")
        source.setBookMode(id, .fiction)
        source.saveBookPosition(id, chapterId: "ch-002", chapterIndex: 1, n: 1, letter: 8, ratio: 0.5)
        try source.saveHighlights(id, marks)
        let row = try XCTUnwrap(source.syncRows().first)
        XCTAssertEqual(row["kind"] as? String, "book")
        XCTAssertEqual(row["manifestDirty"] as? Bool, true)
        XCTAssertEqual((row["bookMapMeta"] as? [String: Any])?["at"] as? Double, map.createdAt)
        XCTAssertEqual((row["chapterNotesMeta"] as? [String: [String: Any]])?["ch-001"]?["fingerprint"] as? String, "abc")
        var item = row.filter { ["kind", "added", "chapterProgress", "bookMode", "position"].contains($0.key) }
        item["manifest"] = String(repeating: "c", count: 32)
        item["bookMap"] = ["blob": String(repeating: "d", count: 32), "v": 1, "at": map.createdAt + 2000] as [String: Any]
        item["chapterNotes"] = ["ch-001": ["blob": String(repeating: "e", count: 32), "fingerprint": "abc", "at": 1700000000123.0] as [String: Any]]
        item["marks"] = Dictionary(uniqueKeysWithValues: marks.map { ($0["id"] as! String, $0.filter { $0.key != "id" }) })
        var download: [String: Any] = ["localURL": url, "url": url, "item": item, "highlights": marks, "expected": NSNull()]
        var raw = try XCTUnwrap(source.syncReadBookManifest(url: url) as? [String: Any])
        var entries = try XCTUnwrap(raw["chapters"] as? [[String: Any]])
        for i in entries.indices { entries[i]["body"] = String(repeating: String(i), count: 32) }
        raw["chapters"] = entries
        download["manifest"] = raw
        download["chapters"] = try Dictionary(uniqueKeysWithValues: manifest.chapters.map {
            ($0.id, try XCTUnwrap(source.syncReadBookChapter(url: url, chapterId: $0.id)))
        })
        download["bookMap"] = source.syncReadBookMap(url: url)
        download["chapterNotes"] = ["ch-001": try XCTUnwrap(source.syncReadChapterNotes(url: url, chapterId: "ch-001"))]
        XCTAssertTrue(try destination.applySync(download))
        XCTAssertEqual(destination.bookManifest(id)?.meta, manifest.meta)
        XCTAssertEqual(destination.bookChapter(id, chapterId: "ch-002"), chapters[1])
        XCTAssertEqual(destination.bookCoverImageData(id), cover)
        XCTAssertEqual(destination.bookMap(id), map)
        XCTAssertEqual(destination.chapterNotes(id, chapterId: "ch-001") as? NSDictionary, note as NSDictionary)
        XCTAssertEqual(destination.chapterProgress(id), source.chapterProgress(id))
        XCTAssertEqual(destination.bookMode(id), .fiction)
        XCTAssertEqual(destination.bookHighlights(id), source.bookHighlights(id))
        XCTAssertEqual(destination.currentBook?.progress, 0.625)
        let received = try XCTUnwrap(destination.syncRows().first)
        XCTAssertEqual(received["manifestDirty"] as? Bool, false)
        XCTAssertEqual((received["bookMapMeta"] as? [String: Any])?["at"] as? Double, map.createdAt + 2000)
        XCTAssertEqual(received["base"] as? NSDictionary, item as NSDictionary)
        XCTAssertEqual(received["position"] as? NSDictionary, row["position"] as? NSDictionary)
        // The uploader receives the committed manifest without its own blobs.
        download["expected"] = row["revision"]
        download["chapters"] = [:] as [String: Any]
        download["bookMap"] = nil
        download["chapterNotes"] = nil
        XCTAssertTrue(try source.applySync(download))
        XCTAssertEqual(source.bookMap(id), map)
        XCTAssertEqual(source.bookChapter(id, chapterId: "ch-001"), chapters[0])
        download["expected"] = received["revision"]
        destination.setBookMode(id, .nonfiction)
        XCTAssertFalse(try destination.applySync(download))
        XCTAssertEqual(destination.bookMode(id), .nonfiction)
        // A committed removal of analysis must not be uploaded again.
        item["bookMap"] = nil
        item["chapterNotes"] = nil
        download["item"] = item
        download["manifest"] = nil
        download["expected"] = destination.syncRows().first?["revision"]
        XCTAssertTrue(try destination.applySync(download))
        XCTAssertNil(destination.bookMap(id))
        XCTAssertNil(destination.chapterNotes(id, chapterId: "ch-001"))
    }

    func testArticleNotesSync() throws {
        let sender = try library()
        let receiver = try library()
        let article = "https://example.org/essay"
        let item: [String: Any] = ["body": String(repeating: "1", count: 32), "added": 1700000000000.0, "marks": [:]]
        var change: [String: Any] = ["localURL": article, "item": item, "highlights": [], "expected": NSNull(),
            "snapshot": ["meta": ["url": article, "title": "Essay"], "words": 1, "blocks": ["<p>Text</p>"]] as [String: Any]]
        XCTAssertTrue(try sender.applySync(change))
        let id = try XCTUnwrap(sender.articleItems.first?.id)
        let stale = sender.syncRows().first?["revision"] as? String
        sender.saveNotes(id, note, supercut: 1, outline: 1)
        let row = try XCTUnwrap(sender.syncRows().first)
        XCTAssertNotEqual(row["revision"] as? String, stale)
        let meta = try XCTUnwrap(row["notesMeta"] as? [String: Any])
        XCTAssertEqual(meta["fingerprint"] as? String, "abc")
        XCTAssertEqual(meta["at"] as? Double, 1700000000123.0)
        change["item"] = item.merging(["notes": meta.merging(["blob": String(repeating: "f", count: 32)]) { _, new in new }]) { _, new in new }
        change["notes"] = sender.syncReadNotes(url: article)
        XCTAssertTrue(try receiver.applySync(change))
        XCTAssertEqual(receiver.notes(id) as? NSDictionary, note as NSDictionary)
        XCTAssertEqual(receiver.articleItems.first?.hasNotes, true)
        XCTAssertTrue(receiver.books.isEmpty)
    }

    func testMalformedReplacementKeepsPreviousBook() throws {
        let library = try library()
        let id = try library.saveBook(manifest: manifest, chapters: chapters, bookMap: map).id
        var bad = chapters
        bad[0].blocks = ["<p>Changed</p>"]
        bad[1].bookUrl = "https://example.org/other"
        XCTAssertThrowsError(try library.saveBook(manifest: manifest, chapters: bad))
        XCTAssertEqual(library.bookChapter(id, chapterId: "ch-001"), chapters[0])
        XCTAssertEqual(library.bookMap(id), map)
        XCTAssertNil(library.syncReadBookChapter(url: url, chapterId: "../manifest"))
        XCTAssertNil(library.syncReadChapterNotes(url: url, chapterId: "../book-map"))
    }

    func testSpoilerBoundaryAndRecap() async throws {
        let library = try library()
        let id = try library.saveBook(manifest: manifest, chapters: chapters, bookMap: map).id
        var calls = 0
        let runner = BookMapRunner(library: library) { kind, user in
            calls += 1
            XCTAssertEqual(kind, "book-recap")
            XCTAssertEqual(user, "Earlier chapters:\n1. The spring rose.\nCurrent chapter through the stopping point:\ns1: At the bridge.")
            return ChatGPTClient.Reply(text: #"{"headline":"Return","recap":"Upstream.","lastThread":"A bridge.","entities":[]}"#, model: "test")
        }
        let result = try await runner.runRecap(bookID: id, chapterId: "ch-002", chapterIndex: 1, currentSentenceN: 1,
                                               chapterSentences: ["At the bridge.", "The ending."])
        XCTAssertEqual(result.sentenceN, 1)
        XCTAssertEqual(result.chapterId, "ch-002")
        XCTAssertEqual(result.headline, "Return")
        do {
            _ = try await runner.runRecap(bookID: id, chapterId: "ch-001", chapterIndex: 1, currentSentenceN: 1, chapterSentences: ["wrong"])
            XCTFail("Mismatched chapter accepted")
        } catch { XCTAssertEqual((error as? ReadError)?.code, "position") }
        XCTAssertEqual(calls, 1)
    }

    func testTwoStageMappingAndCancellation() async throws {
        let library = try library()
        let id = try library.saveBook(manifest: manifest, chapters: chapters).id
        library.setBookMode(id, .fiction)
        let expected = map
        var requests: [String] = []
        let runner = BookMapRunner(library: library) { kind, user in
            requests.append(kind)
            let data: Data
            if kind == "book-map" {
                XCTAssertTrue(user.contains("Chapter digests:"))
                XCTAssertTrue(user.contains("A future flood."))
                XCTAssertFalse(user.contains("A RIVER’s end."))
                data = try JSONEncoder().encode(expected.synthesis)
            } else {
                XCTAssertEqual(kind, "book-digest")
                let first = requests.count == 1
                XCTAssertEqual(user.contains("The delta"), !first)
                XCTAssertEqual(user.contains("The spring rose."), !first)
                XCTAssertEqual(user.contains("A RIVER’s end."), !first)
                let digest = try XCTUnwrap(expected.chapters[first ? "ch-001" : "ch-002"])
                data = try JSONEncoder().encode(["digests": [digest]])
            }
            return ChatGPTClient.Reply(text: String(decoding: data, as: UTF8.self), model: "test")
        }
        runner.start(bookID: id)
        runner.start(bookID: id)
        for _ in 0..<200 {
            if runner.state(for: id) == .ready { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(runner.state(for: id), .ready)
        XCTAssertEqual(requests, ["book-digest", "book-digest", "book-map"])
        XCTAssertEqual(library.bookMap(id)?.chapters, expected.chapters)
        XCTAssertEqual(library.bookMap(id)?.synthesis, expected.synthesis)
        runner.start(bookID: id, force: true)
        runner.cancel(bookID: id)
        await Task.yield()
        XCTAssertEqual(runner.state(for: id), .idle)
        XCTAssertEqual(requests.count, 3)
    }

    func testBookPromptsAndSampling() async throws {
        for (kind, effort) in ["book-map": "high", "book-digest": "medium", "notes": "medium", "lists": "low",
                               "bridges": "low", "book-recap": "low"] {
            XCTAssertEqual(ChatGPTClient.effort(for: kind), effort)
            XCTAssertNotNil(Prompts.shared.systems[kind])
            XCTAssertNotNil(Prompts.shared.schemas[kind])
        }
        XCTAssertEqual(BookPrompt.batches(manifest.chapters, mode: .fiction).map(\.count), [1, 1])
        XCTAssertEqual(BookPrompt.batches(manifest.chapters, mode: .nonfiction).map(\.count), [2])
        let overview = try BookPrompt.overview(manifest, mode: .fiction, through: 1).joined()
        XCTAssertFalse(overview.contains("The delta"))
        XCTAssertFalse(overview.contains("base64"))
        let sample = await BookPrompt.sample(["<p>Opening</p>", "<p>" + String(repeating: "Across the valley. ", count: 7000) + "</p>",
                                             "<h2>Halfway</h2>", "<p>Conclusion</p>"])
        XCTAssertLessThanOrEqual(sample.utf16.count, 80_000)
        XCTAssertTrue(sample.hasPrefix("Opening"))
        XCTAssertTrue(sample.contains("[omitted]"))
        XCTAssertTrue(sample.contains("## Halfway"))
        XCTAssertTrue(sample.hasSuffix("Conclusion"))
    }
}
