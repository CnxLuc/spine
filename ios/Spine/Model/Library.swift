import CryptoKit
import Foundation
import Observation
import OSLog

let log = Logger(subsystem: "com.cnxluc.spine", category: "app")

enum BookImportConflictPolicy { case ask, replace, keepBoth }

struct BookImportConflictError: LocalizedError {
    let existingTitle: String
    let imported: ImportedBook
    var errorDescription: String? { "“\(existingTitle)” has different contents." }
}

/// Every article the reader has saved, newest activity first. Each one has a
/// folder in the app group:
///
///   Articles/index.json            the records the list shows
///   Articles/<id>/article.json     the article as the reader rebuilt it
///   Articles/<id>/page.html        the page it came from, when shared from Safari
///   Articles/<id>/notes.json       ChatGPT's notes, in the extension's shape
///   Articles/<id>/highlights.json  the reader’s own highlights
///   Articles/<id>/position.json    where the reader left off
///   Articles/<id>/chat.json        the reader's chat with it, on this device only
///   Articles/links.json            the Spine links made on this device
///   Articles/device.json           what lets it change and stop them
@Observable
final class Library {
    static let shared = Library()

    private(set) var articles: [ArticleRecord] = []
    /// Articles being fetched and read for their article right now.
    private(set) var working: Set<String> = []
    /// Articles shared again while Spine was looking for their article: it
    /// looks once more, on the page that came, when that look ends.
    private var again: Set<String> = []
    /// The Spine links made here, by article. They're kept apart from the
    /// records: a link goes on working once its article is deleted here, and
    /// can still be stopped if the article is saved again.
    private(set) var links: [String: SpineLink.Made] = [:]
    @ObservationIgnored private var shareDevice: ShareDevice
    /// Where the article a Spine link carried went, by the id the link had.
    @ObservationIgnored private var homes: [String: String] = [:]
    @ObservationIgnored private var inboxBookImports: [UUID: Task<String?, Never>] = [:]
    @ObservationIgnored private var importedInboxArticles: [String: String] = [:]
    @ObservationIgnored private var importedInboxBooks: [UUID: String] = [:]
    /// The text of the book searched last, for the next letters typed.
    @ObservationIgnored private var searched: (id: String, stamp: [[Int]], passages: [Passage])?

    private let folder: URL
    private var saveTask: Task<Void, Never>?

    init(folder: URL = AppGroup.library) {
        self.folder = folder
        shareDevice = ShareDevice(file: folder.appendingPathComponent("device.json"))
        load()
    }

    /// The code for a new library to sync, which this device may start.
    func newPairingCode() async throws -> String { try await SpineLink.startLibrary(as: shareDevice) }

    // MARK: Lists

    /// Newest activity first, with previews read as far as they go after the
    /// rest: reading one to its end put it at the top of To read, above the
    /// pieces still to read (LibraryJourney).
    var reading: [ArticleRecord] { Self.unreadFirst(sorted.filter { !$0.isFinished }) }
    var finished: [ArticleRecord] { sorted.filter(\.isFinished).sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) } }

    /// The piece to pick up again: the one opened most recently that's partly read.
    var current: ArticleRecord? { continuing(articles) }

    var books: [ArticleRecord] { sorted.filter(\.isBook) }
    var articleItems: [ArticleRecord] { sorted.filter { !$0.isBook } }
    var currentBook: ArticleRecord? { continuing(books) }
    var currentArticle: ArticleRecord? { continuing(articleItems) }

    private func continuing(_ items: [ArticleRecord]) -> ArticleRecord? {
        items.filter { $0.inProgress && $0.state == .ready }
            .max { ($0.openedAt ?? .distantPast) < ($1.openedAt ?? .distantPast) }
    }

    private var sorted: [ArticleRecord] { Self.newestFirst(articles) }

    /// Added or opened most recently first. Only the dates decide, so a piece
    /// put back with Undo goes back where it was.
    static func newestFirst(_ records: [ArticleRecord]) -> [ArticleRecord] {
        func activity(_ record: ArticleRecord) -> Date { max(record.addedAt, record.openedAt ?? .distantPast) }
        return records.sorted { activity($0) > activity($1) }
    }

    /// The same order, with previews read as far as they go moved to the end.
    /// One shared again since she last opened it keeps its place at the top,
    /// as add() says, while Spine finds it and after, until she opens it: the
    /// end of a preview asks her to share the whole piece from Safari, and
    /// her share left no trace at the foot of the list (app review of 90336c1).
    static func unreadFirst(_ records: [ArticleRecord]) -> [ArticleRecord] {
        func done(_ record: ArticleRecord) -> Bool {
            record.previewRead && record.state == .ready && record.addedAt <= (record.openedAt ?? .distantPast)
        }
        return records.filter { !done($0) } + records.filter(done)
    }

    func record(_ id: String) -> ArticleRecord? {
        articles.first { $0.id == id }
    }

    /// The article to open for id: a Spine link becomes the article it
    /// carries, which may happen between a tap and the reader opening.
    func home(_ id: String) -> String {
        guard record(id) == nil, let home = homes[id], record(home) != nil else { return id }
        return home
    }

    // MARK: Adding

    /// Adds an article, or brings it back to the top if it's already here, and
    /// starts finding its article. page is the HTML as shared from Safari.
    @discardableResult
    func add(url: URL, title: String? = nil, page: String? = nil) -> ArticleRecord {
        let link = SpineLink.id(in: url)
        if let link, let known = articles.first(where: {
            $0.state == .ready && $0.hasNotes && ($0.link == link || links[$0.id]?.id == link)
        }) {
            update(known.id) { $0.addedAt = Date() }
            return record(known.id) ?? known
        }
        let id = ArticleRecord.id(for: url)
        reclaim(id)
        clearSyncRemoval(url)
        if let existing = record(id), existing.isBook { return existing }
        if let page { try? write(Data(page.utf8), id, "page.html") }
        if let index = articles.firstIndex(where: { $0.id == id }) {
            articles[index].addedAt = Date()
            if articles[index].state == .failed { articles[index].state = .finding }
            // Keep a newer gift/invite URL (with its unlock token) when retrying
            // a previously failed or preview article that shares the canonical ID.
            if (articles[index].state != .ready || articles[index].isPreview), SiteSession.isGiftLink(url) {
                articles[index].url = url
            }
            let record = articles[index]
            saveSoon()
            if record.state != .ready || record.isPreview || page != nil { find(id) }
            return record
        }
        var record = ArticleRecord.placeholder(for: url, title: title)
        if link != nil {
            // Until the article arrives, its row names neither the server nor the link.
            record.site = "Spine"
            if title?.isEmpty != false { record.title = "A shared article" }
        }
        articles.append(record)
        saveSoon()
        find(id)
        return record
    }

    /// Puts the sample essay in the library with its notes. Nil only if the
    /// app was built without it.
    @discardableResult
    func addSample() -> ArticleRecord? {
        guard var record = Sample.record else { return nil }
        reclaim(record.id)
        if let existing = self.record(record.id) { return existing }
        do {
            try write(Sample.file("article"), record.id, "article.json")
            try write(Sample.file("notes"), record.id, "notes.json")
        } catch {
            log.error("The sample couldn’t be added: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        record.addedAt = Date()
        articles.append(record)
        saveSoon()
        return record
    }

    /// Picks up what the share extension saved (web articles and book files).
    func importInbox() {
        for item in Inbox.waiting() {
            let record = add(url: item.url, title: item.title, page: Inbox.page(for: item))
            importedInboxArticles[item.id] = record.id
            Inbox.remove(item)
        }
        for book in Inbox.waitingBooks() where !articles.contains(where: { $0.inboxBookID == book.id }) {
            importSharedBook(book)
        }
    }

    /// Resolves a `spine://open` article link (from the share sheet's "Read now",
    /// Shortcuts, or external links), draining the inbox first so Safari's captured
    /// page is preserved instead of re-fetching the URL without cookies.
    func openLinkedArticle(inboxID: String?, url: URL) -> ArticleRecord {
        importInbox()
        if let inboxID, let importedID = importedInboxArticles[inboxID], let existing = record(home(importedID)) {
            return existing
        }
        let id = ArticleRecord.id(for: url)
        if inboxID != nil, let existing = record(id) {
            return existing
        }
        return add(url: url)
    }

    /// Resolves a `spine://open?book=…` link from the share sheet's "Read now",
    /// awaiting the in-flight book import (or starting one) and returning its
    /// library record ID once ready.
    func openLinkedBook(inboxID: UUID) async -> String? {
        importInbox()
        if let importedID = importedInboxBooks[inboxID], record(importedID) != nil {
            return importedID
        }
        if let task = inboxBookImports[inboxID] {
            return await task.value
        }
        if let book = Inbox.waitingBooks().first(where: { $0.id == inboxID }) {
            return await importSharedBook(book).value
        }
        return nil
    }

    func retrySharedBook(_ record: ArticleRecord) {
        guard let id = record.inboxBookID else { return }
        guard let book = Inbox.waitingBooks().first(where: { $0.id == id }) else {
            update(record.id) { $0.failure = "The shared file is missing. Share it again to import it." }
            return
        }
        importSharedBook(book)
    }

    @discardableResult
    func importSharedBook(_ book: InboxBook) -> Task<String?, Never> {
        if let existing = inboxBookImports[book.id] { return existing }
        let fileURL = Inbox.bookFileURL(for: book)
        let id = ArticleRecord.id(for: fileURL)
        working.insert(id)
        let task = Task<String?, Never> {
            defer {
                inboxBookImports.removeValue(forKey: book.id)
                working.remove(id)
                saveNow()
            }
            do {
                let record = try await importBook(from: fileURL, conflictPolicy: .keepBoth)
                importedInboxBooks[book.id] = record.id
                articles.removeAll { $0.inboxBookID == book.id }
                Inbox.removeBook(book)
                return record.id
            } catch {
                var failure = ArticleRecord.placeholder(for: fileURL, title: book.filename)
                failure.kind = .book
                failure.inboxBookID = book.id
                failure.state = .failed
                failure.failure = error.localizedDescription
                articles.removeAll { $0.inboxBookID == book.id }
                articles.append(failure)
                return nil
            }
        }
        inboxBookImports[book.id] = task
        return task
    }

    /// Converts a local EPUB, PDF, or Markdown file into a Spine book, saves it
    /// (scheduling encrypted sync), and kicks off the Deep Book Map when ChatGPT is ready.
    /// A PDF that isn't very long becomes an article instead.
    @discardableResult
    func importBook(from fileURL: URL, autoMap: Bool = true, conflictPolicy: BookImportConflictPolicy = .ask) async throws -> ArticleRecord {
        let imported = try await Task.detached(priority: .userInitiated) {
            try BookImporter.importDocument(at: fileURL)
        }.value
        switch imported {
        case .article(let article): return try importArticle(article)
        case .book(let book): return try importBook(book, autoMap: autoMap, conflictPolicy: conflictPolicy)
        }
    }

    /// Saves a PDF read from a file as an article. Its address comes from its
    /// text, so one already here is the same piece, with its notes and place.
    private func importArticle(_ imported: ImportedArticle) throws -> ArticleRecord {
        let id = ArticleRecord.id(for: imported.url)
        reclaim(id)
        clearSyncRemoval(imported.url)
        var article = record(id) ?? .placeholder(for: imported.url, title: imported.title)
        article.addedAt = Date()
        if !has(id) {
            let content = imported.content
            try write(JSONSerialization.data(withJSONObject: content.json), id, "article.json")
            article.fill(from: content)
        }
        if let index = articles.firstIndex(where: { $0.id == id }) { articles[index] = article } else { articles.append(article) }
        saveNow()
        LibrarySync.shared.schedule()
        return article
    }

    // Resolve the already parsed file. The file provider may revoke access
    // before the reader has chosen what to do with the conflicting import.
    @discardableResult
    func importBook(_ imported: ImportedBook, autoMap: Bool = true, conflictPolicy: BookImportConflictPolicy,
                    over placeholder: ArticleRecord? = nil) throws -> ArticleRecord {
        var manifest = BookManifest(
            meta: BookMeta(
                url: imported.url.absoluteString,
                title: imported.title,
                subtitle: imported.subtitle,
                byline: imported.byline,
                siteName: "Book",
                publisher: imported.publisher,
                published: imported.published,
                lang: imported.lang,
                dir: imported.dir,
                sourceFormat: imported.sourceFormat,
                bookMode: BookMode(rawValue: imported.bookMode) ?? .nonfiction,
                cover: imported.coverDataURL,
                description: imported.description,
                words: imported.words,
                chapterCount: imported.chapters.count
            ),
            chapters: imported.chapters.map { ch in
                BookChapterEntry(
                    id: ch.id,
                    index: ch.index,
                    title: ch.title,
                    part: ch.part,
                    matter: ChapterMatter(rawValue: ch.matter) ?? .body,
                    words: ch.words,
                    body: nil,
                    fingerprint: ch.fingerprint
                )
            }
        )
        let id = ArticleRecord.id(for: imported.url)
        var replacing = false
        if let prior = record(id), prior.isBook {
            if bookManifest(id)?.matchesContents(of: manifest) == true { return prior }
            switch conflictPolicy {
            case .ask: throw BookImportConflictError(existingTitle: prior.title, imported: imported)
            case .replace: replacing = true
            case .keepBoth:
                let url = try alternativeURL(for: manifest, reuseMatching: true)
                if let copy = record(ArticleRecord.id(for: url)) { return copy }
                manifest.meta.url = url.absoluteString
            }
        }
        let chapters = imported.chapters.map { ch in
            BookChapterContent(
                bookUrl: manifest.meta.url,
                chapterId: ch.id,
                index: ch.index,
                title: ch.title,
                part: ch.part,
                matter: ChapterMatter(rawValue: ch.matter) ?? .body,
                words: ch.words,
                blocks: ch.blocks,
                footnotes: ch.footnotes.mapValues { BookFootnote(label: $0.label, text: $0.text) }
            )
        }
        let record = try saveBook(manifest: manifest, chapters: chapters, replacing: replacing, over: placeholder)
        if autoMap, self === Library.shared { BookMapRunner.shared.startAutomatically(bookID: record.id) }
        return record
    }

    /// Turns the link at id into the article its PDF holds, or the book if it is
    /// very long. Either keeps the link's id, so a reader already open on the
    /// link opens it.
    private func convertPDF(_ data: Data, named filename: String?, at id: String) async throws {
        guard let link = linkWithoutPDF(id) else { return }
        let name = filename.map { ($0 as NSString).lastPathComponent } ?? link.url.lastPathComponent
        let stem = name.lowercased().hasSuffix(".pdf") ? String(name.dropLast(4)) : name
        let url = link.url
        let imported = try await Task.detached(priority: .userInitiated) {
            try BookImporter.importPDFDocument(data: data, sourceURL: url, fallback: stem.isEmpty ? "PDF" : stem)
        }.value
        // Deleted, or its piece synced here, while its PDF was being read.
        guard let current = linkWithoutPDF(id) else { return }
        switch imported {
        case .book(let book): try importBook(book, conflictPolicy: .ask, over: current)
        case .article(let article):
            let content = article.content
            try write(JSONSerialization.data(withJSONObject: content.json), id, "article.json")
            // The viewer Safari showed the PDF in, which has nothing to read.
            try discard(id, "page.html")
            var moved: Double?
            update(id) { moved = $0.fill(from: content) }
            if let moved { movePosition(id, by: moved) }
            saveNow()
            LibrarySync.shared.schedule()
        }
    }

    /// The link at id while its PDF still has to be read. One whose piece
    /// is already here is settled: it is that piece, or leads to it.
    private func linkWithoutPDF(_ id: String) -> ArticleRecord? {
        guard let link = record(id), !link.isBook else { return nil }
        // A whole article already here stays, as it does whatever a page answers.
        if has(id) {
            update(id) { $0.state = .ready }
            return nil
        }
        // The same PDF, synced here under its address as other devices write it.
        let home = ArticleRecord.id(for: Canonical.syncURL(link.url))
        guard home != id, record(home)?.isBook == true || has(home) else { return link }
        homes[id] = home
        articles.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id, isDirectory: true))
        saveNow()
        return nil
    }

    private func alternativeURL(for manifest: BookManifest, reuseMatching: Bool) throws -> URL {
        let fingerprint = manifest.chapters.map { $0.fingerprint ?? $0.body ?? $0.id }.joined(separator: ",")
        let hash = SHA256.hash(data: Data(fingerprint.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let meta = manifest.meta
        var suffix = hash
        while true {
            guard let url = URL(string: BookCanonical.url(title: meta.title, byline: meta.byline,
                    sourceFormat: meta.sourceFormat, disambiguator: suffix)) else { throw BookImportError.document }
            let id = ArticleRecord.id(for: url)
            if reuseMatching, record(id)?.isBook == true, bookManifest(id)?.matchesContents(of: manifest) == true { return url }
            if record(id) == nil, !FileManager.default.fileExists(atPath: folder.appendingPathComponent(id).path) { return url }
            suffix = UUID().uuidString
        }
    }

    /// Saves a page captured directly from Spine's in-app site browser into an
    /// existing record, replacing a failed/barrier or preview copy immediately.
    @discardableResult
    func applyCaptured(id: String, html: String, url: URL, content: ArticleContent) -> ArticleRecord? {
        guard let existing = record(id), !existing.isBook else { return nil }
        reclaim(id)
        clearSyncRemoval(existing.url)
        try? write(Data(html.utf8), id, "page.html")
        if content.isPreview, has(id), let whole = record(id)?.words, content.words < whole {
            update(id) { $0.state = .ready }
            return record(id)
        }
        do {
            try write(JSONSerialization.data(withJSONObject: content.json), id, "article.json")
        } catch {
            log.error("Saving captured article \(id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        var moved: Double?
        update(id) {
            $0.addedAt = Date()
            moved = $0.fill(from: content)
        }
        if let moved { movePosition(id, by: moved) }
        saveNow()
        LibrarySync.shared.schedule()
        return record(id)
    }

    /// Adds (or updates) an article captured directly from Spine's site browser
    /// when browsing from Settings, or away from the record it opened over. The
    /// address it was read at picks the record. The one a page gives as its
    /// canonical address can be another article's, highlights and all.
    @discardableResult
    func addCaptured(url: URL, html: String, content: ArticleContent) -> ArticleRecord {
        let id = ArticleRecord.id(for: url)
        reclaim(id)
        clearSyncRemoval(url)
        if record(id) == nil {
            articles.append(ArticleRecord.placeholder(for: url, title: content.string("title")))
        }
        return applyCaptured(id: id, html: html, url: url, content: content)
            ?? record(id)
            ?? ArticleRecord.placeholder(for: url, title: content.string("title"))
    }

    /// Fetches the page (unless Safari sent it), finds the article in it, and
    /// fills in the record. A whole piece she has already stays as it was
    /// when the page has no article or can't be reached: shared again from a
    /// wall, it became a failed link, and Continue reading dropped it (second
    /// app review of f730103). Whether she has it is asked when the look
    /// ends, of the record as it is then: asked at the start, a piece Spine
    /// closed on while it looked, or one deleted and shared again meanwhile,
    /// failed or came back with no article (app review of the second fixes
    /// to f730103). A preview still fails, and says why.
    func find(_ id: String) {
        guard let record = record(id), !record.isBook else { return }
        guard !working.contains(id) else {
            again.insert(id)
            return
        }
        working.insert(id)
        update(id) { $0.state = .finding; $0.failure = nil; $0.failureKind = nil }
        Task {
            defer {
                working.remove(id)
                if again.remove(id) != nil { find(id) }
            }
            do {
                if let link = SpineLink.id(in: record.url) {
                    try await receive(link, for: id)
                    return
                }
                // Shared from Safari's own PDF viewer, there is no page to read.
                let shared = read(id, "page.html").map { String(decoding: $0, as: UTF8.self) }
                    .flatMap { Fetcher.isPDFViewer($0) ? nil : $0 }
                // WebKit can show a PDF but not hand it over, so ask for it first.
                let isPDFLink = record.url.pathExtension.lowercased() == "pdf"
                let hasSiteSession = SiteSession.shared.hasSession(for: record.url)
                let isGiftLink = SiteSession.isGiftLink(record.url)
                var resolvedURL = record.url
                var content: ArticleContent?
                var barrier: BarrierInfo?
                var refused = false
                var challenged = false
                var triedRenderer = false

                @MainActor
                func adopt(_ candidate: ArticleContent) {
                    guard let current = content else { content = candidate; return }
                    if current.isPreview, !candidate.isPreview || candidate.words > current.words {
                        content = candidate
                    }
                }

                @MainActor
                func adoptBarrier(_ candidate: BarrierInfo) {
                    guard let current = barrier else { barrier = candidate; return }
                    // Never overwrite a paywall barrier (which carries the real headline)
                    // with a generic Cloudflare challenge barrier.
                    if current.isChallenge && !candidate.isChallenge {
                        barrier = candidate
                    }
                }

                if let shared {
                    switch try await Extractor.shared.extractOutcome(html: shared, url: record.url) {
                    case .article(let found): adopt(found)
                    case .barrier(let found): adoptBarrier(found)
                    case .none: break
                    }
                }

                // Render directly in WebKit (without an unauthenticated URLSession
                // pre-fetch) when the reader is signed in to this site OR when the
                // link is a friend/gift invite URL: avoids Cloudflare 403s, runs
                // client-side gift token unlock, and avoids burning extra gift views.
                if (hasSiteSession || isGiftLink), !isPDFLink, content == nil || content?.isPreview == true {
                    triedRenderer = true
                    do {
                        let rendered = try await Renderer.shared.renderPage(record.url)
                        resolvedURL = rendered.url
                        if rendered.challenged { challenged = true }
                        switch try await Extractor.shared.extractOutcome(html: rendered.html, url: rendered.url) {
                        case .article(let found): adopt(found)
                        case .barrier(let found): adoptBarrier(found)
                        case .none: break
                        }
                    } catch let error as URLError where shared == nil && content == nil {
                        throw error
                    } catch {
                        log.notice("WebKit rendering failed: \(error.localizedDescription, privacy: .public)")
                    }
                }

                // If Safari/page.html already hit a subscriber paywall and Spine
                // has no signed-in session (and this isn't a gift link), don't
                // waste time running an unauthenticated fetch/render that hits the same wall.
                let sharedPaywallWithoutSession = shared != nil && barrier != nil && !hasSiteSession && !isGiftLink
                let skipUnauthenticatedFetch = sharedPaywallWithoutSession || (triedRenderer && (isGiftLink || challenged || barrier != nil || content?.isPreview == false))
                if !skipUnauthenticatedFetch, content == nil || (content?.isPreview == true && shared == nil) {
                    var address = record.url
                    var page: Fetcher.Page?
                    var pdf: (data: Data, filename: String?)?
                    // What kept the fetch from the page, when nothing answered it.
                    var unreachable: Error?
                    // The address is gone or isn't a web page, so rendering it can't help.
                    var gone = false
                    do {
                        switch try await Fetcher.resource(for: record.url) {
                        case .html(let found): page = found
                        case .pdf(let data, _, let filename): pdf = (data, filename)
                        }
                    } catch FetchError.status(let code) where [401, 402, 403, 429].contains(code) || code >= 500 {
                        // Bot walls, like Cloudflare's, and rate limits turn a
                        // plain request away but often let a browser in: the
                        // renderer below is one. Of 101 real articles tried on
                        // 3 December 2026, 15 were refused this way (403, 402,
                        // 429) and the renderer found 7 of them in full.
                        log.notice("The site refused the fetch (\(code)), rendering instead")
                        // Safari got in already, and its page had no article.
                        refused = shared == nil
                    } catch let error as FetchError where shared == nil && content == nil {
                        throw error
                    } catch let error as FetchError {
                        // Any other answer: a 404 or 410, another error, a file
                        // or an empty page. Safari's page had no article, and
                        // the renderer could only find the site's own "not
                        // found" page, then keep that as one.
                        log.notice("The fetch found no page (\(error.localizedDescription, privacy: .public)), so no article")
                        gone = true
                    } catch {
                        // Some sites only answer a browser, and http pages were
                        // asked for over https: the renderer below is a browser,
                        // and asks for the address as given. A page Safari sent
                        // loaded, so any failed fetch of it ends here as well.
                        log.notice("Fetching failed, rendering instead: \(error.localizedDescription, privacy: .public)")
                        unreachable = error
                    }
                    if let pdf {
                        try await convertPDF(pdf.data, named: pdf.filename, at: id)
                        return
                    }
                    if isPDFLink, shared == nil, let unreachable { throw unreachable }
                    if let page {
                        address = page.url
                        resolvedURL = page.url
                        switch try await Extractor.shared.extractOutcome(html: page.html, url: page.url) {
                        case .article(let found): adopt(found)
                        case .barrier(let found): adoptBarrier(found)
                        case .none: break
                        }
                    }
                    // Pages that build their article with scripts, or previews /
                    // paywalls where the redirected host has a signed-in Spine
                    // session: let WebKit render them. Don't render unauthenticated
                    // when Fetcher already hit a clear subscriber paywall.
                    let resolvedSession = SiteSession.shared.hasSession(for: address)
                    let fetchPaywallWithoutSession = barrier != nil && barrier?.isChallenge == false && !resolvedSession
                    let shouldRender = !gone && !triedRenderer && !fetchPaywallWithoutSession && (
                        content == nil ||
                        (content?.isPreview == true && resolvedSession)
                    )
                    if shouldRender {
                        if let rendered = try? await Renderer.shared.renderPage(address) {
                            resolvedURL = rendered.url
                            if rendered.challenged { challenged = true }
                            switch try await Extractor.shared.extractOutcome(html: rendered.html, url: rendered.url) {
                            case .article(let found): adopt(found)
                            case .barrier(let found): adoptBarrier(found)
                            case .none: break
                            }
                        } else if let unreachable, shared == nil, content == nil {
                            // Nothing got the page, so nobody knows if it has an article.
                            throw unreachable
                        }
                    }
                }
                guard let content else {
                    if has(id) {
                        update(id) { $0.state = .ready }
                        return
                    }
                    if isPDFLink, barrier?.isChallenge != false, challenged || refused || barrier != nil {
                        // Signing in inside Spine can't help: its browser shows
                        // a PDF but can't hand it over.
                        update(id) {
                            $0.state = .failed
                            $0.failure = "This site didn’t let Spine have the PDF. Open it in Safari, save it to Files, then import it into Spine."
                            $0.failureKind = .unreadable
                        }
                        return
                    }
                    if barrier != nil || challenged || refused {
                        let siteName = barrier?.string("siteName")
                            ?? SiteSession.siteKey(for: record.url).map(SiteSession.displayName(for:))
                            ?? record.site
                        let effectiveGiftLink = (isGiftLink && !SiteSession.isExplicitNonGift(resolvedURL)) || SiteSession.isGiftLink(resolvedURL)
                        let message: String
                        if barrier?.isChallenge == true || challenged {
                            message = effectiveGiftLink
                                ? "\(siteName) asked to verify you’re human. Open this gift link in Spine’s browser to load it."
                                : "\(siteName) asked to verify you’re human. Open it in Spine’s browser to continue."
                        } else if barrier != nil {
                            message = effectiveGiftLink
                                ? "This gift link has expired or reached its view limit. Sign in to \(siteName) in Spine, or ask for a new gift link."
                                : "\(siteName) keeps this article for subscribers. Sign in once in Spine to read articles from \(siteName) in full."
                        } else {
                            message = "This site didn’t let Spine in. Sign in to it in Spine, or share it from Safari."
                        }
                        update(id) {
                            if let barrier { $0.applyBarrier(barrier) }
                            $0.state = .failed
                            $0.failure = message
                            $0.failureKind = .signIn
                        }
                        return
                    }
                    update(id) {
                        $0.state = .failed
                        $0.failure = "Spine couldn’t find an article on this page."
                        $0.failureKind = .noArticle
                    }
                    return
                }
                // Only a preview of a piece the library has whole: the whole
                // piece stays, with its notes and her place. Shared again
                // signed out, the preview took its place and the rest of the
                // piece was gone, and the whole piece shared once more moved
                // her place a second time (app review of f730103).
                if content.isPreview, has(id), let whole = self.record(id)?.words, content.words < whole {
                    update(id) { $0.state = .ready }
                    return
                }
                try write(JSONSerialization.data(withJSONObject: content.json), id, "article.json")
                var moved: Double?
                update(id) { moved = $0.fill(from: content) }
                if let moved { movePosition(id, by: moved) }
                LibrarySync.shared.schedule()
            } catch {
                log.error("Finding \(record.url.absoluteString, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                if has(id) {
                    update(id) { $0.state = .ready }
                    return
                }
                let failure = Self.failure(error)
                update(id) {
                    $0.state = .failed
                    $0.failure = failure.message
                    $0.failureKind = failure.kind
                }
            }
        }
    }

    /// Whether the library has the whole piece now, words and text.
    private func has(_ id: String) -> Bool {
        guard let record = record(id) else { return false }
        return !record.isPreview && record.words != nil && read(id, "article.json") != nil
    }

    /// What the reader is told when finding the article failed with error.
    static func failure(_ error: Error) -> (message: String, kind: ArticleRecord.Failure) {
        let description = (error as? LocalizedError)?.errorDescription
        switch error {
        case is URLError:
            // No connection, or the site didn't answer. URLError has no
            // description of its own.
            return ("Spine couldn’t reach the site. Check your connection and try again.", .temporary)
        case FetchError.unsupported, FetchError.insecurePDF, FetchError.status(404), FetchError.status(410), SpineLinkError.gone:
            // A file, or a page that's gone: trying again finds the same.
            return (description ?? "Spine can’t read this link.", .unreadable)
        case BookImportError.scanned:
            return ("This PDF is a scan, with no text Spine can read. You can still open it in Safari.", .unreadable)
        case BookImportError.locked:
            return ("This PDF is locked, so Spine can’t read it. You can still open it in Safari.", .unreadable)
        case BookImportError.empty:
            return ("Spine couldn’t find anything to read in this PDF.", .unreadable)
        case BookImportError.oversized, BookFileError.tooLarge:
            return ("This PDF is too large for Spine.", .unreadable)
        case is BookImportError:
            return ("Spine couldn’t read this PDF. The file may be damaged.", .unreadable)
        default:
            return (description ?? "Spine couldn’t open this page. Try again.", .temporary)
        }
    }

    // MARK: Changing

    func update(_ id: String, _ change: (inout ArticleRecord) -> Void) {
        guard let index = articles.firstIndex(where: { $0.id == id }) else { return }
        change(&articles[index])
        saveSoon()
    }

    /// The article removed last, which can still come back for a few seconds.
    private(set) var removed: ArticleRecord?
    @ObservationIgnored private var purge: Task<Void, Never>?

    func remove(_ id: String) {
        guard let record = record(id) else { return }
        if let inboxID = record.inboxBookID {
            guard inboxBookImports[inboxID] == nil else { return }
            if let book = Inbox.waitingBooks().first(where: { $0.id == inboxID }) { Inbox.removeBook(book) }
            articles.removeAll { $0.id == id }
            saveNow()
            return
        }
        finishRemoving()
        if record.isBook { BookMapRunner.shared.cancel(bookID: id) }
        BookChatSession.forget(id)
        articles.removeAll { $0.id == id }
        removed = record
        if LibrarySync.shared.connected {
            var deleted = syncRemovals
            deleted[record.url.absoluteString] = Date().timeIntervalSince1970 * 1000
            AppGroup.defaults.set(deleted, forKey: "syncRemoved")
            LibrarySync.shared.schedule(after: .seconds(6))
        }
        saveSoon()
        purge = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            finishRemoving()
        }
    }

    func undoRemove() {
        purge?.cancel()
        guard let record = removed else { return }
        removed = nil
        clearSyncRemoval(record.url)
        articles.append(record)
        saveSoon()
    }

    private func finishRemoving() {
        purge?.cancel()
        guard let record = removed else { return }
        removed = nil
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(record.id, isDirectory: true))
    }

    /// An article added again while its removal can still be undone keeps its
    /// folder: the removal is called off rather than finished over the new copy.
    private func reclaim(_ id: String) {
        guard removed?.id == id else { return }
        purge?.cancel()
        removed = nil
    }

    func setFinished(_ id: String, _ finished: Bool) {
        if record(id)?.isBook == true, let manifest = bookManifest(id), let chapter = finished ? manifest.chapters.last : manifest.chapters.first {
            saveBookPosition(id, chapterId: chapter.id, chapterIndex: chapter.index, n: nil, letter: nil, ratio: finished ? 1 : 0)
            update(id) { $0.finish(finished) }
            return
        }
        update(id) { $0.finish(finished) }
        if LibrarySync.shared.connected, let record = record(id) {
            let ratio = finished ? 1 : record.progress
            savePosition(id, n: finished || ratio == 0 ? nil : position(id)?["n"] as? Int, ratio: ratio)
        }
    }

    func opened(_ id: String) {
        update(id) { $0.openedAt = Date() }
    }

    // MARK: Files

    func content(_ id: String) -> ArticleContent? {
        guard let data = read(id, "article.json"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return ArticleContent(json: json)
    }

    /// The saved notes, in the shape the reader writes them.
    func notes(_ id: String) -> Any? {
        read(id, "notes.json").flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    /// Upgrades the library title of an untitled post (such as a tweet or
    /// thread) once the background model pass names it.
    func updateUntitledTitle(_ id: String, _ rawTitle: String) {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let existing = record(id), !existing.isBook, existing.title != title,
              content(id)?.meta["untitled"] as? Bool == true else { return }
        update(id) { $0.title = title }
    }

    func saveNotes(_ id: String, _ notes: Any, supercut: Int?, outline: Int?, supercutWords: Int? = nil, outlineWords: Int? = nil, title: String? = nil) {
        guard let data = try? localNoteData(notes, id, "notes.json") else { return }
        guard (try? write(data, id, "notes.json")) != nil else { return }
        let upgraded = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowTitle = upgraded?.isEmpty == false && content(id)?.meta["untitled"] as? Bool == true
        update(id) {
            $0.hasNotes = true
            $0.supercutMinutes = supercut
            $0.outlineMinutes = outline
            // Always, so new notes never keep the last ones' words.
            $0.supercutWords = supercutWords
            $0.outlineWords = outlineWords
            if allowTitle, let upgraded { $0.title = upgraded }
        }
        LibrarySync.shared.schedule()
    }

    func highlights(_ id: String) -> [[String: Any]] {
        read(id, "highlights.json").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
    }

    func saveHighlights(_ id: String, _ items: [[String: Any]]) throws {
        try write(JSONSerialization.data(withJSONObject: items), id, "highlights.json")
        LibrarySync.shared.schedule()
    }

    /// A reader event replaces just the open chapter, even when its final
    /// highlight was deleted and the event contains no items.
    func saveHighlights(_ id: String, chapterId: String, items: [[String: Any]]) throws {
        guard Self.safeChapter(chapterId), record(id)?.isBook == true else { throw CocoaError(.fileWriteUnknown) }
        let other = highlights(id).filter { $0["chapter"] as? String != chapterId }
        let current = items.map { $0.merging(["chapter": chapterId]) { _, new in new } }
        try saveHighlights(id, other + current)
    }

    func position(_ id: String) -> [String: Any]? {
        read(id, "position.json").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// The sentence at the top, and how far into it the line there starts,
    /// in letters: inside a long sentence, its first line was screens above.
    /// A reader still showing a preview, its words given, that the whole
    /// piece has since replaced saves its place as far down the whole piece
    /// as the preview's words go into it. Kept as it was, a place on the
    /// preview's last screen, or Up next under it, finished the whole piece
    /// unread (app review of 4c6cf85). Past the preview's end, the whole
    /// piece stays not begun, as when the reader was closed, however long it
    /// is: scaled down, it was under way a quarter of the way in (app review
    /// of f730103), and one no longer than the preview finished unread
    /// (second app review of f730103).
    func savePosition(_ id: String, n: Int?, letter: Int? = nil, ratio: Double, preview words: Int? = nil) {
        var ratio = ratio
        if let words, let record = record(id), !record.isPreview {
            guard ratio <= ArticleRecord.end else {
                removePosition(id)
                update(id) { $0.read(to: 0) }
                return
            }
            if let whole = record.words, whole > words { ratio *= Double(words) / Double(whole) }
        }
        var position: [String: Any] = ["ratio": ratio, "at": Date().timeIntervalSince1970]
        if let n { position["n"] = n }
        if n != nil, let letter, letter > 0 { position["letter"] = letter }
        if let data = try? JSONSerialization.data(withJSONObject: position) { try? write(data, id, "position.json") }
        update(id) { $0.read(to: ratio) }
        LibrarySync.shared.schedule()
    }

    /// The reader's place, moved with its record's when the whole piece
    /// replaced its preview: the share by as much, her sentence kept. Kept
    /// as it was, a place with no sentence opened the whole piece thousands
    /// of words on, and a place a screen into the preview said not begun
    /// while the reader picked it up (app review of 4c6cf85). A preview read
    /// past its end leaves no place, and the whole piece opens at the top:
    /// so does a place past the end that Not finished left behind (app
    /// review of f730103).
    private func movePosition(_ id: String, by share: Double) {
        guard var position = position(id) else { return }
        guard share > 0, let ratio = (position["ratio"] as? NSNumber)?.doubleValue, ratio <= ArticleRecord.end else {
            removePosition(id)
            return
        }
        position["ratio"] = ratio * share
        if let data = try? JSONSerialization.data(withJSONObject: position) { try? write(data, id, "position.json") }
    }

    private func removePosition(_ id: String) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id, isDirectory: true).appendingPathComponent("position.json"))
    }

    private func read(_ id: String, _ name: String) -> Data? {
        try? Data(contentsOf: folder.appendingPathComponent(id, isDirectory: true).appendingPathComponent(name))
    }

    private func write(_ data: Data, _ id: String, _ name: String) throws {
        let file = folder.appendingPathComponent(id, isDirectory: true).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: The index

    private var indexURL: URL { folder.appendingPathComponent("index.json") }
    private var linksURL: URL { folder.appendingPathComponent("links.json") }

    private func load() {
        links = (try? Data(contentsOf: linksURL)).flatMap { try? JSONDecoder().decode([String: SpineLink.Made].self, from: $0) } ?? [:]
        // A library that has never been saved starts with the sample essay, so
        // there's something to read before anything is shared or anyone signs
        // in. Once there's an index, a sample the reader removed stays gone.
        guard FileManager.default.fileExists(atPath: indexURL.path(percentEncoded: false)) else {
            addSample()
            saveNow()
            return
        }
        articles = Self.readIndex(at: indexURL)
        // Anything left half-found when the app last closed is found again.
        for record in articles where record.state == .finding { find(record.id) }
    }

    /// The records in the index at url. An index this build can't read, such
    /// as a newer build's, is moved aside to a dated name first, so the next
    /// save doesn't write an empty library over every piece in it.
    static func readIndex(at url: URL) -> [ArticleRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            return try decodeIndex(data)
        } catch {
            let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
            let aside = url.deletingLastPathComponent().appendingPathComponent("index-unreadable-\(stamp).json")
            do {
                try FileManager.default.moveItem(at: url, to: aside)
                log.error("The library index couldn’t be read, so it was kept as \(aside.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            } catch let moving {
                log.fault("The library index couldn’t be read, nor kept aside: \(error.localizedDescription, privacy: .public) \(moving.localizedDescription, privacy: .public)")
            }
            return []
        }
    }

    private func saveSoon() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    func saveNow() {
        saveTask?.cancel()
        guard let data = try? Self.encodeIndex(articles) else { return }
        try? data.write(to: indexURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// The index keeps each date to the microsecond, as seconds since 2001,
    /// so pieces added in the same second come back in the order they went
    /// in. ISO 8601 text keeps whole seconds, or milliseconds at most, and
    /// several shares picked up at once are added within one.
    static func encodeIndex(_ records: [ArticleRecord]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .deferredToDate
        return try encoder.encode(records)
    }

    /// Reads the index, and an index saved before, with its dates as ISO 8601 text.
    static func decodeIndex(_ data: Data) throws -> [ArticleRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer()
            if let seconds = try? value.decode(Double.self) { return Date(timeIntervalSinceReferenceDate: seconds) }
            return try Date(value.decode(String.self), strategy: .iso8601)
        }
        return try decoder.decode([ArticleRecord].self, from: data)
    }

    /// Clears everything, for a fresh start in tests.
    func erase() {
        articles = []
        links = [:]
        homes = [:]
        for task in inboxBookImports.values { task.cancel() }
        inboxBookImports.removeAll()
        importedInboxArticles.removeAll()
        importedInboxBooks.removeAll()
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        shareDevice = ShareDevice(file: folder.appendingPathComponent("device.json"))
    }
}

// The sync index stores dates in milliseconds, like the browser. Keep the
// original local URL for file lookups even when the two URL encoders differ.
extension Library {
    private var syncRemovals: [String: Double] {
        AppGroup.defaults.dictionary(forKey: "syncRemoved") as? [String: Double] ?? [:]
    }

    private func clearSyncRemoval(_ url: URL) {
        var deleted = syncRemovals
        if deleted.removeValue(forKey: url.absoluteString) != nil {
            AppGroup.defaults.set(deleted, forKey: "syncRemoved")
        }
    }

    private var syncSession: String {
        if let session = AppGroup.defaults.string(forKey: "syncSession") { return session }
        let session = UUID().uuidString
        AppGroup.defaults.set(session, forKey: "syncSession")
        return session
    }

    private func modified(_ id: String, _ name: String) -> Double {
        let file = folder.appendingPathComponent(id).appendingPathComponent(name)
        let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return (date?.timeIntervalSince1970 ?? 0) * 1000
    }

    // An edit of a downloaded note may inherit all its original timestamps.
    // Advance past both the file clock and any earlier edit in the same ms.
    private func localNoteData(_ value: Any, _ id: String, _ name: String) throws -> Data {
        guard var note = value as? [String: Any], JSONSerialization.isValidJSONObject(note) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let previous = max(modified(id, name), notesMeta(id, name)?["at"] as? Double ?? 0)
        if previous > 0, (note["savedAt"] as? Double ?? 0) <= previous {
            note["savedAt"] = max(Date().timeIntervalSince1970 * 1000, previous + 1)
        }
        return try JSONSerialization.data(withJSONObject: note)
    }

    private func notesMeta(_ id: String, _ name: String) -> [String: Any]? {
        guard let note = json(id, name) else { return nil }
        let at = ["savedAt", "createdAt", "at"].compactMap { note[$0] as? Double }.max() ?? modified(id, name)
        return ["fingerprint": note["fingerprint"] as? String ?? "", "at": at]
    }

    private func syncRow(_ record: ArticleRecord) -> [String: Any] {
        let id = record.id
        let added = record.addedAt.timeIntervalSince1970 * 1000
        let saved = json(id, "sync.json")
        let base = saved?["session"] as? String == syncSession ? saved?["item"] as? [String: Any] : nil
        var place = position(id)
        // Existing article files keep seconds. Books use wire milliseconds throughout.
        if !record.isBook, let local = place {
            place?["at"] = ((local["at"] as? Double) ?? record.openedAt?.timeIntervalSince1970 ?? 0) * 1000
        }
        if place == nil, record.isFinished { place = ["ratio": 1, "at": (record.finishedAt ?? record.addedAt).timeIntervalSince1970 * 1000] }
        var row: [String: Any] = ["url": record.url.absoluteString, "added": added,
            "marksAt": modified(id, "highlights.json")]
        row["position"] = place
        var manifest: [String: Any]?
        if record.isBook {
            manifest = json(id, "manifest.json")
            row["kind"] = "book"
            row["resetAt"] = saved?["resetAt"] ?? base?["resetAt"]
            row["manifestDirty"] = base?["manifest"] == nil || saved?["manifestDirty"] as? Bool == true
            row["chapterProgress"] = json(id, "chapter-progress.json") ?? [:]
            row["bookMode"] = json(id, "book-mode.json")
            if let map = json(id, "book-map.json"), let created = map["createdAt"] as? Double {
                // Intake can publish a map well after it was generated. Keep
                // the committed clock until this device generates a new map.
                let committed = (base?["bookMap"] as? [String: Any])?["at"] as? Double
                let sameMap = saved?["mapCreatedAt"] as? Double == created
                row["bookMapMeta"] = ["v": map["v"] as? Int ?? 1, "at": sameMap ? committed ?? created : created]
            }
            var meta: [String: Any] = [:]
            for entry in manifest?["chapters"] as? [[String: Any]] ?? [] {
                guard let key = entry["id"] as? String, Self.safeChapter(key) else { continue }
                meta[key] = notesMeta(id, "notes/\(key).json")
            }
            row["chapterNotesMeta"] = meta
        } else {
            row["preview"] = record.isPreview
            row["notesMeta"] = notesMeta(id, "notes.json")
        }
        // Include every locally editable timestamp, but keep covers, chapter
        // bodies and the previous sync index out of the revision.
        let revision = try? JSONSerialization.data(withJSONObject: row, options: .sortedKeys)
        row["revision"] = "\(modified(id, "manifest.json"))/" + (revision.map { Data(SHA256.hash(data: $0)).base64EncodedString() } ?? "")
        row["highlights"] = highlights(id)
        row["manifest"] = manifest
        row["base"] = base
        return row
    }

    private func syncID(_ url: String) -> String? { URL(string: url).map { ArticleRecord.id(for: $0) } }

    func syncReadNotes(url: String) -> Any? { syncID(url).flatMap { notes($0) } }

    func syncReadBookManifest(url: String) -> Any? { syncID(url).flatMap { json($0, "manifest.json") } }

    func syncReadBookChapter(url: String, chapterId: String) -> Any? {
        guard Self.safeChapter(chapterId) else { return nil }
        return syncID(url).flatMap { json($0, "chapters/\(chapterId).json") }
    }

    func syncReadBookMap(url: String) -> Any? { syncID(url).flatMap { json($0, "book-map.json") } }

    func syncReadChapterNotes(url: String, chapterId: String) -> Any? {
        syncID(url).flatMap { chapterNotes($0, chapterId: chapterId) }
    }

    func syncRows() -> [[String: Any]] {
        var rows = articles.filter { $0.state == .ready && $0.id != Sample.record?.id }.map(syncRow)
        for (url, at) in syncRemovals where removed?.url.absoluteString != url {
            rows.append(["url": url, "removed": at, "revision": String(at)])
        }
        return rows
    }

    func applySync(_ change: [String: Any]) throws -> Bool {
        guard let url = (change["localURL"] as? String).flatMap(URL.init(string:)),
              let item = change["item"] as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
        let id = ArticleRecord.id(for: url)
        guard removed?.id != id, !working.contains(id), id != Sample.record?.id else { return false }
        let existing = record(id)
        if existing?.state == .failed, item["removed"] != nil { return false }
        let existingRow = existing.flatMap { $0.state == .ready ? syncRow($0) : nil }
        let revision = existingRow?["revision"] as? String ?? syncRemovals[url.absoluteString].map { String($0) }
        guard revision == change["expected"] as? String else {
            LibrarySync.shared.schedule()
            return false
        }
        let unpairedBook = existing?.isBook == true && existingRow?["base"] == nil
        if item["removed"] != nil {
            if unpairedBook { try preserveLocalBook(id) }
            if existing != nil {
                stopAsking(about: id)
                articles.removeAll { $0.id == id }
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(id, isDirectory: true))
                saveNow()
            }
            clearSyncRemoval(url)
            return true
        }

        if item["kind"] as? String == "book" {
            return try applyBookSync(change, item: item, url: url, id: id, unpairedBook: unpairedBook)
        }
        var record = existing?.isBook == true ? ArticleRecord.placeholder(for: url, title: nil)
            : existing ?? ArticleRecord.placeholder(for: url, title: nil)
        var readded = false
        if let snapshot = change["snapshot"] as? [String: Any], let blocks = snapshot["blocks"] as? [String],
           let meta = snapshot["meta"] as? [String: Any], let words = snapshot["words"] as? Int {
            let content = ArticleContent(json: ["html": blocks.joined(), "meta": meta, "words": words, "synced": true])
            try write(JSONSerialization.data(withJSONObject: content.json), id, "article.json")
            record.fill(from: content)
            if let added = item["added"] as? Double {
                record.addedAt = Date(timeIntervalSince1970: added / 1000)
                if let base = existingRow?["base"] as? [String: Any], let before = base["added"] as? Double {
                    readded = added > before
                }
            }
        }
        guard record.state == .ready, let highlights = change["highlights"] as? [[String: Any]] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if existing?.isBook == true {
            if unpairedBook { try preserveLocalBook(id) }
            stopAsking(about: id)
            for name in ["manifest.json", "chapters", "cover.jpg", "cover.png", "book-map.json", "chapter-progress.json",
                         "book-mode.json", "notes", "position.json", "chat.json"] { try discard(id, name) }
        }
        if let notes = change["notes"] as? [String: Any] {
            try write(JSONSerialization.data(withJSONObject: notes), id, "notes.json")
            record.hasNotes = true
            if let titled = ((notes["notes"] as? [String: Any])?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !titled.isEmpty, content(id)?.meta["untitled"] as? Bool == true {
                record.title = titled
            }
        } else if item["notes"] as? [String: Any] == nil, (existingRow?["base"] as? [String: Any])?["notes"] != nil {
            try discard(id, "notes.json")
            record.hasNotes = false
            record.supercutMinutes = nil
            record.outlineMinutes = nil
            record.supercutWords = nil
            record.outlineWords = nil
        }
        var command: [String: Any] = ["articleID": id, "highlights": highlights]
        if var place = item["position"] as? [String: Any], let at = place["at"] as? Double,
           let ratio = place["ratio"] as? Double, (0...1).contains(ratio) {
            place["at"] = at / 1000
            if readded || at / 1000 > (position(id)?["at"] as? Double ?? 0) {
                try write(JSONSerialization.data(withJSONObject: place), id, "position.json")
                record.openedAt = Date(timeIntervalSince1970: at / 1000)
                record.read(to: ratio)
                record.finishedAt = ratio > ArticleRecord.end && !record.isPreview ? record.openedAt : nil
                command["position"] = place
            }
        } else if readded, item["position"] is NSNull {
            // This device may have missed a deletion followed by a fresh save.
            removePosition(id)
            record.progress = 0
            record.finishedAt = nil
            record.openedAt = nil
        }
        try write(JSONSerialization.data(withJSONObject: highlights), id, "highlights.json")
        try write(JSONSerialization.data(withJSONObject: ["session": syncSession, "item": item]), id, "sync.json")
        if let index = articles.firstIndex(where: { $0.id == id }) { articles[index] = record }
        else { articles.append(record) }
        clearSyncRemoval(url)
        saveNow()
        if let reader = LibrarySync.shared.reader, reader.articleID == id {
            if existing?.isBook == true { reader.invalidateEdition() }
            else { reader.send("synced", command) }
        }
        return true
    }
}

// MARK: Spine links

extension Library {
    /// The article as a link carries it (sharePayload in src/content/reader.js):
    /// its text, its notes as they were saved, and who it's from. The reader's
    /// own highlights and place stay here.
    func share(_ id: String, from name: String) -> [String: Any]? {
        guard let record = record(id), !record.isBook, let content = content(id),
              let html = content.json["html"] as? String else { return nil }
        var meta = content.meta
        meta["title"] = content.string("title") ?? record.title
        // Without what differs between shares, like the token in a gift link.
        meta["url"] = Canonical.url(content.string("url").flatMap(URL.init(string:)) ?? record.url).absoluteString
        let saved = notes(id) as? [String: Any] ?? [:]
        var share: [String: Any] = [
            "v": 1,
            "article": ["meta": meta, "blocks": [html], "words": content.words],
            "fingerprint": saved["fingerprint"] as? String ?? "",
            "from": name,
        ]
        guard let notes = saved["notes"] as? [String: Any] else { return share }
        share["notes"] = notes
        for part in ["lists", "bridges", "asked"] { share[part] = saved[part] }
        var by: [String: Any] = [:]
        by["model"] = saved["model"]
        by["engine"] = saved["engine"]
        by["at"] = saved["createdAt"]
        share["by"] = by
        return share
    }

    /// The article's Spine link: the one it has, showing what the article
    /// shows now, or a new one.
    func spineLink(_ id: String, from name: String) async throws -> URL {
        guard let share = share(id, from: name) else {
            throw SpineLinkError.refused("There’s no article here to share yet.")
        }
        let body = try JSONSerialization.data(withJSONObject: share, options: .sortedKeys)
        let stamp = Data(SHA256.hash(data: body)).base64EncodedString()
        var sent: (id: String, url: URL)?
        if let made = links[id] {
            do {
                if made.stamp == stamp {
                    try await SpineLink.check(made.id, as: shareDevice)
                    return made.url
                }
                sent = try await SpineLink.send(body, to: made.id, as: shareDevice)
            } catch SpineLinkError.gone {
                // Deleted since, so this makes a new one.
            } catch SpineLinkError.notMine {
                // It goes on working as it is, and this makes another.
            } catch SpineLinkError.unreachable where made.stamp == stamp {
                return made.url
            }
        }
        if sent == nil { sent = try await SpineLink.send(body, to: nil, as: shareDevice) }
        guard let sent else { throw SpineLinkError.unreachable }
        links[id] = SpineLink.Made(id: sent.id, url: sent.url, stamp: stamp)
        saveLinks()
        return sent.url
    }

    /// Deletes the article's link: whoever has it can't open it any more.
    func stopSharing(_ id: String) async throws {
        guard let made = links[id] else { return }
        do { try await SpineLink.delete(made.id, as: shareDevice) } catch SpineLinkError.gone {}
        links[id] = nil
        saveLinks()
    }

    private func saveLinks() {
        guard let data = try? JSONEncoder().encode(links) else { return }
        try? data.write(to: linksURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Brings in the article a Spine link carries, notes and all, and puts it
    /// where the link was, under the article's own address. One she has
    /// already keeps her place and highlights, and its notes if it has any.
    private func receive(_ link: String, for id: String) async throws {
        let piece = try await SpineLink.open(link)
        var address = piece.url ?? SpineLink.url(link)
        if record(ArticleRecord.id(for: address))?.isBook == true { address = SpineLink.url(link) }
        let home = ArticleRecord.id(for: address)
        while home != id, working.contains(home) { try await Task.sleep(for: .milliseconds(100)) }
        // Deleted while it was on its way.
        guard record(id) != nil else { return }
        reclaim(home)
        clearSyncRemoval(address)
        let whole = has(home)
        var record = self.record(home) ?? ArticleRecord.placeholder(for: address, title: nil)
        if !(whole && (record.hasNotes || piece.content.isPreview)) {
            let notes = try piece.notes.map { try localNoteData($0, home, "notes.json") }
            try write(JSONSerialization.data(withJSONObject: piece.content.json), home, "article.json")
            if let moved = record.fill(from: piece.content) { movePosition(home, by: moved) }
            if let notes {
                try write(notes, home, "notes.json")
                record.hasNotes = true
                // Her reader counts these for her own notes.
                record.supercutMinutes = nil
                record.outlineMinutes = nil
                record.supercutWords = nil
                record.outlineWords = nil
            }
        }
        record.state = .ready
        record.addedAt = Date()
        record.link = link
        record.sharedBy = piece.from == ReaderSettings.shared.shareName ? nil : piece.from
        // In one change, so a reader waiting on the link can follow it here.
        var next = articles
        if home != id {
            homes[id] = home
            next.removeAll { $0.id == id }
        }
        if let index = next.firstIndex(where: { $0.id == home }) { next[index] = record } else { next.append(record) }
        articles = next
        if home != id { try? FileManager.default.removeItem(at: folder.appendingPathComponent(id, isDirectory: true)) }
        saveNow()
        LibrarySync.shared.schedule()
    }
}

// MARK: Books

extension Library {
    private func decode<T: Decodable>(_ id: String, _ name: String) -> T? {
        read(id, name).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func json(_ id: String, _ name: String) -> [String: Any]? {
        read(id, name).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    private func discard(_ id: String, _ name: String) throws {
        let file = folder.appendingPathComponent(id).appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    // Chapter IDs also arrive from other devices. Never interpret them as paths.
    private static func safeChapter(_ key: String) -> Bool {
        !key.isEmpty && key != "." && key != ".." &&
            key.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)
                .union(CharacterSet(charactersIn: "/\\:"))) == nil
    }

    func bookManifest(_ id: String) -> BookManifest? { decode(id, "manifest.json") }

    func bookChapter(_ id: String, chapterId: String) -> BookChapterContent? {
        guard Self.safeChapter(chapterId) else { return nil }
        return decode(id, "chapters/\(chapterId).json")
    }

    func bookCoverImageData(_ id: String) -> Data? { read(id, "cover.jpg") ?? read(id, "cover.png") }
    func bookMap(_ id: String) -> BookMapData? { decode(id, "book-map.json") }

    // Stage a complete replacement beside the original. A failed download or
    // low disk space must leave a readable book and its sync base together.
    private func replaceBook(_ id: String, writeFiles: (String) throws -> Void) throws {
        let fm = FileManager.default
        let temporary = UUID().uuidString
        let staging = folder.appendingPathComponent(temporary, isDirectory: true)
        let original = folder.appendingPathComponent(id, isDirectory: true)
        let exists = fm.fileExists(atPath: original.path)
        defer { try? fm.removeItem(at: staging) }
        if exists { try fm.copyItem(at: original, to: staging) }
        try writeFiles(temporary)
        if exists { _ = try fm.replaceItemAt(original, withItemAt: staging) }
        else { try fm.moveItem(at: staging, to: original) }
    }

    private func storeManifest(_ manifest: BookManifest, chapters: [String: BookChapterContent], in id: String) throws {
        guard manifest.v == 1, manifest.kind == .book, !manifest.chapters.isEmpty,
              manifest.meta.chapterCount == manifest.chapters.count else { throw CocoaError(.fileReadCorruptFile) }
        var active = Set<String>()
        for (index, entry) in manifest.chapters.enumerated() {
            guard entry.index == index, entry.words >= 0, Self.safeChapter(entry.id),
                  active.insert(entry.id.lowercased()).inserted,
                  let chapter = chapters[entry.id] ?? bookChapter(id, chapterId: entry.id),
                  chapter.v == 1, chapter.chapterId == entry.id, chapter.index == index,
                  chapter.bookUrl == manifest.meta.url, !chapter.blocks.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            if chapters[entry.id] != nil {
                try write(JSONEncoder().encode(chapter), id, "chapters/\(entry.id).json")
            }
        }
        for old in bookManifest(id)?.chapters ?? [] where !active.contains(old.id.lowercased()) && Self.safeChapter(old.id) {
            try discard(id, "chapters/\(old.id).json")
            try discard(id, "notes/\(old.id).json")
        }
        try discard(id, "cover.jpg")
        try discard(id, "cover.png")
        if let cover = manifest.meta.cover, let comma = cover.firstIndex(of: ","),
           let bytes = Data(base64Encoded: String(cover[cover.index(after: comma)...])), !bytes.isEmpty {
            let name = cover.lowercased().hasPrefix("data:image/png") ? "cover.png" : "cover.jpg"
            try write(bytes, id, name)
        }
        try write(JSONEncoder().encode(manifest), id, "manifest.json")
    }

    /// Saves a book under its own address or, given the link it was found at,
    /// in that link's place: under its id and in its folder.
    @discardableResult
    func saveBook(manifest: BookManifest, chapters: [BookChapterContent], bookMap: BookMapData? = nil, replacing: Bool = false,
                  over placeholder: ArticleRecord? = nil) throws -> ArticleRecord {
        guard let url = URL(string: manifest.meta.url), ["https", "http"].contains(url.scheme?.lowercased()),
              url.host != nil, url.user == nil, url.password == nil,
              chapters.count == manifest.chapters.count,
              Set(manifest.chapters.map(\.id)) == Set(chapters.map(\.chapterId)) else { throw CocoaError(.fileReadCorruptFile) }
        var book = ArticleRecord.bookPlaceholder(from: manifest)
        if let placeholder {
            // The manifest's address can be written differently (Canonical.syncURL).
            book.id = placeholder.id
            book.url = placeholder.url
        }
        let id = book.id
        guard placeholder != nil ? record(id)?.isBook == false : !working.contains(id) && record(id)?.isBook != false else {
            throw CocoaError(.fileWriteFileExists)
        }
        let previous = bookManifest(id)
        let bodies = Dictionary(chapters.map { ($0.chapterId, $0) }, uniquingKeysWith: { a, _ in a })
        try replaceBook(id) { stage in
            if replacing {
                for path in ["notes", "book-map.json", "position.json", "chapter-progress.json", "highlights.json", "book-mode.json", "chat.json"] {
                    try discard(stage, path)
                }
            }
            if placeholder != nil {
                // What a link or the preview of an article leaves behind.
                for path in ["page.html", "article.json", "notes.json", "highlights.json", "position.json", "chat.json", "sync.json"] {
                    try discard(stage, path)
                }
            }
            try storeManifest(manifest, chapters: bodies, in: stage)
            var changed = previous?.chapters.map(\.id) != manifest.chapters.map(\.id)
            for chapter in chapters where bookChapter(id, chapterId: chapter.chapterId) != chapter {
                try discard(stage, "notes/\(chapter.chapterId).json")
                changed = true
            }
            if let bookMap { try write(JSONEncoder().encode(bookMap), stage, "book-map.json") }
            else if changed { try discard(stage, "book-map.json") }
            var sync = json(stage, "sync.json") ?? [:]
            sync["manifestDirty"] = true
            if replacing { sync["resetAt"] = book.addedAt.timeIntervalSince1970 * 1000 }
            try write(JSONSerialization.data(withJSONObject: sync), stage, "sync.json")
            if replacing || json(id, "book-mode.json") == nil {
                let mode: [String: Any] = ["value": manifest.meta.bookMode.rawValue, "at": book.addedAt.timeIntervalSince1970 * 1000]
                try write(JSONSerialization.data(withJSONObject: mode), stage, "book-mode.json")
            }
        }
        reclaim(id)
        clearSyncRemoval(url)
        if replacing || placeholder != nil { stopAsking(about: id) }
        if !replacing, let prior = record(id) { book.addedAt = prior.addedAt }
        book.hasCover = bookCoverImageData(id) != nil
        book.hasBookMap = self.bookMap(id) != nil
        book.bookMode = bookMode(id)
        if let place = position(id) { restoreBookPosition(&book, manifest: manifest, place: place) }
        // In one change, so an open reader goes straight from the link to the book.
        if let index = articles.firstIndex(where: { $0.id == id }) { articles[index] = book } else { articles.append(book) }
        saveNow()
        LibrarySync.shared.schedule()
        return book
    }

    func saveBookMap(_ id: String, _ map: BookMapData) {
        guard record(id)?.isBook == true else { return }
        do {
            try write(JSONEncoder().encode(map), id, "book-map.json")
            update(id) { $0.hasBookMap = true }
            LibrarySync.shared.schedule()
        } catch { log.error("Couldn’t save book map: \(error.localizedDescription)") }
    }

    func chapterNotes(_ id: String, chapterId: String) -> Any? {
        guard Self.safeChapter(chapterId) else { return nil }
        return json(id, "notes/\(chapterId).json")
    }

    func saveChapterNotes(_ id: String, chapterId: String, notes: Any) {
        guard Self.safeChapter(chapterId), record(id)?.isBook == true, JSONSerialization.isValidJSONObject(notes) else { return }
        do {
            let path = "notes/\(chapterId).json"
            try write(localNoteData(notes, id, path), id, path)
            LibrarySync.shared.schedule()
        } catch { log.error("Couldn’t save chapter notes: \(error.localizedDescription)") }
    }

    /// A book that goes or changes takes its map and chat under way with it.
    private func stopAsking(about id: String) {
        BookMapRunner.shared.cancel(bookID: id)
        BookChatSession.forget(id)
    }

    func bookChat(_ id: String) -> BookChatThread { decode(id, "chat.json") ?? BookChatThread() }

    func saveBookChat(_ id: String, _ thread: BookChatThread) {
        guard record(id) != nil else { return }
        do { try write(JSONEncoder().encode(thread), id, "chat.json") }
        catch { log.error("Couldn’t save book chat: \(error.localizedDescription)") }
    }

    func clearBookChat(_ id: String) {
        do { try discard(id, "chat.json") }
        catch { log.error("Couldn’t clear book chat: \(error.localizedDescription)") }
    }

    func chapterProgress(_ id: String) -> [String: ChapterProgressState] { decode(id, "chapter-progress.json") ?? [:] }

    func saveChapterProgress(_ id: String, chapterId: String, ratio: Double, finished: Bool, lens: String?) {
        guard record(id)?.isBook == true, Self.safeChapter(chapterId), ratio.isFinite else { return }
        var progress = chapterProgress(id)
        progress[chapterId] = ChapterProgressState(ratio: min(1, max(0, ratio)), finished: finished,
            lens: lens ?? progress[chapterId]?.lens, at: Date().timeIntervalSince1970 * 1000)
        do {
            try write(JSONEncoder().encode(progress), id, "chapter-progress.json")
            LibrarySync.shared.schedule()
        } catch { log.error("Couldn’t save chapter progress: \(error.localizedDescription)") }
    }

    private func restoreBookPosition(_ book: inout ArticleRecord, manifest: BookManifest, place: [String: Any]) {
        guard let chapter = manifest.chapters.first(where: { $0.id == place["chapter"] as? String }),
              let ratio = place["ratio"] as? Double else { return }
        book.currentChapterIndex = chapter.index
        book.currentChapterTitle = chapter.title
        let progress = place["bookRatio"] as? Double ?? manifest.ratio(index: chapter.index, through: ratio)
        book.progress = min(1, max(0, progress))
        if let at = place["at"] as? Double { book.openedAt = Date(timeIntervalSince1970: at / 1000) }
        book.finishedAt = chapter.index == manifest.chapters.count - 1 && ratio > ArticleRecord.end ? book.openedAt : nil
    }

    func saveBookPosition(_ id: String, chapterId: String, chapterIndex: Int, n: Int?, letter: Int?, ratio: Double) {
        guard record(id)?.isBook == true, let manifest = bookManifest(id), ratio.isFinite,
              manifest.chapters.indices.contains(chapterIndex), manifest.chapters[chapterIndex].id == chapterId else { return }
        let ratio = min(1, max(0, ratio))
        var place: [String: Any] = ["chapter": chapterId, "chapterIndex": chapterIndex, "ratio": ratio,
            "bookRatio": manifest.ratio(index: chapterIndex, through: ratio), "at": Date().timeIntervalSince1970 * 1000]
        if let n { place["n"] = n }
        if let letter { place["letter"] = letter }
        do {
            try write(JSONSerialization.data(withJSONObject: place), id, "position.json")
            update(id) { restoreBookPosition(&$0, manifest: manifest, place: place) }
            saveChapterProgress(id, chapterId: chapterId, ratio: ratio, finished: ratio > ArticleRecord.end, lens: nil)
        } catch { log.error("Couldn’t save book position: \(error.localizedDescription)") }
    }

    func bookMode(_ id: String) -> BookMode {
        if let mode = json(id, "book-mode.json")?["value"] as? String, let value = BookMode(rawValue: mode) { return value }
        return bookMap(id)?.synthesis.bookMode ?? bookManifest(id)?.meta.bookMode ?? .nonfiction
    }

    func setBookMode(_ id: String, _ mode: BookMode) {
        guard record(id)?.isBook == true else { return }
        let data: [String: Any] = ["value": mode.rawValue, "at": Date().timeIntervalSince1970 * 1000]
        do {
            try write(JSONSerialization.data(withJSONObject: data), id, "book-mode.json")
            update(id) { $0.bookMode = mode }
            LibrarySync.shared.schedule()
        } catch { log.error("Couldn’t save book mode: \(error.localizedDescription)") }
    }
}

private extension BookManifest {
    func matchesContents(of other: BookManifest) -> Bool {
        chapters.count == other.chapters.count && zip(chapters, other.chapters).allSatisfy { a, b in
            if let fingerprint = a.fingerprint, !fingerprint.isEmpty { return fingerprint == b.fingerprint }
            return a.body != nil && a.body == b.body
        }
    }
}

extension BookManifest {
    /// How far through the book a place in one of its chapters is.
    func ratio(index: Int, through fraction: Double) -> Double {
        let total = chapters.reduce(0.0) { $0 + Double($1.words) }
        guard total > 0 else { return 0 }
        let before = chapters.prefix(index).reduce(0.0) { $0 + Double($1.words) }
        return (before + fraction * Double(chapters[index].words)) / total
    }
}

extension Library {
    // On first pairing the shared URL belongs to the remote book. Save an
    // independent local edition, including private annotations, before swapping.
    private func preserveLocalBook(_ id: String) throws {
        guard var manifest = bookManifest(id), var copy = record(id) else { throw CocoaError(.fileReadCorruptFile) }
        copy.url = try alternativeURL(for: manifest, reuseMatching: false)
        copy.id = ArticleRecord.id(for: copy.url)
        manifest.meta.url = copy.url.absoluteString
        try replaceBook(copy.id) { stage in
            try FileManager.default.copyItem(at: folder.appendingPathComponent(id), to: folder.appendingPathComponent(stage))
            try discard(stage, "sync.json")
            for i in manifest.chapters.indices {
                let key = manifest.chapters[i].id
                guard var body = bookChapter(id, chapterId: key) else { throw CocoaError(.fileReadCorruptFile) }
                body.bookUrl = manifest.meta.url
                manifest.chapters[i].body = nil
                try write(JSONEncoder().encode(body), stage, "chapters/\(key).json")
            }
            try write(JSONEncoder().encode(manifest), stage, "manifest.json")
        }
        articles.append(copy)
        clearSyncRemoval(copy.url)
        saveNow()
        LibrarySync.shared.schedule()
    }

    private func applyBookSync(_ change: [String: Any], item: [String: Any], url: URL, id: String, unpairedBook: Bool) throws -> Bool {
        func decoded<T: Decodable>(_ value: Any) throws -> T {
            guard JSONSerialization.isValidJSONObject(value) else { throw CocoaError(.fileReadCorruptFile) }
            return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: value))
        }
        var replacement = change["manifest"] as? [String: Any]
        // The shared validator permits older blobs without display defaults,
        // chapter matter or a footnotes dictionary.
        if var meta = replacement?["meta"] as? [String: Any], let toc = replacement?["chapters"] as? [[String: Any]] {
            meta["siteName"] = meta["siteName"] ?? "Book"
            meta["lang"] = meta["lang"] ?? "en"
            meta["dir"] = meta["dir"] ?? "ltr"
            replacement?["meta"] = meta
            replacement?["chapters"] = toc.map { $0.merging(["matter": "body"]) { old, _ in old } }
        }
        guard let manifest: BookManifest = try replacement.map({ try decoded($0) }) ?? bookManifest(id),
              manifest.meta.url == (change["url"] as? String ?? url.absoluteString),
              let highlights = change["highlights"] as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
        let downloaded = change["chapters"] as? [String: [String: Any]] ?? [:]
        let chapters: [String: BookChapterContent] = try downloaded.mapValues { chapter in
            try decoded(chapter.merging(["matter": "body", "footnotes": [String: Any]()]) { old, _ in old })
        }
        let saved = json(id, "sync.json")
        let localDirty = saved?["manifestDirty"] as? Bool == true
        let collision = (unpairedBook || localDirty) && replacement != nil && bookManifest(id)?.matchesContents(of: manifest) != true
        let previousReset = saved?["resetAt"] as? Double ?? (saved?["item"] as? [String: Any])?["resetAt"] as? Double ?? 0
        let reset = max(collision ? 0 : previousReset, item["resetAt"] as? Double ?? 0)
        let resetting = collision || reset > previousReset
        func fresh(_ value: Any?) -> Bool {
            guard let fields = value as? [String: Any] else { return false }
            return reset == 0 || (fields["at"] as? Double ?? 0) >= reset
        }
        var item = item
        if reset > 0 { item["resetAt"] = reset }
        if reset > 0, item["position"] != nil, !fresh(item["position"]) { item["position"] = NSNull() }
        if !fresh(item["bookMap"]) { item["bookMap"] = nil }
        if reset > 0 {
            for key in ["chapterProgress", "chapterNotes"] {
                if let entries = item[key] as? [String: Any] {
                    item[key] = entries.filter { fresh($0.value) }
                }
            }
        }
        let progress: [String: ChapterProgressState] = try decoded(item["chapterProgress"] ?? [:])
        let pointers = item["chapterNotes"] as? [String: Any] ?? [:]
        let notes = change["chapterNotes"] as? [String: Any] ?? [:]
        let place = item["position"] as? [String: Any]
        let previousAt = position(id)?["at"] as? Double
        var book = ArticleRecord.bookPlaceholder(from: manifest)
        book.url = url
        book.id = id
        if let added = item["added"] as? Double { book.addedAt = Date(timeIntervalSince1970: added / 1000) }

        func apply(to target: String) throws {
            if replacement != nil || !chapters.isEmpty {
                try storeManifest(manifest, chapters: chapters, in: target)
                try discard(target, "article.json")
                try discard(target, "notes.json")
            }
            // On an upload the server returns pointers without repeating
            // the bytes. Check the local clocks before retaining those files.
            let cached = resetting && !collision ? record(id).map(syncRow) : nil
            let cachedNotes = cached?["chapterNotesMeta"] as? [String: Any]
            if fresh(item["bookMap"]), let raw = change["bookMap"] as? [String: Any] {
                // The shared adapter has validated the envelope. Retain any
                // extra analysis fields from a newer reader when re-pairing.
                try write(JSONSerialization.data(withJSONObject: raw), target, "book-map.json")
            } else if item["bookMap"] == nil || resetting && !fresh(cached?["bookMapMeta"]) {
                try discard(target, "book-map.json")
            }
            for chapter in manifest.chapters where Self.safeChapter(chapter.id) {
                let path = "notes/\(chapter.id).json"
                if pointers[chapter.id] != nil, let note = notes[chapter.id] as? [String: Any] {
                    try write(JSONSerialization.data(withJSONObject: note), target, path)
                } else if pointers[chapter.id] == nil || resetting && !fresh(cachedNotes?[chapter.id]) {
                    try discard(target, path)
                }
            }
            try write(JSONEncoder().encode(progress), target, "chapter-progress.json")
            if let mode = item["bookMode"] as? [String: Any] {
                try write(JSONSerialization.data(withJSONObject: mode), target, "book-mode.json")
            } else { try discard(target, "book-mode.json") }
            if let place {
                try write(JSONSerialization.data(withJSONObject: place), target, "position.json")
                restoreBookPosition(&book, manifest: manifest, place: place)
            } else { try discard(target, "position.json") }
            try write(JSONSerialization.data(withJSONObject: highlights), target, "highlights.json")
            var sync: [String: Any] = ["session": syncSession, "item": item]
            sync["resetAt"] = item["resetAt"]
            sync["mapCreatedAt"] = json(target, "book-map.json")?["createdAt"]
            // The chat is about the edition it cites; a kept local copy keeps it.
            if resetting { try discard(target, "chat.json") }
            try write(JSONSerialization.data(withJSONObject: sync), target, "sync.json")
            if collision { try preserveLocalBook(id) }
        }
        if resetting || replacement != nil || !chapters.isEmpty { try replaceBook(id, writeFiles: apply) }
        else { try apply(to: id) }
        if resetting { stopAsking(about: id) }
        book.hasBookMap = bookMap(id) != nil
        book.hasCover = bookCoverImageData(id) != nil
        book.bookMode = bookMode(id)
        if let index = articles.firstIndex(where: { $0.id == id }) { articles[index] = book }
        else { articles.append(book) }
        clearSyncRemoval(url)
        saveNow()
        if let reader = LibrarySync.shared.reader, reader.articleID == id {
            if resetting {
                reader.invalidateEdition()
                return true
            }
            var command: [String: Any] = ["articleID": id, "highlights": highlights]
            if previousAt != place?["at"] as? Double { command["position"] = place }
            reader.send("synced", command)
        }
        return true
    }
}

// MARK: Book search and export

extension Library {
    func bookHighlights(_ id: String) -> [BookHighlightRecord] {
        guard let manifest = bookManifest(id) else { return [] }
        let indices = Dictionary(manifest.chapters.map { ($0.id, $0.index) }, uniquingKeysWith: { first, _ in first })
        let marks: [BookHighlightRecord] = highlights(id).enumerated().compactMap { offset, mark in
            guard let chapter = mark["chapter"] as? String, indices[chapter] != nil, mark["removed"] as? Bool != true else { return nil }
            let sentence = (mark["parts"] as? [[String: Any]])?.first?["n"] as? Int
            return BookHighlightRecord(id: mark["id"] as? String ?? "\(chapter)-\(offset)", chapter: chapter,
                color: mark["color"] as? String ?? "yellow", quote: mark["quote"] as? String, note: mark["note"] as? String,
                sentenceN: sentence, at: mark["at"] as? Double ?? 0)
        }
        return marks.sorted {
            (indices[$0.chapter] ?? 0, $0.sentenceN ?? 0, $0.at) < (indices[$1.chapter] ?? 0, $1.sentenceN ?? 0, $1.at)
        }
    }

    /// The reader's marks in an article, in the order they come in it.
    func articleHighlights(_ id: String) -> [BookHighlightRecord] {
        guard record(id)?.isBook == false else { return [] }
        let marks = highlights(id).enumerated().compactMap { offset, mark -> BookHighlightRecord? in
            guard mark["removed"] as? Bool != true else { return nil }
            return BookHighlightRecord(id: mark["id"] as? String ?? "mark-\(offset)", chapter: "",
                color: mark["color"] as? String ?? "yellow", quote: mark["quote"] as? String, note: mark["note"] as? String,
                sentenceN: (mark["parts"] as? [[String: Any]])?.first?["n"] as? Int, at: mark["at"] as? Double ?? 0)
        }
        return marks.sorted { ($0.sentenceN ?? 0, $0.at) < ($1.sentenceN ?? 0, $1.at) }
    }

    /// A paragraph of a book, with the number of sentences before it in its chapter.
    private struct Passage {
        let entry: BookChapterEntry, id: String, text: String, folded: [UInt8]?, sentences: Int
    }

    private func passages(_ id: String) -> [Passage] {
        // Each file is written by renaming a new one into place, which gives
        // the manifest a new file and moves the time of the chapters' folder.
        let files = ["manifest.json", "chapters"]
        let stamp = files.compactMap { name -> [Int]? in
            var info = stat()
            guard stat(folder.appendingPathComponent(id).appendingPathComponent(name).path, &info) == 0 else { return nil }
            return [Int(info.st_ino), info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec, info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
        }
        var whole = stamp.count == files.count
        if whole, let searched, searched.id == id, searched.stamp == stamp { return searched.passages }
        // Kept only once all of it is read. A file that fails to open can look
        // the same when it opens again, so the next search has to try it.
        searched = nil
        guard let manifest = bookManifest(id) else { return [] }
        var passages: [Passage] = []
        for entry in manifest.chapters {
            guard let chapter = bookChapter(id, chapterId: entry.id) else { whole = false; continue }
            var number = 0
            for (index, block) in chapter.blocks.enumerated() {
                for (part, text) in BookText.searchableParagraphs(block).enumerated() {
                    passages.append(Passage(entry: entry, id: "\(entry.id):\(index):\(part)", text: text, folded: BookText.folded(text), sentences: number))
                    text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .substringNotRequired]) { _, _, _, _ in number += 1 }
                }
            }
        }
        if whole { searched = (id, stamp, passages) }
        return passages
    }

    func searchBook(_ id: String, query: String) -> [BookSearchHit] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        let folded = BookText.folded(term)
        return passages(id).compactMap { passage in
            let text = passage.text, entry = passage.entry
            if let folded, !folded.isEmpty, let bytes = passage.folded, memmem(bytes, bytes.count, folded, folded.count) == nil { return nil }
            guard let match = BookText.match(term, in: text) else { return nil }
            var number = passage.sentences, sentence = number + 1
            text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .substringNotRequired]) { _, range, _, _ in
                number += 1
                if range.contains(match.lowerBound) { sentence = number }
            }
            return BookSearchHit(id: passage.id, chapterId: entry.id, chapterIndex: entry.index,
                chapterTitle: entry.title, sentenceN: sentence, snippet: BookText.snippet(text, around: match))
        }
    }

    private func sectionNotes(_ id: String, chapterId: String) -> [String] {
        guard let saved = chapterNotes(id, chapterId: chapterId) as? [String: Any] else { return [] }
        let notes = saved["notes"] as? [String: Any] ?? saved
        func line(_ value: Any?) -> String {
            (value as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let sections = notes["sections"] as? [String: Any] ?? [:]
        let values = notes["sections"] as? [Any] ?? sections.keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }.compactMap { sections[$0] }
        var bullets = values.compactMap { value -> String? in
            let summary = line((value as? [String: Any])?["summary"] ?? value)
            return summary.isEmpty ? nil : "- \(summary)"
        }
        for part in notes["chapters"] as? [[String: Any]] ?? [] {
            let title = line(part["title"])
            let summary = line(part["summary"])
            if !summary.isEmpty { bullets.append(title.isEmpty ? "- \(summary)" : "- **\(title)** — \(summary)") }
        }
        return bullets
    }

    func exportBookObsidianMarkdown(_ id: String) -> String {
        guard let manifest = bookManifest(id) else { return "" }
        let meta = manifest.meta
        func quoted(_ value: String) -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            return String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self)
        }
        var lines = ["---", "kind: book", "title: \(quoted(meta.title))", "author: \(quoted(meta.byline ?? ""))",
            "source: \(quoted(meta.url))", "publisher: \(quoted(meta.publisher ?? ""))",
            "published: \(quoted(meta.published ?? ""))", "bookMode: \(bookMode(id).rawValue)",
            "chapters: \(manifest.chapters.count)", "words: \(meta.words)", "tags: [spine, book]", "---", "", "# \(meta.title)"]
        let map = bookMap(id)
        if let synthesis = map?.synthesis {
            lines += ["", "## Book Spine", "", "### Thesis", "", synthesis.thesis, "", "### Arc", "", synthesis.arc]
            if !synthesis.coreConcepts.isEmpty {
                lines += ["", "### Core concepts", ""]
                for concept in synthesis.coreConcepts { lines.append("- **\(concept.name)** — \(concept.summary)") }
            }
            if !synthesis.tensionsAndLimits.isEmpty {
                lines += ["", "### Tensions and limits", ""] + synthesis.tensionsAndLimits.map { "- \($0)" }
            }
            lines += ["", "### Reading paths", ""]
            for path in [synthesis.readingPaths.fastPath, synthesis.readingPaths.deepPath] {
                lines.append("- **\(path.minutes) min** — \(path.note)")
            }
        }
        let marks = Dictionary(grouping: bookHighlights(id), by: \.chapter)
        lines += ["", "## Chapters"]
        for entry in manifest.chapters {
            lines += ["", "### \(entry.title)", ""]
            if let digest = map?.chapters[entry.id] {
                lines += [digest.summary, "", "**\(digest.recommendedLens.capitalized)** — \(digest.recommendedWhy)", ""]
                lines += digest.keyClaims.map { "- \($0)" }
                lines += digest.keyTerms.map { "- **\($0.term)** — \($0.definition)" }
            }
            let sections = sectionNotes(id, chapterId: entry.id)
            if !sections.isEmpty { lines += ["", "#### Section notes", ""] + sections }
            if let highlights = marks[entry.id] {
                lines += ["", "#### Highlights and margin notes"]
                for mark in highlights {
                    if let quote = mark.quote { lines += ["", "> " + quote.replacingOccurrences(of: "\n", with: "\n> ")] }
                    if let note = mark.note { lines += ["", note] }
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
