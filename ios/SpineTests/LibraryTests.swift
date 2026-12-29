import Network
import PDFKit
import Synchronization
import WebKit
import XCTest
@testable import Spine

/// The library's own rules: the order it keeps, what it says when a link
/// fails, and what it does with a preview.
@MainActor
final class LibraryTests: XCTestCase {
    /// Sign-ins outlast a run, and one for 127.0.0.1 sends the next run's links
    /// to the renderer before the fetch.
    override func setUp() async throws {
        await SiteSession.shared.signOutAll()
    }

    /// The six pieces Dan sends at once, and the sample before them, added
    /// 100 µs apart: all in one second, as -SpineAdd and importInbox add them.
    private func addedTogether() -> [ArticleRecord] {
        let start = Date(timeIntervalSinceReferenceDate: 818_396_517.25)
        let names = ["self-reliance", "noahpinion", "stratechery", "lesswrong", "arstechnica", "ethereum", "lemonde"]
        return names.enumerated().map { index, name in
            var record = ArticleRecord.placeholder(for: URL(string: "https://\(name).example/piece")!, title: name)
            record.addedAt = start.addingTimeInterval(Double(index) * 0.0001)
            return record
        }
    }

    /// Saving and opening Spine again keeps the order: newest first, the
    /// sample last. Whole seconds reversed it (LibraryJourney, run 2).
    func testPiecesAddedTogetherKeepTheirOrderWhenSpineOpensAgain() throws {
        let records = addedTogether()
        XCTAssertEqual(Set(records.map { $0.addedAt.timeIntervalSinceReferenceDate.rounded(.down) }).count, 1,
                       "The pieces should share one second, as they did in the journey")
        let before = Library.newestFirst(records).map(\.title)
        XCTAssertEqual(before.first, "lemonde")
        XCTAssertEqual(before.last, "self-reliance")

        let reopened = try Library.decodeIndex(Library.encodeIndex(records))
        XCTAssertEqual(reopened.map(\.addedAt), records.map(\.addedAt), "Dates must come back exactly")
        XCTAssertEqual(Library.newestFirst(reopened).map(\.title), before)
    }

    /// Undo appends the piece to the library: its date puts it back in place.
    func testUndoPutsAPieceBackWhereItWas() throws {
        var records = try Library.decodeIndex(Library.encodeIndex(addedTogether()))
        let before = Library.newestFirst(records).map(\.title)
        let removed = records.remove(at: 3)
        records.append(removed)
        XCTAssertEqual(Library.newestFirst(records).map(\.title), before)
    }

    /// A page Spine can't reach says so, with trying again first, not that
    /// it has no article (TroubleJourney d, ChatGPTJourney run 3). A PDF or a
    /// page that's gone isn't worth another try: Safari comes first.
    func testAPageSpineCantReachSaysSo() {
        for code in [URLError.Code.cannotConnectToHost, .timedOut, .cannotFindHost, .notConnectedToInternet] {
            let failure = Library.failure(URLError(code))
            XCTAssertEqual(failure.message, "Spine couldn’t reach the site. Check your connection and try again.", "\(code)")
            XCTAssertEqual(failure.kind, .temporary, "\(code)")
        }
        let file = Library.failure(FetchError.unsupported("This link isn’t a web page Spine can read."))
        XCTAssertEqual(file.message, "This link isn’t a web page Spine can read.")
        XCTAssertEqual(file.kind, .unreadable)
        for error in [BookImportError.locked, .scanned, .empty, .oversized, .document] {
            let failure = Library.failure(error)
            XCTAssertTrue(failure.message.contains("PDF"), failure.message)
            XCTAssertEqual(failure.kind, .unreadable, failure.message)
        }
        XCTAssertEqual(Library.failure(FetchError.status(404)).message, "This page doesn’t exist any more.")
        XCTAssertEqual(Library.failure(FetchError.status(404)).kind, .unreadable)
        XCTAssertEqual(Library.failure(FetchError.status(400)).kind, .temporary)
        XCTAssertEqual(Library.failure(FetchError.empty).kind, .temporary)
        XCTAssertEqual(Library.failure(ExtractError.notReady).message, "Spine couldn’t get ready to read this page. Try again.")
        XCTAssertEqual(Library.failure(ExtractError.notReady).kind, .temporary)
    }

    /// The reading notes say why ChatGPT has nothing to read, as the page
    /// does. On a page Spine couldn't reach they said “There’s no article
    /// here for ChatGPT to read yet.” (TroubleJourney d, C919B959).
    func testTheNotesSayWhyThereIsNothingToRead() {
        XCTAssertEqual(NotesSheet.nothingToRead(.temporary), "Spine couldn’t open this page, so there’s nothing for ChatGPT to read.")
        XCTAssertEqual(NotesSheet.nothingToRead(.unreadable), "Spine couldn’t open this page, so there’s nothing for ChatGPT to read.")
        XCTAssertEqual(NotesSheet.nothingToRead(.signIn), "Sign in to this site first, then ChatGPT can read the full article.")
        XCTAssertEqual(NotesSheet.nothingToRead(.noArticle), "There’s no article here for ChatGPT to read.")
        // Before the page has opened, its article may still come.
        XCTAssertEqual(NotesSheet.nothingToRead(nil), "There’s no article here for ChatGPT to read yet.")
    }

    /// Safari sent the page and Spine found no article in it, so the reader
    /// is told that, with Open in Safari first, whatever Spine's own fetch of
    /// the address then meets. A refused fetch said "This site didn’t let
    /// Spine in", and a 404 "This page doesn’t exist any more", about a page
    /// Safari had just shown (app review of 8a985c0). A link shared without
    /// its page still says what the fetch met.
    func testASharedPageWithNoArticleSaysSoWhateverTheFetchMeets() async throws {
        let home = "<html><head><title>Home</title></head><body><nav><a href='/'>Home</a> <a href='/about'>About</a></nav><p>Welcome to the site.</p></body></html>"
        let noArticle = "Spine couldn’t find an article on this page."
        let library = Library.shared
        let fetcher = Fetcher.session
        defer {
            Fetcher.session = fetcher
            library.saveNow()
        }
        // Status 200 comes back as JSON, which isn't a web page.
        let cases: [(status: Int, shared: Bool, kind: ArticleRecord.Failure, message: String)] = [
            (403, true, .noArticle, noArticle), (429, true, .noArticle, noArticle), (503, true, .noArticle, noArticle),
            (404, true, .noArticle, noArticle), (400, true, .noArticle, noArticle), (200, true, .noArticle, noArticle),
            (403, false, .signIn, "This site didn’t let Spine in. Sign in to it in Spine, or share it from Safari."),
            (404, false, .unreadable, "This page doesn’t exist any more."),
        ]
        for (status, shared, kind, message) in cases {
            Fetcher.session = Stub.session([.init(status: status, json: [:])])
            // WebKit won't load port 9, so the renderer fails at once, offline.
            let url = URL(string: "http://127.0.0.1:9/\(shared ? "shared" : "linked")-\(status)")!
            let id = library.add(url: url, page: shared ? home : nil).id
            defer { library.remove(id) }
            let record = try await found(id)
            XCTAssertEqual(Stub.tokens().count, 1, "Spine’s fetch should have reached the stand-in (\(status))")
            XCTAssertEqual(record.state, .failed, "\(status), shared \(shared)")
            XCTAssertEqual(record.failureKind, kind, "\(status), shared \(shared)")
            XCTAssertEqual(record.failure, message, "\(status), shared \(shared)")
        }
    }

    /// Safari sent a page with no article, and the address then answers 404,
    /// 410, 400, JSON, a video or an empty page. Spine stops there with "No
    /// article here". It used to render the address, and kept the site's own
    /// "not found" page as an article (skeptic review of cdfa28a). A refused
    /// fetch still renders, as a browser often gets in.
    func testASharedPageWhoseAddressIsGoneIsntRendered() async throws {
        let home = "<html><head><title>Home</title></head><body><nav><a href='/'>Home</a> <a href='/about'>About</a></nav><p>Welcome to the site.</p></body></html>"
        let library = Library.shared
        let fetcher = Fetcher.session
        defer {
            Fetcher.session = fetcher
            library.saveNow()
        }
        let cases: [(name: String, reply: Stub.Reply, rendered: Bool)] = [
            ("404", .init(status: 404, json: [:]), false),
            ("410", .init(status: 410, json: [:]), false),
            ("400", .init(status: 400, json: [:]), false),
            ("JSON", .init(status: 200, json: [:]), false),
            ("video", .init(status: 200, type: "video/mp4", body: Data([0, 1])), false),
            ("empty", .init(status: 200, type: "text/html", body: Data()), false),
            ("403", .init(status: 403, json: [:]), true),
        ]
        for (name, reply, rendered) in cases {
            Fetcher.session = Stub.session([reply])
            let id = library.add(url: Self.notFound(name), page: home).id
            defer { library.remove(id) }
            let record = try await found(id)
            XCTAssertEqual(Stub.tokens().count, 1, "Spine’s fetch should have reached the stand-in (\(name))")
            if rendered {
                XCTAssertEqual(record.state, .ready, name)
                XCTAssertTrue(record.title.hasPrefix("Oops!"), "\(name): \(record.title)")
            } else {
                XCTAssertEqual(record.state, .failed, "\(name): \(record.title)")
                XCTAssertEqual(record.failureKind, .noArticle, name)
                XCTAssertEqual(record.failure, "Spine couldn’t find an article on this page.", name)
            }
        }
    }

    /// A piece she has, shared again from a page with no article, stays as it
    /// was, with her place, whatever Spine's own fetch then meets. It became
    /// a failed link, and Continue reading dropped it (second app review of
    /// f730103).
    func testAPieceSharedAgainFromAPageWithNoArticleStaysAsItWas() async throws {
        let home = "<html><head><title>Home</title></head><body><nav><a href='/'>Home</a> <a href='/about'>About</a></nav><p>Welcome to the site.</p></body></html>"
        let paragraphs = (1...12).map { i in
            "<p>Story, paragraph \(i): the keeper comes up again here, with names, dates and numbers, so that the piece reads as a piece and each paragraph stays its own, and this one ends with its number, \(i).</p>"
        }
        let article = "<html><head><title>The keeper’s log</title></head><body><main><article><h1>The keeper’s log</h1>\(paragraphs.joined())</article></main></body></html>"
        let library = Library.shared
        let fetcher = Fetcher.session
        defer {
            Fetcher.session = fetcher
            library.saveNow()
        }
        // WebKit won't load port 9, so the renderer fails at once, offline.
        let url = URL(string: "http://127.0.0.1:9/keepers-log-\(UUID().uuidString)")!
        let id = library.add(url: url, page: article).id
        defer { library.remove(id) }
        let first = try await found(id)
        XCTAssertEqual(first.state, .ready, first.failure ?? "")
        library.savePosition(id, n: 6, ratio: 0.5)
        // Refused, so rendered, and gone, so not.
        for status in [403, 404] {
            Fetcher.session = Stub.session([.init(status: status, json: [:])])
            library.add(url: url, page: home)
            let again = try await found(id)
            XCTAssertEqual(Stub.tokens().count, 1, "Spine’s fetch should have reached the stand-in (\(status))")
            XCTAssertEqual(again.state, .ready, "\(status): \(again.failure ?? "")")
            XCTAssertNil(again.failureKind, "\(status)")
            XCTAssertEqual(again.title, first.title, "\(status)")
            XCTAssertEqual(again.words, first.words, "\(status)")
            XCTAssertEqual(library.content(id)?.words, first.words, "\(status)")
            XCTAssertEqual(again.progress, 0.5, accuracy: 0.0001, "\(status)")
            XCTAssertEqual(library.position(id)?["n"] as? Int, 6, "\(status)")
        }

        // Try again with no page from Safari, and the address gone: the fetch
        // throws, and the piece still stays as it was. Asked at the start,
        // only of a ready record, a piece Spine closed on while it looked
        // failed here (app review of the second fixes to f730103).
        try FileManager.default.removeItem(at: AppGroup.library.appendingPathComponent(id, isDirectory: true).appendingPathComponent("page.html"))
        Fetcher.session = Stub.session([.init(status: 404, json: [:])])
        library.find(id)
        let tried = try await found(id)
        XCTAssertEqual(Stub.tokens().count, 1, "Spine’s fetch should have reached the stand-in")
        XCTAssertEqual(tried.state, .ready, tried.failure ?? "")
        XCTAssertEqual(tried.words, first.words)
        XCTAssertEqual(tried.progress, 0.5, accuracy: 0.0001)
        XCTAssertEqual(library.position(id)?["n"] as? Int, 6)
    }

    /// A preview shared again from a page with no article says so, as a link
    /// with no article does, so she can try again: it went back to the
    /// preview and said nothing, and its last note sent her round again (app
    /// review of the second fixes to f730103).
    func testAPreviewSharedAgainFromAPageWithNoArticleSaysSo() async throws {
        let home = "<html><head><title>Home</title></head><body><nav><a href='/'>Home</a> <a href='/about'>About</a></nav><p>Welcome to the site.</p></body></html>"
        let library = Library.shared
        let fetcher = Fetcher.session
        defer {
            Fetcher.session = fetcher
            library.saveNow()
        }
        let paragraphs = (1...5).map { i in
            "<p>Story, paragraph \(i): the keeper comes up again here, with names, dates and numbers, so that the piece reads as a piece and each paragraph stays its own, and this one ends with its number, \(i).</p>"
        }
        let preview = "<html><head><title>The keeper’s log</title></head><body><main><article><h1>The keeper’s log</h1>\(paragraphs.joined())<h2>Subscribe to continue reading</h2><p>Offer: $1 a week for a year.</p></article></main></body></html>"
        let url = URL(string: "http://127.0.0.1:9/keepers-log-\(UUID().uuidString)")!
        let id = library.add(url: url, page: preview).id
        defer { library.remove(id) }
        let first = try await found(id)
        XCTAssertTrue(first.isPreview, first.failure ?? "")
        Fetcher.session = Stub.session([.init(status: 404, json: [:])])
        library.add(url: url, page: home)
        let again = try await found(id)
        XCTAssertEqual(again.state, .failed)
        XCTAssertEqual(again.failureKind, .noArticle)
    }

    /// A site's own "not found" page, rich enough to read as an article, at
    /// an address the renderer loads offline. The tag keeps each one apart.
    private static func notFound(_ tag: String) -> URL {
        let teaser = "A short summary of a popular story on the site, written to tempt a reader into clicking through to the full piece, with enough words in it to look like a paragraph of real writing to a machine that counts words."
        let html = """
            <html><head><title>Oops! We can’t find that page — The Daily Example</title></head><body><main>
            <h1>Oops! We can’t find that page</h1>
            <p>The page you were looking for may have moved, or the link you followed may be broken. Try one of our most popular stories below.</p>
            \((1...6).map { "<h3>Popular story number \($0)</h3><p>\(teaser) Story \($0).</p>" }.joined())
            <!-- \(tag) --></main></body></html>
            """
        return URL(string: "data:text/html;charset=utf-8;base64,\(Data(html.utf8).base64EncodedString())")!
    }

    /// The record once Spine has stopped looking for its article.
    private func found(_ id: String) async throws -> ArticleRecord {
        for _ in 0..<300 {
            if let record = Library.shared.record(id), record.state != .finding { return record }
            try await Task.sleep(for: .milliseconds(100))
        }
        return try XCTUnwrap(Library.shared.record(id))
    }

    /// A PDF is known by its type or its first bytes, and a download stops at
    /// the limit rather than filling memory.
    func testTheFetcherTellsAPDFFromAPageAndStopsAtItsLimit() async throws {
        let fetcher = Fetcher.session
        defer { Fetcher.session = fetcher }
        let url = URL(string: "https://example.com/files/letter.pdf")!
        let pdf = BookImporterTests.letter()
        for type in ["application/pdf", "Application/PDF; charset=binary", "application/octet-stream", "text/html"] {
            Fetcher.session = Stub.session([.init(status: 200, type: type, body: pdf)])
            guard case .pdf(let data, let address, let name) = try await Fetcher.resource(for: url) else {
                XCTFail("\(type) wasn’t taken for a PDF")
                continue
            }
            XCTAssertEqual(data, pdf, type)
            XCTAssertEqual(address, url, type)
            XCTAssertEqual(name.map { ($0 as NSString).deletingPathExtension }, "letter", type)
        }
        Fetcher.session = Stub.session([.init(status: 200, type: "text/html", body: Data("<p>Hello</p>".utf8))])
        let page = try await Fetcher.page(for: url)
        XCTAssertEqual(page.html, "<p>Hello</p>")

        for (type, message) in [("application/pdf", "This PDF is too large to fetch. Save it to Files from Safari, then import it into Spine."), ("application/octet-stream", "This PDF is too large to fetch. Save it to Files from Safari, then import it into Spine."),
                                ("text/html", "This link is too large for Spine.")] {
            let body = type == "text/html" ? Data(repeating: 32, count: pdf.count) : pdf
            Fetcher.session = Stub.session([.init(status: 200, type: type, body: body)])
            do {
                _ = try await Fetcher.resource(for: url, limit: pdf.count - 1)
                XCTFail("\(type) went past the limit")
            } catch FetchError.unsupported(let said) {
                XCTAssertEqual(said, message)
            }
        }
        Fetcher.session = Stub.session([.init(status: 404, type: "application/pdf", body: pdf)])
        do {
            _ = try await Fetcher.resource(for: url)
            XCTFail("A missing PDF was fetched")
        } catch FetchError.status(let code) {
            XCTAssertEqual(code, 404)
        }
    }

    /// A link to any other PDF becomes an article under the same id, with
    /// nothing of a book about it, and syncs as one.
    func testALinkToAPDFBecomesAnArticleUnderTheSameID() async throws {
        let library = Library.shared
        let fetcher = Fetcher.session
        defer {
            Fetcher.session = fetcher
            library.saveNow()
        }
        let viewer = "<html><head></head><body style=\"margin: 0\"><embed name=\"plugin\" src=\"about:blank\" type=\"application/pdf\"></body></html>"
        for page in [nil, viewer] {
            Fetcher.session = Stub.session([.init(status: 200, type: "application/pdf", body: BookImporterTests.letter())])
            let url = URL(string: "https://example.com/\(UUID().uuidString)/letter.pdf")!
            let link = library.add(url: url, title: "letter.pdf", page: page)
            defer { library.remove(link.id) }
            let article = try await found(link.id)
            XCTAssertEqual(article.state, .ready, article.failure ?? "")
            XCTAssertFalse(article.isBook)
            XCTAssertNil(article.kind)
            XCTAssertEqual(article.title, "[NO-ALPHA] Annual Letter")
            XCTAssertEqual(article.site, "example.com")
            XCTAssertEqual(article.addedAt, link.addedAt)
            let content = try XCTUnwrap(library.content(article.id))
            XCTAssertEqual(article.words, content.words)
            XCTAssertEqual(content.string("url"), url.absoluteString)
            let html = try XCTUnwrap(content.json["html"] as? String)
            XCTAssertTrue(html.hasPrefix("<h2>Search</h2><p>We look for people"), html)
            XCTAssertTrue(html.contains("<h2>Select</h2>"), html)
            XCTAssertNil(library.bookManifest(article.id))
            let folder = AppGroup.library.appendingPathComponent(article.id, isDirectory: true)
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("page.html").path))
            let row = try XCTUnwrap(library.syncRows().first { $0["url"] as? String == url.absoluteString })
            XCTAssertNil(row["kind"])
            XCTAssertEqual(row["preview"] as? Bool, false)
            XCTAssertNotNil(library.share(article.id, from: "Ada"), "An article can be shared")
            XCTAssertEqual(library.add(url: url).id, article.id)
            XCTAssertEqual(library.record(article.id)?.state, .ready)
        }
    }

    /// A PDF from Files or the share sheet is an article too. The same file
    /// again is the same piece, with its place, and other text is another.
    func testAPDFFileBecomesAnArticleAndKeepsItsPlace() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        let file = folder.appendingPathComponent("letter.pdf")
        try BookImporterTests.letter().write(to: file)
        let article = try await library.importBook(from: file, autoMap: false)
        XCTAssertFalse(article.isBook)
        XCTAssertEqual(article.state, .ready)
        XCTAssertTrue(article.url.absoluteString.hasPrefix("https://read-with-spine.vercel.app/intake/"))
        XCTAssertEqual(library.content(article.id)?.string("url"), article.url.absoluteString)
        library.savePosition(article.id, n: 2, ratio: 0.4)

        let inbox = try Inbox.putBook(fileURL: file)
        defer { Inbox.removeBook(inbox) }
        let opened = await library.openLinkedBook(inboxID: inbox.id)
        XCTAssertEqual(opened, article.id)
        XCTAssertFalse(Inbox.waitingBooks().contains { $0.id == inbox.id })
        XCTAssertEqual(library.record(article.id)?.progress, 0.4)
        XCTAssertEqual(library.articles.filter { $0.title == article.title }.count, 1)

        try BookImporterTests.letter(pages: 3).write(to: file)
        let other = try await library.importBook(from: file, autoMap: false)
        XCTAssertFalse(other.isBook)
        XCTAssertNotEqual(other.id, article.id)
        try BookImporterTests.letter(pages: 50).write(to: file)
        let book = try await library.importBook(from: file, autoMap: false)
        XCTAssertTrue(book.isBook)
    }

    /// The same PDF can already be here as an article, under its address as
    /// other devices write it. The link then leads to it.
    func testALinkToAPDFThatSyncedAsAnArticleLeadsToIt() async throws {
        let library = Library.shared
        let fetcher = Fetcher.session
        defer {
            Fetcher.session = fetcher
            library.saveNow()
        }
        let url = URL(string: "https://example.com/\(UUID().uuidString)/letter.pdf?download")!
        let address = Canonical.syncURL(url)
        let content: [String: Any] = ["html": "<p>Synced.</p>", "words": 1, "meta": ["url": address.absoluteString, "title": "Synced letter"]]
        let synced = library.addCaptured(url: address, html: "", content: ArticleContent(json: content))
        defer { library.remove(synced.id) }
        Fetcher.session = Stub.session([.init(status: 200, type: "application/pdf", body: BookImporterTests.letter())])
        let link = library.add(url: url)
        XCTAssertNotEqual(link.id, synced.id)
        for _ in 0..<300 where library.record(link.id) != nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNil(library.record(link.id))
        XCTAssertEqual(library.home(link.id), synced.id)
        XCTAssertEqual(library.record(synced.id)?.title, "Synced letter")
    }

    /// A link to a very long PDF becomes a book in its place: the reader open on the
    /// link has the same id to read. Its manifest gives the address the sync
    /// index uses, even where the link was written another way.
    func testALinkToALongPDFBecomesABookUnderTheSameID() async throws {
        let library = Library.shared
        let fetcher = Fetcher.session
        defer {
            Fetcher.session = fetcher
            library.saveNow()
        }
        let viewer = "<html><head></head><body style=\"margin: 0\"><embed name=\"plugin\" src=\"about:blank\" type=\"application/pdf\"></body></html>"
        for page in [nil, viewer] {
            Fetcher.session = Stub.session([.init(status: 200, type: "application/pdf", body: try BookImporterTests.letter(pages: 50))])
            let url = URL(string: "https://example.com/\(UUID().uuidString)/letter.pdf?download&utm_source=x")!
            let link = library.add(url: url, title: "letter.pdf", page: page)
            defer { library.remove(link.id) }
            XCTAssertEqual(link.state, .finding)
            XCTAssertFalse(link.isBook)
            let book = try await found(link.id)
            XCTAssertEqual(book.state, .ready, book.failure ?? "")
            XCTAssertTrue(book.isBook)
            XCTAssertEqual(book.id, link.id)
            XCTAssertEqual(book.title, "[NO-ALPHA] Annual Letter")
            XCTAssertEqual(book.sourceFormat, "pdf")
            XCTAssertEqual(book.addedAt, link.addedAt)
            XCTAssertEqual(library.articles.filter { $0.title == book.title }.count, 1, "No placeholder is left behind")
            let manifest = try XCTUnwrap(library.bookManifest(book.id))
            XCTAssertEqual(manifest.meta.url, Canonical.syncURL(url).absoluteString)
            XCTAssertTrue(manifest.meta.url.hasSuffix("/letter.pdf?download="))
            XCTAssertEqual(manifest.chapters.prefix(2).map(\.title), ["Search", "Select"])
            let chapter = try XCTUnwrap(library.bookChapter(book.id, chapterId: manifest.chapters[0].id))
            XCTAssertEqual(chapter.bookUrl, manifest.meta.url)
            XCTAssertNotNil(library.bookCoverImageData(book.id))
            let folder = AppGroup.library.appendingPathComponent(book.id, isDirectory: true)
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("page.html").path))
            // Added again, it is the book already here.
            XCTAssertEqual(library.add(url: url).id, book.id)
            XCTAssertEqual(library.record(book.id)?.state, .ready)
        }
    }

    /// A PDF Spine can't read says why and offers Safari, and one the site
    /// keeps back doesn't offer a sign-in that can't help.
    func testAPDFSpineCantReadSaysWhy() async throws {
        let library = Library.shared
        let fetcher = Fetcher.session
        defer {
            Fetcher.session = fetcher
            library.saveNow()
        }
        for (reply, words) in [
            (Stub.Reply(status: 200, type: "application/pdf", body: Data("%PDF-1.4".utf8)), "may be damaged"),
            (Stub.Reply(status: 403, json: [:]), "save it to Files"),
        ] {
            Fetcher.session = Stub.session([reply])
            let id = library.add(url: URL(string: "http://127.0.0.1:9/\(UUID().uuidString).pdf")!).id
            defer { library.remove(id) }
            let record = try await found(id)
            XCTAssertEqual(record.state, .failed)
            XCTAssertEqual(record.failureKind, .unreadable)
            XCTAssertTrue(record.failure?.contains(words) == true, record.failure ?? "")
        }
    }

    /// Spine asks for http addresses over https. A PDF whose site has none can
    /// still be opened in Safari, so it says that rather than to try again.
    func testAPDFOnASiteWithoutHTTPSOffersSafari() async throws {
        let library = Library.shared
        let fetcher = Fetcher.session
        defer {
            Fetcher.session = fetcher
            library.saveNow()
        }
        for (address, code, kind) in [
            ("http://example.com/a.pdf", URLError.Code.secureConnectionFailed, ArticleRecord.Failure.unreadable),
            ("http://example.com/b.PDF", .cannotConnectToHost, .unreadable),
            ("http://example.com/c.pdf", .notConnectedToInternet, .temporary),
            ("https://example.com/d.pdf", .cannotConnectToHost, .temporary),
        ] {
            Fetcher.session = Unreachable.session(code)
            let id = library.add(url: URL(string: address)!).id
            defer { library.remove(id) }
            let record = try await found(id)
            XCTAssertEqual(record.state, .failed, address)
            XCTAssertEqual(record.failureKind, kind, address)
            XCTAssertEqual(record.failure == "This PDF’s site has no secure connection. Open it in Safari, save it to Files, then import it into Spine.",
                           kind == .unreadable, record.failure ?? "")
        }
    }

    /// The same book can sync here while its link's PDF is being read. The link
    /// then leads to it, and doesn't stay behind looking for it.
    func testABookThatSyncsWhileItsPDFIsReadTakesTheLinksPlace() async throws {
        let library = Library.shared
        let fetcher = Fetcher.session
        defer {
            Fetcher.session = fetcher
            library.saveNow()
        }
        // Long enough to still be being read when the book arrives.
        let long = try XCTUnwrap(PDFDocument(data: BookImporterTests.letter()))
        for i in 0..<400 { long.insert(try XCTUnwrap(long.page(at: i % 2)?.copy() as? PDFPage), at: long.pageCount) }
        let data = try XCTUnwrap(long.dataRepresentation())
        let url = URL(string: "https://example.com/\(UUID().uuidString)/letter.pdf?download")!
        let synced = try BookImporter.importPDF(data: BookImporterTests.letter(), sourceURL: url, fallback: "letter")
        Fetcher.session = Stub.session([.init(status: 200, type: "application/pdf", body: data)])
        let link = library.add(url: url)
        while Stub.requests().isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(library.record(link.id)?.state, .finding, "The PDF was read before the book could arrive")
        let book = try library.importBook(synced, conflictPolicy: .ask)
        defer { library.remove(book.id) }
        XCTAssertNotEqual(book.id, link.id)
        for _ in 0..<300 where library.record(link.id)?.state == .finding { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNil(library.record(link.id), library.record(link.id)?.failure ?? "")
        XCTAssertEqual(library.home(link.id), book.id)
    }

    /// An article keeps its chat, as a book does, and gives its marks in the
    /// order they come in it.
    func testAnArticleKeepsItsChatAndGivesItsMarksInOrder() throws {
        let library = Library.shared
        let id = try XCTUnwrap(library.addSample()).id
        let marks = library.highlights(id), chat = library.bookChat(id)
        defer {
            try? library.saveHighlights(id, marks)
            library.saveBookChat(id, chat)
        }
        let thread = BookChatThread(messages: [BookChatMessage(role: .user, text: "What is this about?")])
        library.saveBookChat(id, thread)
        XCTAssertEqual(library.bookChat(id).messages.map(\.text), ["What is this about?"])
        library.saveBookChat("nothing-here", thread)
        XCTAssertTrue(library.bookChat("nothing-here").messages.isEmpty)

        try library.saveHighlights(id, [
            ["id": "c", "color": "blue", "quote": "Third", "at": 1.0, "parts": [["n": 9]]],
            ["id": "b", "quote": "Second", "note": "Why?", "at": 5.0, "parts": [["n": 2]]],
            ["id": "gone", "quote": "Removed", "removed": true, "at": 1.0, "parts": [["n": 1]]],
            ["id": "a", "quote": "First", "at": 3.0, "parts": [["n": 2]]],
        ])
        let found = library.articleHighlights(id)
        XCTAssertEqual(found.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(found.map(\.sentenceN), [2, 2, 9])
        XCTAssertEqual(found.map(\.color), ["yellow", "yellow", "blue"])
        XCTAssertEqual(found[1].note, "Why?")
        XCTAssertTrue(found.allSatisfy { $0.chapter.isEmpty })
    }

    /// WebKit won't connect to port 9 and shows an empty page instead of
    /// failing. The renderer took that page for the site's, so 127.0.0.1:9
    /// said "No article here" (TroubleJourney d, fix-library run 1).
    func testTheRendererFailsWhenWebKitWontLoadThePage() async throws {
        do {
            let html = try await Renderer.shared.render(URL(string: "http://127.0.0.1:9/nothing")!)
            XCTFail("Rendered a page nothing answered: \(html.prefix(80))")
        } catch {
            XCTAssertTrue(error is URLError, "\(error)")
        }
        // A page that does load still renders.
        let html = try await Renderer.shared.render(URL(string: "data:text/html,Hello%20from%20the%20page")!)
        XCTAssertTrue(html.contains("Hello from the page"), html)
    }

    /// A link Spine couldn't open isn't a piece to read. Cleo's library said
    /// "6 pieces to read" with 3 of them failed (TroubleJourney d, run 3).
    func testLinksThatFailedArentPiecesToRead() {
        func record(_ name: String, _ state: ArticleRecord.State) -> ArticleRecord {
            var record = ArticleRecord.placeholder(for: URL(string: "https://\(name).example/")!, title: name)
            record.state = state
            return record
        }
        let reading = [record("127", .failed), record("youtube", .ready), record("arxiv", .failed),
                       record("paulgraham", .failed), record("example", .ready), record("self-reliance", .ready)]
        XCTAssertEqual(LibraryView.summary(reading), "3 pieces to read")
        XCTAssertEqual(LibraryView.summary(reading + [record("new", .finding)]), "4 pieces to read")
        XCTAssertEqual(LibraryView.summary(reading.filter { $0.state == .failed }), "Nothing to read yet.")
        XCTAssertEqual(LibraryView.summary([]), "All read. Share an article to Spine to add it.")
    }

    /// A row names the site once. A link Spine couldn't open has the site for
    /// its title, and the row named it above the title too: “127.0.0.1” twice,
    /// or “ARXIV.ORG” over “arxiv.org”, and VoiceOver read both (TroubleJourney
    /// run 1, E78612E5).
    func testARowNamesTheSiteOnce() {
        func record(_ address: String, _ title: String?, _ state: ArticleRecord.State) -> ArticleRecord {
            var record = ArticleRecord.placeholder(for: URL(string: address)!, title: title)
            record.state = state
            return record
        }
        XCTAssertFalse(ArticleRow.namesSite(record("http://127.0.0.1:9/essay", nil, .failed)))
        XCTAssertFalse(ArticleRow.namesSite(record("https://arxiv.org/pdf/2401.00001", nil, .failed)))
        XCTAssertFalse(ArticleRow.namesSite(record("https://www.example.com/essay", nil, .finding)))
        // A title of its own keeps the site above it.
        XCTAssertTrue(ArticleRow.namesSite(record("https://arxiv.org/pdf/2401.00001", "Attention Is All You Need", .failed)))
        // A piece ready to read keeps the site and its New dot.
        XCTAssertTrue(ArticleRow.namesSite(record("https://www.example.com/essay", nil, .ready)))
    }

    /// The extractor flags a preview with meta.preview (src/content/extract.js).
    /// The record keeps the flag, and reading to the end of a preview doesn't
    /// mark it Finished: Stratechery's 603 words were 1 sentence of 2,425
    /// (LibraryJourney, run 2). A whole piece still finishes.
    func testAPreviewIsNeverMarkedFinished() throws {
        let url = URL(string: "https://stratechery.com/2026/aws-reinvent-structural-security-containing-agents/")!
        var preview = ArticleRecord.placeholder(for: url, title: nil)
        preview.fill(from: try content(#"{"html":"<p>One sentence.</p>","words":603,"meta":{"title":"AWS re:Invent, Structural Security, Ergo","siteName":"Stratechery","preview":true}}"#))
        XCTAssertTrue(preview.isPreview)
        XCTAssertEqual(preview.state, .ready)
        XCTAssertEqual(preview.title, "AWS re:Invent, Structural Security, Ergo")
        preview.read(to: 1)
        XCTAssertEqual(preview.progress, 1)
        XCTAssertNil(preview.finishedAt, "A preview read to the end isn't finished")
        XCTAssertFalse(preview.isFinished)

        // The flag outlives Spine opening again.
        let reopened = try XCTUnwrap(Library.decodeIndex(Library.encodeIndex([preview])).first)
        XCTAssertTrue(reopened.isPreview)

        // The whole piece, shared from Safari signed in, replaces the preview.
        var whole = reopened
        whole.fill(from: try content(#"{"html":"<p>All of it.</p>","words":2425,"meta":{"title":"AWS re:Invent, Structural Security, Ergo"}}"#))
        XCTAssertFalse(whole.isPreview)
        whole.read(to: 1)
        XCTAssertNotNil(whole.finishedAt)
    }

    /// A preview read as far as Spine has it isn't a piece to read any more,
    /// though it isn't finished. The library counted three such previews in
    /// “6 pieces to read” (LibraryJourney run 1, F1482D78).
    func testAPreviewReadAsFarAsItGoesIsntAPieceToRead() throws {
        var preview = ArticleRecord.placeholder(for: URL(string: "https://www.lemonde.fr/economie/article/data-centers")!, title: nil)
        preview.fill(from: try content(#"{"html":"<p>Le début.</p>","words":238,"meta":{"title":"Data centers","preview":true}}"#))
        var whole = ArticleRecord.placeholder(for: URL(string: "https://example.com/essay")!, title: "An essay")
        whole.state = .ready
        preview.read(to: 0.5)
        XCTAssertFalse(preview.previewRead)
        XCTAssertEqual(LibraryView.summary([preview, whole]), "2 pieces to read · 1 under way")
        preview.read(to: 1)
        XCTAssertTrue(preview.previewRead)
        XCTAssertFalse(preview.isFinished)
        XCTAssertEqual(LibraryView.summary([preview, whole]), "1 piece to read")
        // A whole piece read to the end is finished, not a preview read.
        whole.read(to: 1)
        XCTAssertFalse(whole.previewRead)
        XCTAssertTrue(whole.isFinished)
    }

    /// A piece is under way as far down as Continue reading brings her back:
    /// to the end, where reading finishes it. Left at 98%, as Outline's last
    /// chapter can be, the library called it not begun, with no Continue
    /// reading card, though the reader opened it where she left it (review
    /// of 79c7d24). A preview is read as far as it goes where the reader
    /// says End of preview.
    func testAPieceLeftOnItsLastScreenIsStillUnderWay() throws {
        var record = ArticleRecord.placeholder(for: URL(string: "https://example.com/essay")!, title: "An essay")
        record.words = 2380
        record.state = .ready
        record.read(to: 0.98)
        XCTAssertTrue(record.inProgress)
        XCTAssertFalse(record.isFinished)
        XCTAssertEqual(record.readingTime, "1 min left")
        XCTAssertEqual(LibraryView.summary([record]), "1 piece to read · 1 under way")
        record.read(to: 0.99)
        XCTAssertTrue(record.isFinished)
        XCTAssertFalse(record.inProgress)

        var preview = ArticleRecord.placeholder(for: URL(string: "https://www.lemonde.fr/economie/article/data-centers")!, title: nil)
        preview.fill(from: try content(#"{"html":"<p>Le début.</p>","words":238,"meta":{"title":"Data centers","preview":true}}"#))
        preview.read(to: 0.98)
        XCTAssertTrue(preview.inProgress)
        XCTAssertFalse(preview.previewRead)
        XCTAssertEqual(LibraryView.summary([preview]), "1 piece to read · 1 under way")
        preview.read(to: 0.99)
        XCTAssertFalse(preview.inProgress)
        XCTAssertTrue(preview.previewRead)
        XCTAssertFalse(preview.isFinished)
    }

    /// The whole piece in place of its preview is under way as far down it as
    /// the preview's words go, where the reader puts her back. It kept the
    /// preview's share: read to 60% of its first 2,671 words, the essay of
    /// 10,032 said “17 min left” of 42 (app review of 4c60ed3). A preview
    /// read as far as it goes gives a whole piece not begun, as the reader
    /// opens it at the top.
    func testTheWholePieceStartsWhereItsPreviewLeftOff() throws {
        let start = try content(#"{"html":"<p>The start.</p>","words":2671,"meta":{"title":"An essay","preview":true}}"#)
        let all = try content(#"{"html":"<p>All of it.</p>","words":10032,"meta":{"title":"An essay"}}"#)
        var preview = ArticleRecord.placeholder(for: URL(string: "https://example.com/essay")!, title: nil)
        preview.fill(from: start)

        preview.read(to: 0.6)
        var whole = preview
        whole.fill(from: all)
        XCTAssertFalse(whole.isPreview)
        XCTAssertEqual(whole.progress, 0.6 * 2671 / 10032, accuracy: 0.0001)
        XCTAssertEqual(whole.readingTime, "35 min left")

        // On its last screen, the preview is under way, and so is the whole piece.
        preview.read(to: 0.98)
        whole = preview
        whole.fill(from: all)
        XCTAssertEqual(whole.progress, 0.98 * 2671 / 10032, accuracy: 0.0001)
        XCTAssertEqual(whole.readingTime, "31 min left")

        preview.read(to: 1)
        whole = preview
        whole.fill(from: all)
        XCTAssertEqual(whole.progress, 0)
        XCTAssertEqual(whole.readingTime, "42 min")

        // The preview found again keeps its place.
        preview.read(to: 0.6)
        preview.fill(from: start)
        XCTAssertEqual(preview.progress, 0.6)
    }

    /// Marked not finished, a piece keeps its place short of the end, where
    /// the reader opens it, and starts again past it, as the reader opens it
    /// at the top. At 97% to 98.5% it said not begun, and the reader opened
    /// it on its last screen (app review of 4c60ed3).
    func testNotFinishedKeepsThePlaceTheReaderOpensAt() {
        var record = ArticleRecord.placeholder(for: URL(string: "https://example.com/essay")!, title: "An essay")
        record.words = 2380
        record.state = .ready
        record.read(to: 0.98)
        record.finish(true)
        XCTAssertTrue(record.isFinished)
        record.finish(false)
        XCTAssertFalse(record.isFinished)
        XCTAssertEqual(record.progress, 0.98)
        XCTAssertEqual(record.readingTime, "1 min left")

        record.read(to: 0.99)
        XCTAssertTrue(record.isFinished)
        record.finish(false)
        XCTAssertEqual(record.progress, 0)
        XCTAssertEqual(record.readingTime, "10 min")
    }

    func testSyncImportsTheSavedCopyAndProtectsEditsDuringDownload() throws {
        let library = Library.shared
        let url = try XCTUnwrap(URL(string: "https://example.com/\(UUID().uuidString)"))
        let id = ArticleRecord.id(for: url)
        defer { library.remove(id) }
        let at = 1_780_000_000_000.0
        let item: [String: Any] = ["position": ["ratio": 0.42, "n": 7, "at": at], "added": at - 100,
                                   "body": "abc", "preview": false, "marks": [:]]
        var change: [String: Any] = [
            "item": item, "localURL": url.absoluteString, "expected": NSNull(),
            "snapshot": ["meta": ["url": url.absoluteString, "title": "The lamp"], "blocks": ["<p>One.</p>"], "words": 1],
            "highlights": [["color": "mint", "id": "a"]]
        ]
        XCTAssertTrue(try library.applySync(change))
        XCTAssertEqual(library.record(id)?.title, "The lamp")
        XCTAssertEqual(library.content(id)?.words, 1)
        XCTAssertEqual(library.highlights(id).first?["color"] as? String, "mint")
        XCTAssertEqual(library.position(id)?["n"] as? Int, 7)
        let row = try XCTUnwrap(library.syncRows().first { $0["url"] as? String == url.absoluteString })
        XCTAssertEqual((row["position"] as? [String: Any])?["at"] as? Double, at)
        change["expected"] = row["revision"]
        library.savePosition(id, n: 10, ratio: 0.6)
        XCTAssertFalse(try library.applySync(change))
        XCTAssertEqual(library.position(id)?["n"] as? Int, 10)
    }

    func testSyncReplacesTheBodyAndClearsAPlaceAfterReAdding() throws {
        let library = Library.shared
        let url = try XCTUnwrap(URL(string: "https://example.com/\(UUID().uuidString)"))
        let id = ArticleRecord.id(for: url)
        defer { library.remove(id) }
        let at = 1_780_000_000_000.0
        let place = ["ratio": 0.42, "at": at]
        func apply(_ title: String, added: Double, position: Any) throws {
            let row = library.syncRows().first { $0["url"] as? String == url.absoluteString }
            let meta: [String: Any] = ["url": url.absoluteString, "title": title, "siteName": "Test",
                                       "byline": "Ada", "published": "December 18, 2026", "preview": false]
            let item: [String: Any] = ["added": added, "position": position, "marks": [:], "preview": false,
                                       "body": UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()]
            XCTAssertTrue(try library.applySync([
                "item": item, "localURL": url.absoluteString, "expected": row?["revision"] ?? NSNull(),
                "snapshot": ["meta": meta, "blocks": ["<h2>Section</h2>", "<p>\(title)</p>"], "words": 1],
                "highlights": []
            ]))
        }
        try apply("Original", added: at, position: place)
        try apply("Updated", added: at, position: place)
        XCTAssertEqual(library.content(id)?.json["html"] as? String, "<h2>Section</h2><p>Updated</p>")
        XCTAssertEqual(library.record(id)?.byline, "Ada")
        XCTAssertEqual(library.record(id)?.progress, 0.42)
        try apply("Fresh", added: at + 2, position: NSNull())
        XCTAssertNil(library.position(id))
        XCTAssertEqual(library.record(id)?.progress, 0)
        XCTAssertNil(library.record(id)?.finishedAt)
    }

    func testHighlightsStayWithTheirArticleAndCanBeCleared() throws {
        let id = "highlights-\(UUID().uuidString)"
        let library = Library.shared
        defer { try? FileManager.default.removeItem(at: AppGroup.library.appendingPathComponent(id, isDirectory: true)) }
        let items: [[String: Any]] = [["color": "mint", "parts": [["n": 1, "frag": 0, "start": 2, "end": 9, "hash": "abc"]]]]
        try library.saveHighlights(id, items)
        library.savePosition(id, n: 3, letter: nil, ratio: 0.2)
        XCTAssertEqual(library.highlights(id) as NSArray, items as NSArray)
        XCTAssertTrue(library.highlights(id + "-other").isEmpty)
        try library.saveHighlights(id, [])
        XCTAssertTrue(library.highlights(id).isEmpty)
        XCTAssertEqual(library.position(id)?["n"] as? Int, 3)
    }

    /// The place inside a long sentence is kept with it: coming back to the
    /// sentence alone put its first line at the top, screens above where she
    /// left at large sizes (reader review of 5e31af1). A place at the start
    /// of a sentence keeps no letter.
    func testThePlaceInsideASentenceIsKept() {
        let id = "place-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(at: AppGroup.library.appendingPathComponent(id, isDirectory: true)) }
        Library.shared.savePosition(id, n: 311, letter: 1460, ratio: 0.42)
        XCTAssertEqual(Library.shared.position(id)?["n"] as? Int, 311)
        XCTAssertEqual(Library.shared.position(id)?["letter"] as? Int, 1460)
        Library.shared.savePosition(id, n: 312, letter: nil, ratio: 0.43)
        XCTAssertEqual(Library.shared.position(id)?["n"] as? Int, 312)
        XCTAssertNil(Library.shared.position(id)?["letter"])
    }

    /// The whole piece shared again in place of its preview opens where the
    /// library says she is: the reader's saved share moves with the record's,
    /// her sentence kept. Kept as it was, a place with no sentence opened the
    /// whole piece thousands of words on, and a place a screen into the
    /// preview said not begun while the reader picked it up (app review of
    /// 4c6cf85). A preview read past its end leaves no place. A reader still
    /// showing the preview saves its place as far down the whole piece as the
    /// preview goes, and past the preview's end, or Up next under it, leaves
    /// the whole piece not begun, as when the reader was closed. A preview
    /// shared again leaves the whole piece and her place as they are: it took
    /// the whole piece's place, and the whole piece shared once more moved
    /// her place and the library's share a second time. A place past the end
    /// that Not finished left behind goes (app review of f730103). So does
    /// one past the end of a preview no shorter than the whole piece (second
    /// app review of f730103).
    func testTheWholePieceKeepsTheReadersPlaceInStep() async throws {
        let library = Library.shared
        defer { library.saveNow() }
        let topics = ["harbour", "keeper", "lantern", "archive", "storm", "ledger", "coast", "signal", "tide", "beacon"]
        func page(_ count: Int, stop: Bool) -> String {
            let paragraphs = (1...count).map { i in
                "<p>Story, paragraph \(i): the \(topics[i % topics.count]) comes up again here, with names, dates and numbers, so that the piece reads as a piece and each paragraph stays its own, and this one ends with its number, \(i).</p>"
            }
            let end = stop ? "<h2>Subscribe to continue reading</h2><p>Offer: $1 a week for a year.</p>" : ""
            return "<html><head><title>The keeper’s log</title></head><body><main><article><h1>The keeper’s log</h1>\(paragraphs.joined())\(end)</article></main></body></html>"
        }
        for (place, n) in [(0.6, 12 as Int?), (0.6, nil), (0.99, 14)] {
            let url = URL(string: "https://city.example/2026/12/keepers-log-\(UUID().uuidString)")!
            let id = library.add(url: url, page: page(5, stop: true)).id
            defer { library.remove(id) }
            let preview = try await found(id)
            XCTAssertEqual(preview.state, .ready, preview.failure ?? "")
            XCTAssertTrue(preview.isPreview)
            library.savePosition(id, n: n, letter: n.map { _ in 40 }, ratio: place, preview: preview.words)
            library.add(url: url, page: page(20, stop: false))
            let whole = try await found(id)
            XCTAssertFalse(whole.isPreview)
            let share = Double(try XCTUnwrap(preview.words)) / Double(try XCTUnwrap(whole.words))
            XCTAssertLessThan(share, 0.5)
            if place > ArticleRecord.end {
                XCTAssertEqual(whole.progress, 0)
                XCTAssertNil(library.position(id))
                continue
            }
            XCTAssertEqual(whole.progress, place * share, accuracy: 0.0001)
            var position = try XCTUnwrap(library.position(id))
            XCTAssertEqual((position["ratio"] as? NSNumber)?.doubleValue ?? -1, place * share, accuracy: 0.0001)
            XCTAssertEqual(position["n"] as? Int, n)
            XCTAssertEqual(position["letter"] as? Int, n.map { _ in 40 })

            // Shared again as a preview, signed out, then whole: the whole
            // piece stays, and so do her place and the library's share.
            for shared in [page(5, stop: true), page(20, stop: false)] {
                library.add(url: url, page: shared)
                let again = try await found(id)
                XCTAssertFalse(again.isPreview)
                XCTAssertEqual(again.words, whole.words)
                XCTAssertEqual(again.progress, place * share, accuracy: 0.0001)
                position = try XCTUnwrap(library.position(id))
                XCTAssertEqual((position["ratio"] as? NSNumber)?.doubleValue ?? -1, place * share, accuracy: 0.0001)
                XCTAssertEqual(position["n"] as? Int, n)
            }

            // A reader still showing the preview: short of its end, then on its
            // last screen, then Up next.
            library.savePosition(id, n: 3, ratio: 0.6, preview: preview.words)
            XCTAssertEqual(library.record(id)?.progress ?? -1, 0.6 * share, accuracy: 0.0001)
            XCTAssertTrue(library.record(id)?.inProgress ?? false)
            library.savePosition(id, n: 14, ratio: 0.99, preview: preview.words)
            XCTAssertEqual(library.record(id)?.progress, 0)
            XCTAssertNil(library.position(id))
            library.savePosition(id, n: nil, ratio: 1, preview: preview.words)
            XCTAssertEqual(library.record(id)?.progress, 0)
            XCTAssertNil(library.position(id))
            XCTAssertFalse(library.record(id)?.isFinished ?? true)
            XCTAssertFalse(library.record(id)?.inProgress ?? true)
        }

        // A preview read to its end, marked Finished and then Not finished:
        // the whole piece starts at the top, as the library says.
        let url = URL(string: "https://city.example/2026/12/keepers-log-\(UUID().uuidString)")!
        let id = library.add(url: url, page: page(5, stop: true)).id
        defer { library.remove(id) }
        let preview = try await found(id)
        XCTAssertTrue(preview.isPreview)
        library.savePosition(id, n: 5, ratio: 1, preview: preview.words)
        library.setFinished(id, true)
        library.setFinished(id, false)
        XCTAssertEqual(library.record(id)?.progress, 0)
        library.add(url: url, page: page(20, stop: false))
        let whole = try await found(id)
        XCTAssertFalse(whole.isPreview)
        XCTAssertEqual(whole.progress, 0)
        XCTAssertNil(library.position(id))

        // A reader still showing a preview no shorter than the whole piece,
        // as one extracted short can be: short of its end, the place stays
        // as it is, and past it, or on Up next, the whole piece stays not
        // begun. It finished unread (second app review of f730103).
        let longer = try XCTUnwrap(whole.words) + 100
        library.savePosition(id, n: 3, ratio: 0.6, preview: longer)
        XCTAssertEqual(library.record(id)?.progress ?? -1, 0.6, accuracy: 0.0001)
        for ratio in [0.99, 1] {
            library.savePosition(id, n: ratio < 1 ? 14 : nil, ratio: ratio, preview: longer)
            XCTAssertEqual(library.record(id)?.progress, 0, "\(ratio)")
            XCTAssertNil(library.position(id), "\(ratio)")
            XCTAssertFalse(library.record(id)?.isFinished ?? true, "\(ratio)")
        }
    }

    /// Once only previews read as far as they go are left, the library says
    /// everything has been read. It said “Nothing to read yet.”, as if
    /// something were on its way (skeptic review of 3bcb500). It says as far
    /// as the previews go, as they still stand under To read: “All read”
    /// alone sat over a list of two (LibraryJourney). One preview is “the
    /// preview” (code review of 326e204).
    func testAListOfPreviewsReadToTheirEndIsAllRead() throws {
        let one = "All read, as far as the preview goes. Share an article to Spine to add it."
        let several = "All read, as far as the previews go. Share an article to Spine to add it."
        var preview = ArticleRecord.placeholder(for: URL(string: "https://www.lemonde.fr/economie/article/data-centers")!, title: nil)
        preview.fill(from: try content(#"{"html":"<p>Le début.</p>","words":238,"meta":{"title":"Data centers","preview":true}}"#))
        preview.read(to: 1)
        XCTAssertEqual(LibraryView.summary([preview]), one)
        var another = ArticleRecord.placeholder(for: URL(string: "https://www.noahpinion.blog/p/a-paid-post")!, title: nil)
        another.fill(from: try content(#"{"html":"<p>The start.</p>","words":476,"meta":{"title":"A paid post","preview":true}}"#))
        another.read(to: 1)
        XCTAssertEqual(LibraryView.summary([preview, another]), several)
        // The links Spine couldn't open aren't pieces to read.
        var failed = ArticleRecord.placeholder(for: URL(string: "http://127.0.0.1:9/essay")!, title: nil)
        failed.state = .failed
        XCTAssertEqual(LibraryView.summary([preview, failed]), one)
        // With nothing read, those alone are nothing to read yet.
        XCTAssertEqual(LibraryView.summary([failed]), "Nothing to read yet.")
        XCTAssertEqual(LibraryView.summary([]), "All read. Share an article to Spine to add it.")
        // A read preview Spine is finding again, or couldn't find again, isn't
        // one Spine has: it counts as neither.
        var finding = preview
        finding.state = .finding
        XCTAssertEqual(LibraryView.summary([finding]), "Nothing to read yet.")
        XCTAssertEqual(LibraryView.summary([finding, another]), one)
        var lost = preview
        lost.state = .failed
        XCTAssertEqual(LibraryView.summary([lost]), "Nothing to read yet.")
    }

    /// To read keeps previews read as far as they go below the pieces still
    /// to read. Reading one to its end put it at the top, above them
    /// (LibraryJourney, final round).
    func testReadPreviewsComeAfterThePiecesStillToRead() throws {
        let start = Date(timeIntervalSinceReferenceDate: 818_396_517.25)
        var older = ArticleRecord.placeholder(for: URL(string: "https://example.com/older")!, title: "Older")
        older.state = .ready
        older.addedAt = start
        var newer = ArticleRecord.placeholder(for: URL(string: "https://example.com/newer")!, title: "Newer")
        newer.state = .ready
        newer.addedAt = start.addingTimeInterval(60)
        var preview = ArticleRecord.placeholder(for: URL(string: "https://www.lemonde.fr/economie/article/data-centers")!, title: nil)
        preview.fill(from: try content(#"{"html":"<p>Le début.</p>","words":238,"meta":{"title":"Data centers","preview":true}}"#))
        preview.addedAt = start.addingTimeInterval(30)
        // Opened last: the newest activity of all.
        preview.openedAt = start.addingTimeInterval(120)
        preview.read(to: 0.5)
        let order = { Library.unreadFirst(Library.newestFirst([older, preview, newer])).map(\.url.absoluteString) }
        // Under way, it stays where its activity puts it.
        XCTAssertEqual(order(), [preview, newer, older].map(\.url.absoluteString))
        preview.read(to: 1)
        XCTAssertEqual(order(), [newer, older, preview].map(\.url.absoluteString))
        // Shared again from Safari, as the end of the preview asks: back at
        // the top while Spine finds it, as Library.add() and find() leave it,
        // and after, still a preview, until she opens it (app review of 90336c1).
        preview.addedAt = start.addingTimeInterval(180)
        preview.state = .finding
        XCTAssertEqual(order(), [preview, newer, older].map(\.url.absoluteString))
        preview.state = .ready
        XCTAssertEqual(order(), [preview, newer, older].map(\.url.absoluteString))
        preview.openedAt = start.addingTimeInterval(240)
        XCTAssertEqual(order(), [newer, older, preview].map(\.url.absoluteString))
    }

    /// A finished row has no bar. A preview read to its end and then marked
    /// finished showed “Finished” over a full bar (skeptic review of 3bcb500).
    func testAFinishedRowHasNoBar() throws {
        var preview = ArticleRecord.placeholder(for: URL(string: "https://www.lemonde.fr/economie/article/data-centers")!, title: nil)
        preview.fill(from: try content(#"{"html":"<p>Le début.</p>","words":238,"meta":{"title":"Data centers","preview":true}}"#))
        preview.read(to: 0.5)
        XCTAssertTrue(ArticleRow.showsBar(preview), "A preview under way has no bar")
        preview.read(to: 1)
        XCTAssertTrue(ArticleRow.showsBar(preview), "A preview read as far as it goes has no bar")
        // As the row's swipe and long press do, through Library.setFinished.
        preview.finishedAt = Date()
        XCTAssertFalse(ArticleRow.showsBar(preview), "A preview marked finished has a bar")

        var whole = ArticleRecord.placeholder(for: URL(string: "https://example.com/essay")!, title: "An essay")
        whole.state = .ready
        XCTAssertFalse(ArticleRow.showsBar(whole), "A piece never opened has a bar")
        whole.read(to: 0.5)
        XCTAssertTrue(ArticleRow.showsBar(whole), "A piece under way has no bar")
        whole.read(to: 1)
        XCTAssertFalse(ArticleRow.showsBar(whole), "A finished piece has a bar")
    }

    /// At the end of a preview the top bar says so, not “0 min left”
    /// (LibraryJourney run 1, 97B982D3, 9EDC3EC0, D89C17FB).
    func testTheTopBarSaysWhereAPreviewEnds() {
        let end = Meter(fraction: 1, left: 0, finished: false)
        XCTAssertEqual(ReaderView.timeLeft(end, preview: true).shown, "End of preview")
        XCTAssertEqual(ReaderView.timeLeft(end, preview: true).spoken, "End of preview")
        // Before its end, a preview counts down as any piece does.
        XCTAssertEqual(ReaderView.timeLeft(Meter(fraction: 0.4, left: 1, finished: false), preview: true).shown, "1 min left")
        XCTAssertEqual(ReaderView.timeLeft(Meter(fraction: 0.4, left: 3, finished: false), preview: false).spoken, "3 minutes left")
        XCTAssertEqual(ReaderView.timeLeft(Meter(fraction: 1, left: 0, finished: true), preview: false).shown, "Finished")
    }

    /// Short of the end, under a minute left is 1 minute, as on the
    /// library's cards. A 3-minute Outline said “0 min left” with a chapter
    /// still below (final journeys, 54b1ee7).
    func testTheTopBarNeverSaysNoMinutesLeftBeforeTheEnd() {
        let nearly = Meter(fraction: 0.9, left: 0, finished: false)
        XCTAssertEqual(ReaderView.timeLeft(nearly, preview: false).shown, "1 min left")
        XCTAssertEqual(ReaderView.timeLeft(nearly, preview: false).spoken, "1 minute left")
        XCTAssertEqual(ReaderView.timeLeft(nearly, preview: true).shown, "1 min left")
        // At the end, as before.
        XCTAssertEqual(ReaderView.timeLeft(Meter(fraction: 1, left: 0, finished: true), preview: false).shown, "Finished")
        XCTAssertEqual(ReaderView.timeLeft(Meter(fraction: 0.99, left: 0, finished: false), preview: true).shown, "End of preview")
    }

    /// Up next gives the time left of a piece already begun, as the library's
    /// card does. LibraryJourney run 2 showed "Noahpinion · 2 min" there while
    /// the library said "1 min left".
    func testUpNextGivesTheTimeLeftOfAPieceAlreadyBegun() {
        var record = ArticleRecord.placeholder(for: URL(string: "https://www.noahpinion.blog/p/humanity-was-hitting-a-wall-before")!, title: nil)
        record.words = 558
        XCTAssertEqual(record.readingTime, "2 min")
        record.read(to: 0.45)
        XCTAssertEqual(record.readingTime, "1 min left")
    }

    /// An article as the reader's JSON brings it, booleans as NSNumber.
    private func content(_ json: String) throws -> ArticleContent {
        ArticleContent(json: try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]))
    }

    /// An index saved before keeps its dates as ISO 8601 text, without the
    /// fields added since. It still loads.
    func testAnIndexSavedBeforeStillLoads() throws {
        let saved = """
            [{"id":"55fd6f37363dd77f4831","url":"https://example.com/essay","title":"An essay","site":"example.com",
              "host":"example.com","words":2400,"addedAt":"2026-12-03T10:15:30Z","openedAt":"2026-12-03T10:16:00Z",
              "progress":0.5,"hasNotes":false,"state":"ready"}]
            """
        let records = try Library.decodeIndex(Data(saved.utf8))
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.addedAt, try Date("2026-12-03T10:15:30Z", strategy: .iso8601))
        XCTAssertEqual(records.first?.progress, 0.5)
    }

    /// An index Spine can't read, such as a newer build's, is kept under a
    /// dated name, not left for the next save to empty. An older build read
    /// 8a985c0's index as nothing and saved an empty library over every
    /// piece in it (app review of 8a985c0).
    func testAnIndexSpineCantReadIsKeptAside() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let index = folder.appendingPathComponent("index.json")

        // Dates in a shape this build doesn't know.
        let newer = Data(#"[{"id":"55fd6f37363dd77f4831","url":"https://example.com/essay","addedAt":{"seconds":818396517}}]"#.utf8)
        try newer.write(to: index)
        XCTAssertEqual(Library.readIndex(at: index).count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.path(percentEncoded: false)), "The next save would write over it")
        let kept = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        XCTAssertEqual(kept.count, 1)
        let aside = try XCTUnwrap(kept.first)
        XCTAssertTrue(aside.lastPathComponent.hasPrefix("index-unreadable-"), aside.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: aside), newer)

        // An index Spine can read stays where it is.
        let record = ArticleRecord.placeholder(for: URL(string: "https://example.com/essay")!, title: "An essay")
        try Library.encodeIndex([record]).write(to: index)
        XCTAssertEqual(Library.readIndex(at: index).map(\.id), [record.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: index.path(percentEncoded: false)))
    }

    func testSpineDeepLinkRoundTripsArticlesBooksAndSpecialCharacters() throws {
        let tricky = try XCTUnwrap(URL(string: "https://example.com/essay?a=1&b=two+three&c=4%25#section"))
        let articleLink = SpineDeepLink.article(inboxID: "inbox-123", url: tricky)
        XCTAssertEqual(SpineDeepLink.parse(articleLink.url, resolveURL: Links.first(in:)), articleLink)

        let shortcutLink = SpineDeepLink.article(inboxID: nil, url: tricky)
        XCTAssertEqual(SpineDeepLink.parse(shortcutLink.url, resolveURL: Links.first(in:)), shortcutLink)

        let bookID = UUID()
        let bookLink = SpineDeepLink.book(inboxID: bookID)
        XCTAssertEqual(SpineDeepLink.parse(bookLink.url, resolveURL: Links.first(in:)), bookLink)

        XCTAssertEqual(SpineDeepLink.parse(try XCTUnwrap(URL(string: "spine://open")), resolveURL: Links.first(in:)), .inbox)
        let bareHost = try XCTUnwrap(URL(string: "spine://open?url=paulgraham.com/greatwork.html"))
        XCTAssertEqual(
            SpineDeepLink.parse(bareHost, resolveURL: Links.first(in:)),
            .article(inboxID: nil, url: try XCTUnwrap(URL(string: "https://paulgraham.com/greatwork.html")))
        )
        XCTAssertNil(SpineDeepLink.parse(try XCTUnwrap(URL(string: "https://example.com/essay")), resolveURL: Links.first(in:)))
    }

    /// Tapping "Read now" in the share sheet must keep Safari's captured page
    /// instead of re-fetching the naked URL, whether `onOpenURL` arrives before
    /// or after `scenePhase == .active` drains the inbox.
    func testReadNowPreservesSafariPageWhetherInboxImportsBeforeOrDuringOpen() async throws {
        let paragraphs = (1...12).map { i in
            "<p>Signed-in paragraph \(i): this essay came straight from Safari with names, dates and numbers, so that the extractor treats it as a real piece of writing without fetching the unreachable address, ending with \(i).</p>"
        }
        let html = "<html><head><title>Signed-in Essay</title></head><body><main><article><h1>Signed-in Essay</h1>\(paragraphs.joined())</article></main></body></html>"
        let library = Library.shared
        let fetcher = Fetcher.session
        defer {
            Fetcher.session = fetcher
            library.saveNow()
        }

        for activeFirst in [false, true] {
            Fetcher.session = Stub.session([.init(status: 403, json: [:])])
            let url = URL(string: "http://127.0.0.1:9/read-now-\(activeFirst ? "after" : "before")-\(UUID().uuidString)")!
            let item = try Inbox.put(url: url, title: "Signed-in Essay", page: html)
            defer { Inbox.remove(item) }

            if activeFirst { library.importInbox() }
            let record = library.openLinkedArticle(inboxID: item.id, url: url)
            defer { library.remove(record.id) }

            let finished = try await found(record.id)
            XCTAssertEqual(finished.state, .ready, "activeFirst=\(activeFirst)")
            XCTAssertEqual(finished.title, "Signed-in Essay", "activeFirst=\(activeFirst)")
            XCTAssertEqual(Stub.tokens().count, 0, "Safari's captured page should satisfy extraction without a network fetch (activeFirst=\(activeFirst))")
            XCTAssertFalse(Inbox.waiting().contains { $0.id == item.id })
        }
    }

    /// Tapping "Read now" on a queued shared book imports it and returns its
    /// ready record ID, whether `importInbox()` already started the import or not.
    func testReadNowImportsAndOpensQueuedBook() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)

        for activeFirst in [false, true] {
            let file = folder.appendingPathComponent("book-\(activeFirst ? "after" : "before").md")
            try Data("# Queued Book \(activeFirst ? "B" : "A")\n\nA complete chapter ready to read now.\n".utf8).write(to: file)
            let inbox = try Inbox.putBook(fileURL: file)
            defer { Inbox.removeBook(inbox) }

            if activeFirst { library.importInbox() }
            let openedID = await library.openLinkedBook(inboxID: inbox.id)
            let record = try XCTUnwrap(openedID.flatMap { library.record($0) }, "activeFirst=\(activeFirst)")
            XCTAssertTrue(record.isBook)
            XCTAssertEqual(record.state, .ready)
            XCTAssertFalse(Inbox.waitingBooks().contains { $0.id == inbox.id })
        }
    }

    /// FT subscriber share links, gift links and plain links all resolve to the
    /// same canonical article ID while keeping tokens on other domains intact.
    func testFTShareParametersCollapseToOneArticleID() {
        let plain = URL(string: "https://www.ft.com/content/778fbc8e-fcea-45f4-999a-0cc07f0bd93e")!
        let subscriber = URL(string: "https://www.ft.com/content/778fbc8e-fcea-45f4-999a-0cc07f0bd93e?shareType=nongift")!
        let gift = URL(string: "https://www.ft.com/content/778fbc8e-fcea-45f4-999a-0cc07f0bd93e?shareType=gift&accessToken=abc123&segmentId=xyz")!
        XCTAssertEqual(Canonical.url(subscriber), plain)
        XCTAssertEqual(Canonical.url(gift), plain)
        XCTAssertEqual(ArticleRecord.id(for: subscriber), ArticleRecord.id(for: plain))
        XCTAssertEqual(ArticleRecord.id(for: gift), ArticleRecord.id(for: plain))

        // Non-FT sites keep their own token parameter.
        let other = URL(string: "https://example.com/read?token=keepme")!
        XCTAssertEqual(Canonical.url(other).absoluteString, "https://example.com/read?token=keepme")
    }

    /// Subdomains like www.ft.com, on.ft.com and accounts.ft.com share one site key.
    func testSiteSessionNormalizesSubdomains() {
        XCTAssertEqual(SiteSession.siteKey(forHost: "www.ft.com"), "ft.com")
        XCTAssertEqual(SiteSession.siteKey(forHost: "on.ft.com"), "ft.com")
        XCTAssertEqual(SiteSession.siteKey(forHost: "accounts.ft.com"), "ft.com")
        XCTAssertEqual(SiteSession.siteKey(forHost: "www.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(SiteSession.displayName(for: "ft.com"), "Financial Times")
        XCTAssertTrue(SiteSession.isAuthURL(URL(string: "https://accounts.ft.com/login")!))
        XCTAssertFalse(SiteSession.isAuthURL(URL(string: "https://www.ft.com/content/778fbc8e-fcea-45f4-999a-0cc07f0bd93e")!))
    }

    /// Publisher friend/gift links (especially FT `on.ft.com/…` and `?shareType=gift`)
    /// are recognized so Spine ingests them without requiring sign-in, while
    /// subscriber-only `?shareType=nongift` and plain links are not treated as gifts.
    func testGiftLinkDetectionCoversFTAndOtherPublications() {
        XCTAssertTrue(SiteSession.isGiftLink(URL(string: "https://on.ft.com/4aBcDeF")!))
        XCTAssertTrue(SiteSession.isGiftLink(URL(string: "https://www.ft.com/content/778fbc8e-fcea-45f4-999a-0cc07f0bd93e?shareType=gift")!))
        XCTAssertTrue(SiteSession.isGiftLink(URL(string: "https://www.ft.com/content/778fbc8e-fcea-45f4-999a-0cc07f0bd93e?accessToken=secret123")!))
        XCTAssertTrue(SiteSession.isGiftLink(URL(string: "https://www.ft.com/content/778fbc8e-fcea-45f4-999a-0cc07f0bd93e?giftToken=gift123")!))
        XCTAssertFalse(SiteSession.isGiftLink(URL(string: "https://www.ft.com/content/778fbc8e-fcea-45f4-999a-0cc07f0bd93e?shareType=nongift")!))
        XCTAssertTrue(SiteSession.isExplicitNonGift(URL(string: "https://www.ft.com/content/778fbc8e-fcea-45f4-999a-0cc07f0bd93e?shareType=nongift")!))
        XCTAssertFalse(SiteSession.isExplicitNonGift(URL(string: "https://www.ft.com/content/778fbc8e-fcea-45f4-999a-0cc07f0bd93e?shareType=gift")!))
        XCTAssertFalse(SiteSession.isGiftLink(URL(string: "https://www.ft.com/content/778fbc8e-fcea-45f4-999a-0cc07f0bd93e")!))
        XCTAssertFalse(SiteSession.isGiftLink(URL(string: "https://on.ft.com/")!))

        // FT giftToken strips cleanly from canonical ID just like accessToken/token.
        XCTAssertEqual(
            ArticleRecord.id(for: URL(string: "https://www.ft.com/content/778fbc8e-fcea-45f4-999a-0cc07f0bd93e?giftToken=gift123")!),
            ArticleRecord.id(for: URL(string: "https://www.ft.com/content/778fbc8e-fcea-45f4-999a-0cc07f0bd93e")!)
        )

        XCTAssertTrue(SiteSession.isGiftLink(URL(string: "https://www.nytimes.com/2026/12/19/world/story.html?unlocked_article_code=1.abc")!))
        XCTAssertTrue(SiteSession.isGiftLink(URL(string: "https://www.economist.com/finance/2026/12/19/story?gift_id=xyz")!))
        XCTAssertTrue(SiteSession.isGiftLink(URL(string: "https://www.wsj.com/articles/story?st=abc123")!))
        XCTAssertFalse(SiteSession.isGiftLink(URL(string: "https://example.com/essay")!))
    }

    /// Re-adding a previously failed plain FT article using a friend's gift URL
    /// keeps the gift token on the record so Spine can unlock it without sign-in.
    func testGiftLinkReplacesTokenlessURLOnFailedRecordAndIngestsWithoutSignIn() async throws {
        let paragraphs = (1...12).map { i in
            "<p>FT gift paragraph \(i): central bankers reviewed inflation expectations and bond market liquidity across European capitals, ending with section \(i).</p>"
        }
        let giftHTML = """
            <!doctype html><html lang="en-GB"><head><meta charset="utf-8">
            <title>Bond markets adjust to rate outlook</title>
            <meta property="og:site_name" content="Financial Times">
            <meta name="ft:article-word-count" content="260">
            </head><body>
            <div data-component="gift-banner"><p>A subscriber gifted you this article.</p></div>
            <div class="article__content"><h1>Bond markets adjust to rate outlook</h1>\(paragraphs.joined())</div>
            </body></html>
            """
        let library = Library.shared
        SiteSession.shared.reset()
        defer { library.saveNow() }

        let uuid = UUID().uuidString.lowercased()
        let plain = URL(string: "https://www.ft.com/content/\(uuid)")!
        let gift = URL(string: "https://www.ft.com/content/\(uuid)?shareType=gift&accessToken=tok42")!

        // Start with a failed plain FT link (same canonical ID).
        let barrierHTML = """
            <!doctype html><html><head><title>Subscribe to read</title>
            <meta property="og:title" content="Bond markets adjust to rate outlook">
            </head><body><div data-component="heroOffer"><p>Subscribe to unlock this article</p></div></body></html>
            """
        let id = library.add(url: plain, page: barrierHTML).id
        defer { library.remove(id) }
        let blocked = try await found(id)
        XCTAssertEqual(blocked.state, .failed)
        XCTAssertEqual(blocked.failureKind, .signIn)

        // Now add the friend's gift link (sharing the same canonical ID).
        let updated = library.add(url: gift, page: giftHTML)
        XCTAssertEqual(updated.id, id)
        XCTAssertEqual(updated.url, gift, "The record must keep the gift URL with its unlock token")

        let ready = try await found(id)
        XCTAssertEqual(ready.state, .ready)
        XCTAssertFalse(ready.isPreview)
        XCTAssertEqual(ready.title, "Bond markets adjust to rate outlook")
        XCTAssertFalse(SiteSession.shared.hasSession(for: gift), "Ingesting a gift link must not falsely mark the reader as signed in")
    }

    /// Redirects out of `accounts.ft.com` back to `www.ft.com/content/*` (e.g.
    /// tapping "Not now" on FT's passkey screen) must be cancelled and reissued
    /// programmatically so iOS Universal Links don't jump into the FT app.
    func testSiteBrowserReissuesCrossHostAndAuthExitRedirectsProgrammatically() {
        let passkey = URL(string: "https://accounts.ft.com/passkey-enrol")!
        let article = URL(string: "https://www.ft.com/content/778fbc8e-fcea-45f4-999a-0cc07f0bd93e")!
        let postSkip = URL(string: "https://accounts.ft.com/passkey-enrol/skip")!
        let sameAuthStep = URL(string: "https://accounts.ft.com/login/password")!

        // Server 302 / JS redirect from accounts.ft.com -> www.ft.com/content/* (.other).
        XCTAssertTrue(SiteBrowserModel.shouldReissueProgrammatically(
            url: article, currentURL: passkey, method: "GET",
            isMainFrame: true, navigationType: .other, visitedAuth: true
        ))
        // Tapped link or GET form submission.
        XCTAssertTrue(SiteBrowserModel.shouldReissueProgrammatically(
            url: article, currentURL: passkey, method: "GET",
            isMainFrame: true, navigationType: .linkActivated, visitedAuth: true
        ))
        XCTAssertTrue(SiteBrowserModel.shouldReissueProgrammatically(
            url: article, currentURL: passkey, method: "GET",
            isMainFrame: true, navigationType: .formSubmitted, visitedAuth: true
        ))
        // POST submissions must flow through untouched so login/skip cookies commit.
        XCTAssertFalse(SiteBrowserModel.shouldReissueProgrammatically(
            url: postSkip, currentURL: passkey, method: "POST",
            isMainFrame: true, navigationType: .formSubmitted, visitedAuth: true
        ))
        // Same-host non-user auth step redirects flow through untouched.
        XCTAssertFalse(SiteBrowserModel.shouldReissueProgrammatically(
            url: sameAuthStep, currentURL: passkey, method: "GET",
            isMainFrame: true, navigationType: .other, visitedAuth: true
        ))
        // Subframes are never hijacked.
        XCTAssertFalse(SiteBrowserModel.shouldReissueProgrammatically(
            url: article, currentURL: passkey, method: "GET",
            isMainFrame: false, navigationType: .other, visitedAuth: true
        ))
    }

    private func sitePage(_ title: String, paragraphs: Int = 8, head: String = "") -> String {
        let text = (1...paragraphs).map { i in
            "<p>\(title), paragraph \(i): the keeper comes up again here, with names, dates and numbers, so that the piece reads as a piece and each paragraph stays its own.</p>"
        }
        return "<html><head><title>\(title)</title>\(head)</head><body><main><article><h1>\(title)</h1>\(text.joined())</article></main></body></html>"
    }

    /// A preview in the library, and the browser as it opens over it.
    private func browser(over url: URL) throws -> (SiteBrowserModel, String) {
        let preview = try content(#"{"html":"<p>Opening of the first.</p>","words":4,"meta":{"title":"The preview","preview":true}}"#)
        let id = Library.shared.addCaptured(url: url, html: "<html></html>", content: preview).id
        let browser = SiteBrowserModel(target: SiteBrowserTarget(url: url, recordID: id, previewWords: 4))
        addTeardownBlock { @MainActor in
            browser.teardown()
            Library.shared.remove(id)
            Library.shared.saveNow()
        }
        return (browser, id)
    }

    private func wait(_ seconds: Double = 8, until done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while !done(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
    }

    private func assertUntouched(_ id: String, line: UInt = #line) {
        XCTAssertEqual(Library.shared.record(id)?.title, "The preview", line: line)
        XCTAssertEqual(Library.shared.record(id)?.isPreview, true, line: line)
    }

    /// Following a link from a preview to another full article left the second
    /// one's words in the first one's record, under its highlights and notes.
    /// It did so again when the second page said it was the first.
    func testSiteBrowserKeepsAnotherArticleOutOfTheRecordItOpenedFrom() async throws {
        for claims in [false, true] {
            let first = URL(string: "https://news.example/first-\(UUID().uuidString)")!
            let second = URL(string: "https://news.example/second-\(UUID().uuidString)")!
            let (browser, id) = try browser(over: first)
            let secondID = ArticleRecord.id(for: second)
            defer { Library.shared.remove(secondID) }
            let head = claims ? #"<link rel="canonical" href="\#(first.absoluteString)">"# : ""
            browser.webView.loadHTMLString(sitePage("The second article", head: head), baseURL: second)
            // Longer than both automatic looks.
            try await Task.sleep(for: .seconds(3))
            assertUntouched(id)
            XCTAssertFalse(browser.captured, "Only the article it opened from saves by itself")

            await browser.captureManually()
            XCTAssertTrue(browser.captured, browser.statusNote ?? "")
            assertUntouched(id)
            XCTAssertEqual(Library.shared.record(secondID)?.title, "The second article")
        }
    }

    /// A short link's article has another address. It's still the one the
    /// link opened, whether the site keeps its host, changes it, or tidies
    /// the address once the page is up.
    func testSiteBrowserFollowsARealShortLinkToItsArticle() async throws {
        let site = try await LocalSite()
        let tidy = "<script>history.replaceState(null, '', location.pathname + '/the-whole-article')</script>"
        site.pages["/2026/whole"] = .init(html: sitePage("The whole article", head: tidy))
        for host in ["127.0.0.1", "localhost"] {
            let short = site.url("/s/\(UUID().uuidString)")
            site.pages[short.path()] = .init(redirect: site.url("/2026/whole", host: host))
            let (browser, id) = try browser(over: short)
            browser.loadInitial()
            try await wait { browser.captured }
            XCTAssertTrue(browser.captured, host)
            XCTAssertEqual(Library.shared.record(id)?.title, "The whole article", host)
            XCTAssertEqual(Library.shared.record(id)?.isPreview, false, host)
        }
    }

    /// The article asks for a sign-in. The page the site shows afterwards is
    /// only the article if its address says so.
    func testSiteBrowserTrustsOnlyTheArticlesAddressAfterSignIn() async throws {
        let site = try await LocalSite()
        site.pages["/login"] = .init(html: "<p>Sign in</p>")
        site.pages["/unrelated"] = .init(html: sitePage("Today’s top story"))
        for (landing, saves) in [("/unrelated", false), ("%@?id=1&login=email", true), ("%@?id=1", true),
                                 ("%@?id=1&id=2", false), ("%@?id=2&id=1", false), ("%@?id=1&article=2", false)] {
            let article = site.url("/a/\(UUID().uuidString)?id=1")
            site.pages[article.path()] = .init(redirect: site.url("/login"))
            let (browser, id) = try browser(over: article)
            browser.loadInitial()
            // Until the sign-in page is up, the first load could still get the
            // whole article below. A busy Mac can take a while.
            let atSignIn = { browser.webView.url?.path() == "/login" && !browser.webView.isLoading }
            try await wait(40, until: atSignIn)
            guard atSignIn() else { return XCTFail("The sign-in page never loaded, before \(landing)") }
            site.pages[article.path()] = .init(html: sitePage("The whole article"))
            let next = landing.replacingOccurrences(of: "%@", with: article.path())
            _ = try? await browser.webView.evaluateJavaScript("location.assign('\(next)'); 0")
            try await wait(3) { browser.captured }
            XCTAssertEqual(browser.captured, saves, landing)
            if saves {
                XCTAssertEqual(Library.shared.record(id)?.title, "The whole article", landing)
            } else {
                XCTAssertEqual(browser.webView.url, site.url(next))
                assertUntouched(id)
            }
        }
    }

    /// Signed in, but left on the home page: Spine goes back to the link by
    /// itself, and what the link leads to is still the article.
    func testSiteBrowserReturnsThroughTheShortLinkAfterSignIn() async throws {
        let site = try await LocalSite()
        site.pages["/login"] = .init(html: "<p>Sign in</p>")
        site.pages["/home"] = .init(html: sitePage("Today’s top story"))
        site.pages["/2026/whole"] = .init(html: sitePage("The whole article"))
        let short = site.url("/s/\(UUID().uuidString)", host: "localhost")
        site.pages[short.path()] = .init(redirect: site.url("/login", host: "localhost"))
        let (browser, id) = try browser(over: short)
        browser.loadInitial()
        try await wait { browser.webView.url?.path() == "/login" && !browser.webView.isLoading }
        site.pages[short.path()] = .init(redirect: site.url("/2026/whole", host: "localhost"))
        _ = try? await browser.webView.evaluateJavaScript("location.assign('/home'); 0")
        try await wait { browser.captured }
        XCTAssertEqual(browser.webView.url?.path(), "/2026/whole")
        XCTAssertEqual(Library.shared.record(id)?.title, "The whole article")
        XCTAssertEqual(Library.shared.record(id)?.isPreview, false)
    }

    func testOnlySignInParametersKeepAnAddressTheSameArticle() {
        let known = "https://news.example/read?id=1"
        func same(_ url: String, _ known: String) -> Bool {
            SiteBrowserModel.addsOnlySignIn(URL(string: url)!, to: URL(string: known)!)
        }
        for url in ["\(known)&login=email", "\(known)&login=email&auth=login-email", "\(known)&token=x&returnUrl=%2Fread",
                    "https://news.example/read?login=email&id=1", "https://News.example/read?id=1&utm_source=mail&fbclid=x&ref=home", known] {
            XCTAssertTrue(same(url, known), url)
        }
        XCTAssertTrue(same("https://news.example/a?login=email", "https://news.example/a"))
        for url in ["\(known)&id=2", "https://news.example/read?id=2&id=1", "\(known)&id=1", "\(known)&ID=2", "\(known)&article=2",
                    "\(known)&page=2&login=email", "https://news.example/read?id=2&login=email", "https://news.example/read?login=email",
                    "https://news.example/other?id=1", "https://news.example/re%2Fad?id=1", "https://other.example/read?id=1",
                    "http://news.example/read?id=1", "https://news.example:8443/read?id=1"] {
            XCTAssertFalse(same(url, known), url)
        }
        // An address that needs its token stays with that one.
        let shared = "https://news.example/share?token=a"
        XCTAssertTrue(same("\(shared)&login=email", shared))
        XCTAssertFalse(same("\(shared)&token=b", shared))
        XCTAssertFalse(same("https://news.example/share?token=b", shared))
        XCTAssertFalse(same("https://news.example/re%2Fad", "https://news.example/re/ad"))
    }

    /// The site's own script can move on while the article's address still
    /// loads, as a home page does after sign-in. That isn't where the link led.
    func testSiteBrowserIgnoresAPageThatCutsInWhileTheArticleLoads() async throws {
        let site = try await LocalSite()
        site.pages["/before"] = .init(html: "<p>Before</p>")
        site.pages["/welcome"] = .init(html: sitePage("Welcome to your subscription"))
        let article = site.url("/a/\(UUID().uuidString)")
        site.pages[article.path()] = .init(html: sitePage("The whole article"), delay: 1.5)
        let (browser, id) = try browser(over: article)
        browser.webView.load(URLRequest(url: site.url("/before")))
        try await wait { browser.webView.url?.path() == "/before" && !browser.webView.isLoading }
        browser.loadInitial()
        try await Task.sleep(for: .milliseconds(300))
        _ = try? await browser.webView.evaluateJavaScript("location.assign('/welcome'); 0")
        try await wait { browser.webView.url?.path() == "/welcome" && !browser.webView.isLoading }
        try await Task.sleep(for: .seconds(2.5))
        XCTAssertFalse(browser.captured)
        assertUntouched(id)
    }

    /// While the next page loads, the web view already gives its address, over
    /// the words of the page still on screen.
    func testSiteBrowserNeverSavesOnePageUnderTheNextOnesAddress() async throws {
        let site = try await LocalSite()
        site.pages["/other"] = .init(html: sitePage("Another article"))
        let article = site.url("/a/\(UUID().uuidString)")
        site.pages[article.path()] = .init(html: sitePage("The whole article"), delay: 3)
        let (browser, id) = try browser(over: article)
        browser.webView.load(URLRequest(url: site.url("/other")))
        try await wait { browser.webView.url?.path() == "/other" && !browser.webView.isLoading }
        browser.webView.load(URLRequest(url: article))
        await browser.captureManually()
        assertUntouched(id)
        XCTAssertFalse(browser.captured)
        XCTAssertNotNil(browser.statusNote)
        // The article itself still saves once it's there.
        try await wait { browser.captured }
        XCTAssertEqual(Library.shared.record(id)?.title, "The whole article")
    }

    /// Reading a long page takes a moment. If another has taken its place by
    /// then, it isn't saved.
    func testSiteBrowserDropsAPageLeftWhileItWasRead() async throws {
        let site = try await LocalSite()
        site.pages["/next"] = .init(html: "<p>Next</p>")
        let article = site.url("/a/\(UUID().uuidString)")
        site.pages[article.path()] = .init(html: "<p>Loading</p>")
        let (browser, id) = try browser(over: article)
        browser.loadInitial()
        try await wait { browser.webView.url == article && !browser.webView.isLoading }
        site.pages[article.path()] = .init(html: sitePage("The whole article", paragraphs: 12_000))
        browser.webView.load(URLRequest(url: article))
        try await wait { browser.webView.url == article && !browser.webView.isLoading }
        let saving = Task { await browser.captureManually() }
        try await wait { browser.capturing }
        browser.webView.load(URLRequest(url: site.url("/next")))
        await saving.value
        XCTAssertEqual(browser.webView.url?.path(), "/next")
        XCTAssertFalse(browser.captured)
        XCTAssertNotNil(browser.statusNote)
        assertUntouched(id)
    }

    /// FT's hard barrier page ("Subscribe to read") is never saved as a fake
    /// pricing-table article; Spine recovers the real headline and prompts sign-in.
    func testFTBarrierPageIsFlaggedForSignInWithRealHeadline() async throws {
        let barrierHTML = """
            <!doctype html><html lang="en-GB"><head><meta charset="utf-8">
            <title>Subscribe to read</title>
            <meta property="og:title" content="Central banks weigh slower rate cuts">
            <meta property="og:description" content="Policymakers point to stubborn services inflation.">
            <meta property="og:image" content="https://images.ft.com/v3/image/raw/hero.jpg?source=next-barrier-page">
            <meta name="ft:article-word-count" content="1420">
            <meta name="ft:article-author" content="Claire Jones">
            <script src="https://www.ft.com/cdn-cgi/challenge-platform/scripts/precursor/main.js"></script>
            </head><body>
            <div data-component="heroOffer">
              <h1>Subscribe to unlock this article</h1>
              <p>Try unlimited access. Only £1 for 4 weeks. Then £59 per month. Complete digital access to quality FT journalism on any device. Cancel anytime during your trial.</p>
              <p>Global news and analysis, expert opinion, FT App on Android and iOS, First FT, curated newsletters, FT Videos and Podcasts, monthly gift articles, Lex and FT Digital Edition.</p>
            </div>
            </body></html>
            """
        let library = Library.shared
        let fetcher = Fetcher.session
        SiteSession.shared.reset()
        defer {
            Fetcher.session = fetcher
            library.saveNow()
        }
        // 1. Shared HTML barrier (e.g. from Safari signed out): never hits network or renderer.
        let sharedURL = URL(string: "https://www.ft.com/content/test-barrier-shared-\(UUID().uuidString)")!
        Fetcher.session = Stub.session([.init(status: 200, type: "text/html", body: Data(barrierHTML.utf8))])
        let sharedID = library.add(url: sharedURL, page: barrierHTML).id
        defer { library.remove(sharedID) }

        let sharedRecord = try await found(sharedID)
        XCTAssertEqual(Stub.tokens().count, 0, "A shared paywall barrier with no site session should not hit the network")
        XCTAssertEqual(sharedRecord.state, .failed)
        XCTAssertEqual(sharedRecord.failureKind, .signIn)
        XCTAssertEqual(sharedRecord.title, "Central banks weigh slower rate cuts")
        XCTAssertEqual(sharedRecord.site, "Financial Times")
        XCTAssertTrue(sharedRecord.failure?.contains("Financial Times") == true, sharedRecord.failure ?? "")
        XCTAssertNil(library.content(sharedID), "A barrier page must never be saved as article content")

        // 2. Bare link fetched from URLSession returning FT's barrier page: stops without unauthenticated rendering.
        let fetchedURL = URL(string: "https://www.ft.com/content/test-barrier-fetched-\(UUID().uuidString)")!
        Fetcher.session = Stub.session([.init(status: 200, type: "text/html", body: Data(barrierHTML.utf8))])
        let fetchedID = library.add(url: fetchedURL).id
        defer { library.remove(fetchedID) }

        let fetchedRecord = try await found(fetchedID)
        XCTAssertEqual(Stub.tokens().count, 1)
        XCTAssertEqual(fetchedRecord.state, .failed)
        XCTAssertEqual(fetchedRecord.failureKind, .signIn)
        XCTAssertEqual(fetchedRecord.title, "Central banks weigh slower rate cuts")
        XCTAssertEqual(fetchedRecord.site, "Financial Times")
        XCTAssertNil(library.content(fetchedID))
    }

    /// Capturing the full article from SiteBrowser immediately replaces a barrier
    /// or preview record and scales reading progress across the full piece.
    func testApplyCapturedReplacesBarrierAndPreviewWithFullArticle() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)

        let url = URL(string: "https://www.ft.com/content/captured-\(UUID().uuidString)")!
        let previewContent = try content(#"{"html":"<p>Opening teaser paragraph.</p>","words":200,"meta":{"title":"Market outlook","siteName":"Financial Times","host":"ft.com","preview":true}}"#)
        let fullContent = try content(#"{"html":"<p>Opening teaser paragraph.</p><p>Complete subscriber analysis.</p>","words":1000,"meta":{"title":"Market outlook","siteName":"Financial Times","host":"ft.com","preview":false}}"#)

        let placeholder = ArticleRecord.placeholder(for: url, title: "Market outlook")
        let id = placeholder.id
        // Seed directly as a preview, simulate reading halfway through the preview.
        let seeded = library.addCaptured(url: url, html: "<html>preview</html>", content: previewContent)
        XCTAssertEqual(seeded.id, id)
        XCTAssertTrue(seeded.isPreview)
        library.savePosition(id, n: 2, ratio: 0.5, preview: 200)

        let upgraded = try XCTUnwrap(library.applyCaptured(id: id, html: "<html>full</html>", url: url, content: fullContent))
        XCTAssertEqual(upgraded.state, .ready)
        XCTAssertFalse(upgraded.isPreview)
        XCTAssertNil(upgraded.failureKind)
        XCTAssertEqual(upgraded.words, 1000)
        // 50% of 200 words becomes 10% of 1000 words.
        XCTAssertEqual(upgraded.progress, 0.1, accuracy: 0.001)
    }
}

/// A small web site on this device, for redirects a web view can really follow.
private final class LocalSite: @unchecked Sendable {
    struct Page {
        var html = ""
        var redirect: URL?
        var delay = 0.0
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "LocalSite")
    private let lock = NSLock()
    private var stored: [String: Page] = [:]
    var pages: [String: Page] {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self, queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
                let line = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ")
                let path = line.dropFirst().first.map { String($0.prefix { $0 != "?" }) } ?? "/"
                let page = self?.pages[path] ?? Page(html: "<p>Nothing here</p>")
                let head = page.redirect.map { "302 Found\r\nLocation: \($0.absoluteString)" } ?? "200 OK\r\nContent-Type: text/html; charset=utf-8"
                let reply = "HTTP/1.1 \(head)\r\nContent-Length: \(page.html.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n\(page.html)"
                queue.asyncAfter(deadline: .now() + page.delay) {
                    connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        await withCheckedContinuation { ready in
            listener.stateUpdateHandler = { [listener] state in
                guard state == .ready else { return }
                listener.stateUpdateHandler = nil
                ready.resume()
            }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }

    func url(_ path: String, host: String = "127.0.0.1") -> URL {
        URL(string: "http://\(host):\(listener.port!.rawValue)\(path)")!
    }
}

/// A site that can't be reached, for one reason.
private final class Unreachable: URLProtocol {
    private static let code = Mutex(URLError.Code.unknown)

    static func session(_ code: URLError.Code) -> URLSession {
        self.code.withLock { $0 = code }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Unreachable.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(Self.code.withLock { $0 })) }
    override func stopLoading() {}
}
