import Foundation
import XCTest
@testable import Spine

@MainActor
final class BookModelTests: XCTestCase {
    private let url = "https://example.org/books/rivers"
    private let cover = Data([0x89, 0x50, 0x4e, 0x47])
    private let note: [String: Any] = ["fingerprint": "abc", "createdAt": 1700000000123.0, "notes": ["keySentences": ["s1"]]]

    private var emptyFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true) }

    private func library(in given: URL? = nil) throws -> Library {
        let folder = given ?? emptyFolder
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

    func testMappingRequiresEveryPermission() {
        for bits in 0..<32 {
            let access = BookAnalysisAccess(signedIn: bits & 1 != 0, planRefused: bits & 2 == 0,
                consent: bits & 4 != 0, bookMapConsent: bits & 8 != 0, autoRead: bits & 16 != 0)
            XCTAssertEqual(access.canMap, bits & 15 == 15)
            XCTAssertEqual(access.canStartAutomatically, bits == 31)
        }
    }

    func testImportCollisionKeepsBothAndReusesIdenticalImports() async throws {
        let library = try library()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("# Notes\n\nFirst draft".utf8).write(to: file)
        let first = try await library.importBook(from: file, autoMap: false)
        library.saveBookPosition(first.id, chapterId: "ch-001", chapterIndex: 0, n: 1, letter: nil, ratio: 0.4)
        library.saveChapterNotes(first.id, chapterId: "ch-001", notes: note)
        let same = try await library.importBook(from: file, autoMap: false)
        XCTAssertEqual(same.progress, 0.4)
        try Data("# Notes\n\nAnother draft".utf8).write(to: file)
        do {
            try await library.importBook(from: file, autoMap: false)
            XCTFail("An interactive import should ask before replacing text")
        } catch let conflict as BookImportConflictError {
            XCTAssertEqual(conflict.existingTitle, "Notes")
            let second = try library.importBook(conflict.imported, autoMap: false, conflictPolicy: .keepBoth)
            XCTAssertNotEqual(first.id, second.id)
            XCTAssertEqual(library.bookManifest(second.id)?.meta.url, second.url.absoluteString)
            XCTAssertEqual(library.bookChapter(second.id, chapterId: "ch-001")?.bookUrl, second.url.absoluteString)
            XCTAssertEqual(library.bookChapter(first.id, chapterId: "ch-001")?.blocks, ["<p>First draft</p>"])
            XCTAssertEqual(library.bookChapter(second.id, chapterId: "ch-001")?.blocks, ["<p>Another draft</p>"])
            let again = try await library.importBook(from: file, autoMap: false, conflictPolicy: .keepBoth)
            XCTAssertEqual(second.id, again.id)
            XCTAssertEqual(library.books.count, 2)
            XCTAssertEqual(library.record(first.id)?.progress, 0.4)
            XCTAssertNotNil(library.chapterNotes(first.id, chapterId: "ch-001"))
            let replacement = try library.importBook(conflict.imported, autoMap: false, conflictPolicy: .replace)
            XCTAssertEqual(first.id, replacement.id)
            XCTAssertNil(library.position(first.id))
            XCTAssertNil(library.chapterNotes(first.id, chapterId: "ch-001"))
            XCTAssertTrue(library.chapterProgress(first.id).isEmpty)
        }
    }

    func testFailedShareRetainedUntilRetryOrRemoval() async throws {
        let library = try library()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("   ".utf8).write(to: file)
        func finish() async throws {
            for _ in 0..<200 where !library.working.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(library.working.isEmpty)
        }
        for retry in [true, false] {
            let inbox = try Inbox.putBook(fileURL: file)
            defer { Inbox.removeBook(inbox) }
            library.importSharedBook(inbox)
            try await finish()
            let failure = try XCTUnwrap(library.books.first { $0.inboxBookID == inbox.id })
            XCTAssertEqual(failure.state, .failed)
            XCTAssertNotNil(failure.failure)
            XCTAssertTrue(Inbox.waitingBooks().contains { $0.id == inbox.id })
            if retry {
                try Data("# Shared\n\nReadable text".utf8).write(to: Inbox.bookFileURL(for: inbox))
                library.retrySharedBook(failure)
                try await finish()
                XCTAssertTrue(library.books.contains { $0.title == "Shared" && $0.state == .ready })
            } else { library.remove(failure.id) }
            XCTAssertNil(library.record(failure.id))
            XCTAssertFalse(Inbox.waitingBooks().contains { $0.id == inbox.id })
        }
    }

    func testNotesUseLatestTimestampAndAdvanceOnEdit() throws {
        let library = try library()
        let id = try library.saveBook(manifest: manifest, chapters: chapters).id
        var legacy = note
        legacy["savedAt"] = 10.0
        legacy["at"] = 20.0
        library.saveChapterNotes(id, chapterId: "ch-001", notes: legacy)
        func timestamp() throws -> Double {
            let meta = library.syncRows().first?["chapterNotesMeta"] as? [String: [String: Any]]
            return try XCTUnwrap(meta?["ch-001"]?["at"] as? Double)
        }
        let initial = try timestamp()
        XCTAssertEqual(initial, 1700000000123)
        legacy["bridges"] = ["s1": "A new bridge"]
        library.saveChapterNotes(id, chapterId: "ch-001", notes: legacy)
        XCTAssertGreaterThan(try timestamp(), initial)
    }

    func testFutureFictionAndFootnotePresentation() throws {
        let entry = manifest.chapters[1]
        let digest = try XCTUnwrap(map.chapters[entry.id])
        let next = ReaderController.nextChapter(entry, digest: digest, mode: .fiction)
        XCTAssertEqual(Set(next.keys), ["id", "title", "words", "index"])
        XCTAssertEqual(ReaderController.nextChapter(entry, digest: digest, mode: .nonfiction)["summary"] as? String, digest.summary)
        XCTAssertNil(BookContentsView.visibleDigest(digest, mode: .fiction, index: 1, current: 0, finished: false))
        XCTAssertEqual(BookContentsView.visibleDigest(digest, mode: .fiction, index: 1, current: 0, finished: true), digest)
        XCTAssertFalse(Footnote.message(["anchor": "fn-1", "canJump": false]).canJump)
        XCTAssertTrue(Footnote.message(["anchor": "note", "canJump": true]).canJump)
        XCTAssertTrue(Footnote.message(["number": 1]).canJump)
    }

    func testNumberedSearchAndChapterSectionExport() throws {
        let library = try library()
        var bodies = chapters
        bodies[0].blocks = [
            "<pre>Example. Hidden.</pre>", "<table><tr><td><p>Hidden.</p></td></tr></table>",
            "<figure><figcaption><p>Hidden.</p></figcaption></figure>", "<pre><p>Hidden.</p></pre>",
            "<ul><li>One</li><li class=\"item\">Two</li></ul>",
            "<p class=\"body\">Three.<sup class=\"fn\">Hidden. Hidden.</sup> Find me.</p>"
        ]
        let id = try library.saveBook(manifest: manifest, chapters: bodies).id
        XCTAssertEqual(library.searchBook(id, query: "Find me").first?.sentenceN, 4)
        XCTAssertTrue(library.searchBook(id, query: "Hidden").isEmpty)
        library.saveChapterNotes(id, chapterId: "ch-001", notes: ["notes": [
            "sections": ["2": ["summary": "Two."], "1": "One."] as [String: Any],
            "chapters": [["title": "Turning point", "summary": "Three."]]
        ] as [String: Any]])
        let export = library.exportBookObsidianMarkdown(id)
        XCTAssertTrue(export.contains("#### Section notes\n\n- One.\n- Two.\n- **Turning point** — Three."))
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

    func testBookSearchIgnoresCaseAndAccentsAndSeesEdits() throws {
        let library = try library()
        let texts = ["Café Zürich — a “naïve” plan.", "CAFE\u{301} again, in Straße 9.", "The ﬁnal word\u{2060}join.", "東京 and Ελλάδα.", "Plain text only."]
        var bodies = chapters
        bodies[0].blocks = texts.map { "<p>\($0)</p>" }
        bodies[1].blocks = ["<p>One. Two. The café, three.</p>"]
        let id = try library.saveBook(manifest: manifest, chapters: bodies).id
        // Each search finds the paragraphs that Apple's own comparison does, whether or not the bytes are checked first.
        for term in ["cafe", "CAFÉ", "cafe\u{301}", "zurich", "naïve", "“", "—", "strasse", "straße", "final", "ﬁnal", "wordjoin", "\u{2060}", "東京", "ελλαδα", "plain", "e", "zz"] {
            let expected = texts.indices.filter { texts[$0].range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            let hits = library.searchBook(id, query: term).filter { $0.chapterId == "ch-001" }
            XCTAssertEqual(hits.map(\.id), expected.map { "ch-001:\($0):0" }, term)
        }
        XCTAssertEqual(library.searchBook(id, query: "cafe").last?.sentenceN, 3)
        // The text of the last book searched is kept, so a change to the book must replace it.
        bodies[1].blocks = ["<p>The harbour.</p>"]
        _ = try library.saveBook(manifest: manifest, chapters: bodies)
        XCTAssertEqual(library.searchBook(id, query: "harbour").map(\.sentenceN), [1])
        XCTAssertEqual(library.searchBook(id, query: "cafe").map(\.chapterId), ["ch-001", "ch-001"])
    }

    /// A file can fail to open for a moment and look the same afterwards. The
    /// next search must find what this one couldn't read.
    func testBookSearchFindsWhatItCouldNotReadBefore() throws {
        let folder = emptyFolder
        let library = try library(in: folder)
        let id = try library.saveBook(manifest: manifest, chapters: chapters).id
        let book = folder.appendingPathComponent(id, isDirectory: true)
        func whileClosed(_ url: URL, _ search: () -> Void) throws {
            let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions])
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
            defer { XCTAssertNoThrow(try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)) }
            search()
        }

        try whileClosed(book.appendingPathComponent("chapters/ch-002.json")) {
            XCTAssertEqual(library.searchBook(id, query: "river").map(\.chapterId), ["ch-001"])
        }
        XCTAssertEqual(library.searchBook(id, query: "river").map(\.chapterId), ["ch-001", "ch-002"])

        try whileClosed(book) { XCTAssertEqual(library.searchBook(id, query: "river").count, 0) }
        XCTAssertEqual(library.searchBook(id, query: "river").map(\.chapterId), ["ch-001", "ch-002"])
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

    func testFirstPairingPreservesLocalEditionWithItsState() throws {
        let local = try library()
        let remote = try library()
        let id = try local.saveBook(manifest: manifest, chapters: chapters, bookMap: map).id
        local.saveChapterNotes(id, chapterId: "ch-001", notes: note)
        local.saveBookPosition(id, chapterId: "ch-002", chapterIndex: 1, n: 2, letter: nil, ratio: 0.5)
        try local.saveHighlights(id, marks)
        var other = manifest
        var bodies = chapters
        other.chapters[0].fingerprint = "new"
        bodies[0].blocks = ["<p>Unrelated text</p>"]
        try remote.saveBook(manifest: other, chapters: bodies)
        let item: [String: Any] = ["kind": "book", "manifest": String(repeating: "b", count: 32)]
        let change: [String: Any] = [
            "localURL": url, "item": item, "highlights": [], "expected": try XCTUnwrap(local.syncRows().first?["revision"]),
            "manifest": try XCTUnwrap(remote.syncReadBookManifest(url: url)),
            "chapters": try Dictionary(uniqueKeysWithValues: other.chapters.map {
                ($0.id, try XCTUnwrap(remote.syncReadBookChapter(url: url, chapterId: $0.id)))
            })
        ]
        XCTAssertTrue(try local.applySync(change))
        XCTAssertEqual(local.books.count, 2)
        XCTAssertEqual(local.bookChapter(id, chapterId: "ch-001"), bodies[0])
        XCTAssertNil(local.bookMap(id))
        XCTAssertNil(local.position(id))
        let copy = try XCTUnwrap(local.books.first { $0.id != id })
        XCTAssertEqual(local.bookManifest(copy.id)?.meta.url, copy.url.absoluteString)
        XCTAssertEqual(local.bookChapter(copy.id, chapterId: "ch-001")?.bookUrl, copy.url.absoluteString)
        XCTAssertEqual(local.bookChapter(copy.id, chapterId: "ch-001")?.blocks, chapters[0].blocks)
        XCTAssertEqual(local.bookMap(copy.id), map)
        XCTAssertEqual(local.bookHighlights(copy.id).count, 2)
        XCTAssertEqual(local.chapterNotes(copy.id, chapterId: "ch-001") as? NSDictionary, note as NSDictionary)
        XCTAssertEqual(copy.progress, 0.625)
        XCTAssertNil(local.syncRows().first { $0["url"] as? String == copy.url.absoluteString }?["base"])
    }

    func testSyncResetPrunesOldStateAndKeepsNewChapterProgress() throws {
        let library = try library()
        let id = try library.saveBook(manifest: manifest, chapters: chapters, bookMap: map).id
        library.saveChapterNotes(id, chapterId: "ch-001", notes: note)
        library.saveBookPosition(id, chapterId: "ch-001", chapterIndex: 0, n: 2, letter: nil, ratio: 0.5)
        let row = try XCTUnwrap(library.syncRows().first)
        let reset = Date().timeIntervalSince1970 * 1000 + 10_000
        var progress = try XCTUnwrap(row["chapterProgress"] as? [String: Any])
        progress["ch-002"] = ["ratio": 0.2, "finished": false, "at": reset + 1] as [String: Any]
        let item: [String: Any] = [
            "kind": "book", "v": 2, "resetAt": reset, "manifest": String(repeating: "a", count: 32),
            "chapterProgress": progress, "position": try XCTUnwrap(row["position"]),
            "bookMap": ["at": reset - 1], "chapterNotes": ["ch-001": ["at": reset - 1], "ch-002": ["at": reset]]
        ]
        let change: [String: Any] = [
            "localURL": url, "expected": try XCTUnwrap(row["revision"]), "item": item, "highlights": [],
            "bookMap": try XCTUnwrap(library.syncReadBookMap(url: url)),
            "chapterNotes": ["ch-001": note, "ch-002": ["savedAt": reset]]
        ]
        XCTAssertTrue(try library.applySync(change))
        XCTAssertNil(library.position(id))
        XCTAssertEqual(library.record(id)?.progress, 0)
        XCTAssertNil(library.chapterProgress(id)["ch-001"])
        XCTAssertEqual(library.chapterProgress(id)["ch-002"]?.ratio, 0.2)
        XCTAssertNil(library.bookMap(id))
        XCTAssertNil(library.chapterNotes(id, chapterId: "ch-001"))
        XCTAssertNotNil(library.chapterNotes(id, chapterId: "ch-002"))
        let result = try XCTUnwrap(library.syncRows().first)
        let base = try XCTUnwrap(result["base"] as? [String: Any])
        XCTAssertEqual(result["resetAt"] as? Double, reset)
        XCTAssertEqual(base["resetAt"] as? Double, reset)
        XCTAssertEqual(base["v"] as? Int, 2)
        XCTAssertNil(base["bookMap"])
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
        var edited = note
        edited["lists"] = ["new"]
        receiver.saveNotes(id, edited, supercut: 1, outline: 1)
        let updated = try XCTUnwrap(receiver.syncRows().first?["notesMeta"] as? [String: Any])
        XCTAssertGreaterThan(try XCTUnwrap(updated["at"] as? Double), 1700000000123)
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
