import Foundation
import Observation
import OSLog

let log = Logger(subsystem: "com.cnxluc.spine", category: "app")

/// Every article the reader has saved, newest activity first. Each one has a
/// folder in the app group:
///
///   Articles/index.json            the records the list shows
///   Articles/<id>/article.json     the article as the reader rebuilt it
///   Articles/<id>/page.html        the page it came from, when shared from Safari
///   Articles/<id>/notes.json       ChatGPT's notes, in the extension's shape
///   Articles/<id>/highlights.json  the reader’s own highlights
///   Articles/<id>/position.json    where the reader left off
@Observable
final class Library {
    static let shared = Library()

    private(set) var articles: [ArticleRecord] = []
    /// Articles being fetched and read for their article right now.
    private(set) var working: Set<String> = []
    /// Articles shared again while Spine was looking for their article: it
    /// looks once more, on the page that came, when that look ends.
    private var again: Set<String> = []

    private let folder = AppGroup.library
    private var saveTask: Task<Void, Never>?

    private init() {
        load()
    }

    // MARK: Lists

    /// Newest activity first, with previews read as far as they go after the
    /// rest: reading one to its end put it at the top of To read, above the
    /// pieces still to read (LibraryJourney).
    var reading: [ArticleRecord] { Self.unreadFirst(sorted.filter { !$0.isFinished }) }
    var finished: [ArticleRecord] { sorted.filter(\.isFinished).sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) } }

    /// The piece to pick up again: the one opened most recently that's partly read.
    var current: ArticleRecord? {
        articles
            .filter { $0.inProgress && $0.state == .ready }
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

    // MARK: Adding

    /// Adds an article, or brings it back to the top if it's already here, and
    /// starts finding its article. page is the HTML as shared from Safari.
    @discardableResult
    func add(url: URL, title: String? = nil, page: String? = nil) -> ArticleRecord {
        let id = ArticleRecord.id(for: url)
        reclaim(id)
        clearSyncRemoval(url)
        if let page { try? write(Data(page.utf8), id, "page.html") }
        if let index = articles.firstIndex(where: { $0.id == id }) {
            articles[index].addedAt = Date()
            if articles[index].state == .failed { articles[index].state = .finding }
            let record = articles[index]
            saveSoon()
            if record.state != .ready || page != nil { find(id) }
            return record
        }
        let record = ArticleRecord.placeholder(for: url, title: title)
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

    /// Picks up what the share extension saved.
    func importInbox() {
        for item in Inbox.waiting() {
            add(url: item.url, title: item.title, page: Inbox.page(for: item))
            Inbox.remove(item)
        }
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
        guard let record = record(id) else { return }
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
                let shared = read(id, "page.html").map { String(decoding: $0, as: UTF8.self) }
                var content: ArticleContent?
                var refused = false
                if let shared {
                    content = try await Extractor.shared.extract(html: shared, url: record.url)
                }
                if content == nil {
                    var address = record.url
                    var page: Fetcher.Page?
                    // What kept the fetch from the page, when nothing answered it.
                    var unreachable: Error?
                    // The address is gone or isn't a web page, so rendering it can't help.
                    var gone = false
                    do {
                        page = try await Fetcher.page(for: record.url)
                    } catch FetchError.status(let code) where [401, 402, 403, 429].contains(code) || code >= 500 {
                        // Bot walls, like Cloudflare's, and rate limits turn a
                        // plain request away but often let a browser in: the
                        // renderer below is one. Of 101 real articles tried on
                        // 3 December 2026, 15 were refused this way (403, 402,
                        // 429) and the renderer found 7 of them in full.
                        log.notice("The site refused the fetch (\(code)), rendering instead")
                        // Safari got in already, and its page had no article.
                        refused = shared == nil
                    } catch let error as FetchError where shared == nil {
                        throw error
                    } catch let error as FetchError {
                        // Any other answer: a 404 or 410, another error, a PDF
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
                    if let page {
                        address = page.url
                        content = try await Extractor.shared.extract(html: page.html, url: page.url)
                    }
                    // Pages that build their article with scripts: let them run.
                    if content == nil, !gone {
                        if let rendered = try? await Renderer.shared.render(address) {
                            content = try await Extractor.shared.extract(html: rendered, url: address)
                        } else if let unreachable, shared == nil {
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
                    update(id) {
                        $0.state = .failed
                        $0.failure = refused
                            ? "This site didn’t let Spine in. Open the article in Safari, then share it to Spine."
                            : "Spine couldn’t find an article on this page."
                        $0.failureKind = refused ? .unreadable : .noArticle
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
        case FetchError.unsupported, FetchError.status(404), FetchError.status(410):
            // A PDF, or a page that's gone: trying again finds the same.
            return (description ?? "Spine can’t read this link.", .unreadable)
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
        finishRemoving()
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

    func saveNotes(_ id: String, _ notes: Any, supercut: Int?, outline: Int?) {
        guard JSONSerialization.isValidJSONObject(notes),
              let data = try? JSONSerialization.data(withJSONObject: notes) else { return }
        try? write(data, id, "notes.json")
        update(id) {
            $0.hasNotes = true
            $0.supercutMinutes = supercut
            $0.outlineMinutes = outline
        }
    }

    func highlights(_ id: String) -> [[String: Any]] {
        read(id, "highlights.json").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
    }

    func saveHighlights(_ id: String, _ items: [[String: Any]]) throws {
        try write(JSONSerialization.data(withJSONObject: items), id, "highlights.json")
        LibrarySync.shared.schedule()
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
        let directory = folder.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: The index

    private var indexURL: URL { folder.appendingPathComponent("index.json") }

    private func load() {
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
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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

    private func syncRow(_ record: ArticleRecord) -> [String: Any] {
        let id = record.id
        let added = record.addedAt.timeIntervalSince1970 * 1000
        let file = folder.appendingPathComponent(id).appendingPathComponent("highlights.json")
        let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let marksAt = (modified?.timeIntervalSince1970 ?? 0) * 1000
        var place = position(id)
        let at = ((place?["at"] as? Double) ?? record.openedAt?.timeIntervalSince1970 ?? 0) * 1000
        if place != nil { place?["at"] = at }
        if place == nil, record.isFinished { place = ["ratio": 1, "at": (record.finishedAt ?? record.addedAt).timeIntervalSince1970 * 1000] }
        var row: [String: Any] = [
            "url": record.url.absoluteString, "added": added, "preview": record.isPreview,
            "highlights": highlights(id), "marksAt": marksAt, "revision": "\(added)/\(marksAt)/\(at)/\(record.isPreview)"
        ]
        if let place { row["position"] = place }
        if let data = read(id, "sync.json"),
           let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           saved["session"] as? String == syncSession { row["base"] = saved["item"] }
        return row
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
        if item["removed"] != nil {
            if existing != nil {
                articles.removeAll { $0.id == id }
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(id, isDirectory: true))
                saveNow()
            }
            clearSyncRemoval(url)
            return true
        }

        var record = existing ?? ArticleRecord.placeholder(for: url, title: nil)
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
        if let reader = LibrarySync.shared.reader, reader.articleID == id { reader.send("synced", command) }
        return true
    }
}
