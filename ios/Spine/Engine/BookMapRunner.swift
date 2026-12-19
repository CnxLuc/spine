import Foundation
import Observation
import UIKit

struct BookAnalysisAccess {
    let signedIn: Bool
    let planRefused: Bool
    let consent: Bool
    let bookMapConsent: Bool
    let autoRead: Bool

    static var current: Self {
        Self(signedIn: ChatGPTAccount.shared.signedIn, planRefused: ChatGPTAccount.shared.planRefused,
             consent: AppGroup.defaults.bool(forKey: "consent"),
             bookMapConsent: AppGroup.defaults.bool(forKey: "bookMapConsent"), autoRead: ReaderSettings.shared.autoRead)
    }

    var canRead: Bool { signedIn && !planRefused && consent }
    var canMap: Bool { canRead && bookMapConsent }
    var canStartAutomatically: Bool { canMap && autoRead }
}

@Observable
final class BookMapRunner {
    static let shared = BookMapRunner()

    enum State: Equatable {
        case idle, digesting(completed: Int, total: Int), synthesizing, ready, failed(String)
    }

    private(set) var states: [String: State] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var background: [String: UIBackgroundTaskIdentifier] = [:]
    private let library: Library
    private let ask: (String, String) async throws -> ChatGPTClient.Reply

    init(library: Library = .shared, ask: @escaping (String, String) async throws -> ChatGPTClient.Reply = { kind, user in
        let access = BookAnalysisAccess.current
        guard kind == "book-recap" ? access.canRead : access.canMap else {
            throw ReadError(code: "consent", message: "Allow Spine to send text to ChatGPT in Settings first.")
        }
        return try await ChatGPTClient.read(kind: kind, user: user, onDelta: { _ in })
    }) {
        self.library = library
        self.ask = ask
    }

    func state(for bookID: String) -> State {
        states[bookID] ?? (library.record(bookID)?.hasBookMap == true ? .ready : .idle)
    }

    func startAutomatically(bookID: String) {
        guard BookAnalysisAccess.current.canStartAutomatically, state(for: bookID) == .idle else { return }
        start(bookID: bookID)
    }

    func start(bookID: String, force: Bool = false) {
        if force { cancel(bookID: bookID) }
        guard tasks[bookID] == nil else { return }
        if !force, library.bookMap(bookID) != nil {
            states[bookID] = .ready
            return
        }
        guard let manifest = library.bookManifest(bookID) else {
            states[bookID] = .failed("The book is missing.")
            return
        }
        let mode = library.bookMode(bookID)
        states[bookID] = .digesting(completed: 0, total: manifest.chapters.count)
        background[bookID] = UIApplication.shared.beginBackgroundTask(withName: "Book Map") { [weak self] in
            self?.cancel(bookID: bookID)
        }
        tasks[bookID] = Task {
            guard !Task.isCancelled else { return }
            do {
                let map = try await build(bookID: bookID, manifest: manifest, mode: mode, automatic: !force)
                try Task.checkCancellation()
                guard library.record(bookID)?.isBook == true, library.bookMode(bookID) == mode,
                      library.bookManifest(bookID)?.sameText(as: manifest) == true else {
                    throw ReadError(code: "book", message: "The book changed. Start the map again.")
                }
                library.saveBookMap(bookID, map)
                states[bookID] = library.bookMap(bookID) == map ? .ready : .failed("Couldn’t save the book map.")
            } catch {
                // A cancelled run may already have been replaced by a new one.
                guard !Task.isCancelled else { return }
                states[bookID] = .failed(error.localizedDescription)
            }
            finish(bookID)
        }
    }

    private func finish(_ id: String) {
        tasks[id] = nil
        if let task = background.removeValue(forKey: id), task != .invalid { UIApplication.shared.endBackgroundTask(task) }
    }

    func cancel(bookID: String) {
        tasks[bookID]?.cancel()
        finish(bookID)
        states[bookID] = .idle
    }

    private struct Batch: Decodable { let digests: [BookChapterDigest] }
    private struct RecapReply: Decodable {
        var headline: String
        var recap: String
        var lastThread: String
        var entities: [BookRecapEntity]
    }

    private func build(bookID: String, manifest: BookManifest, mode: BookMode, automatic: Bool) async throws -> BookMapData {
        func request(_ kind: String, _ lines: [String]) async throws -> ChatGPTClient.Reply {
            try Task.checkCancellation()
            if automatic && !ReaderSettings.shared.autoRead {
                throw ReadError(code: "paused", message: "Automatic reading is off.")
            }
            return try await ask(kind, lines.joined(separator: "\n\n"))
        }
        let batches = BookPrompt.batches(manifest.chapters, mode: mode)
        let targets = batches.flatMap { $0 }
        guard !targets.isEmpty else { throw ReadError(code: "book", message: "No chapters to map.") }
        let ids = Set(targets.map(\.id))
        var digests: [BookChapterDigest] = []
        var prior: [[String: Any]] = []
        func digest(_ batch: [BookChapterEntry]) async throws -> [BookChapterDigest] {
            try Task.checkCancellation()
            let end = mode == .fiction ? batch[0].index + 1 : manifest.chapters.count
            var lines = try BookPrompt.overview(manifest, mode: mode, through: end)
            lines.append("Earlier chapters: " + (try BookPrompt.json(prior)))
            for entry in batch {
                guard let chapter = library.bookChapter(bookID, chapterId: entry.id) else { throw CocoaError(.fileReadNoSuchFile) }
                lines.append("Target: " + (try BookPrompt.json(["chapterId": entry.id, "title": entry.title])))
                let sample = await BookPrompt.sample(chapter.blocks)
                guard !sample.isEmpty else { throw ReadError(code: "book", message: "Missing text for \(entry.title).") }
                lines.append(sample)
            }
            try Task.checkCancellation()
            let reply = try await request("book-digest", lines)
            try Task.checkCancellation()
            return try JSONDecoder().decode(Batch.self, from: Data(reply.text.utf8)).digests.filter { $0.usable }
        }

        for batch in batches {
            states[bookID] = .digesting(completed: digests.count, total: targets.count)
            let results = try await digest(batch)
            for entry in batch {
                var result = results.first { $0.chapterId == entry.id }
                if result == nil { result = try await digest([entry]).first { $0.chapterId == entry.id } }
                guard var result else { throw ReadError(code: "book", message: "Missing digest for \(entry.title).") }
                result.callbacks.removeAll { callback in !digests.contains { $0.chapterId == callback.chapterId } }
                digests.append(result)
                prior.append(["chapterId": result.chapterId, "summary": BookPrompt.shortSummary(result.summary),
                    "keyTerms": result.keyTerms.prefix(5).map { ["term": $0.term, "definition": $0.definition] }])
                states[bookID] = .digesting(completed: digests.count, total: targets.count)
            }
        }
        states[bookID] = .synthesizing
        var lines = try BookPrompt.overview(manifest, mode: mode, through: manifest.chapters.count)
        lines.append("Chapter digests:")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        for digest in digests { lines.append(String(decoding: try encoder.encode(digest), as: UTF8.self)) }
        let reply = try await request("book-map", lines)
        try Task.checkCancellation()
        var synthesis = try JSONDecoder().decode(BookSynthesis.self, from: Data(reply.text.utf8))
        try synthesis.checkReferences(ids)
        return BookMapData(model: reply.model, createdAt: Date().timeIntervalSince1970 * 1000, synthesis: synthesis,
            chapters: Dictionary(uniqueKeysWithValues: digests.map { ($0.chapterId, $0) }))
    }

    func runRecap(bookID: String, chapterId: String, chapterIndex: Int, currentSentenceN: Int,
                  chapterSentences: [String]) async throws -> BookRecap {
        guard let manifest = library.bookManifest(bookID), manifest.chapters.indices.contains(chapterIndex),
              manifest.chapters[chapterIndex].id == chapterId, (0...chapterSentences.count).contains(currentSentenceN) else {
            throw ReadError(code: "position", message: "Invalid reading position.")
        }
        // Only pass already-read strings. Never include the title, contents,
        // synthesis, current digest, or any other information from later pages.
        let summaries = library.bookMap(bookID)?.chapters ?? [:]
        let prior = manifest.chapters.prefix(chapterIndex).compactMap { entry in
            summaries[entry.id].map { "\(entry.index + 1). \($0.summary)" }
        }
        let sentences = chapterSentences.prefix(currentSentenceN).enumerated().map { "s\($0.offset + 1): \($0.element)" }
        guard !prior.isEmpty || !sentences.isEmpty else { throw ReadError(code: "position", message: "Nothing to recap yet.") }
        let lines = ["Earlier chapters:"] + prior + ["Current chapter through the stopping point:"] + sentences
        try Task.checkCancellation()
        let reply = try await ask("book-recap", lines.joined(separator: "\n"))
        try Task.checkCancellation()
        let value = try JSONDecoder().decode(RecapReply.self, from: Data(reply.text.utf8))
        guard [value.headline, value.recap, value.lastThread].allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw ReadError(code: "book", message: "The catch-up came back incomplete.")
        }
        return BookRecap(headline: value.headline, recap: value.recap, lastThread: value.lastThread,
            entities: value.entities, at: Date().timeIntervalSince1970 * 1000, chapterId: chapterId, sentenceN: currentSentenceN)
    }
}

// Keep these budgets and prompt sections aligned with src/shared/prompts.js
// and src/shared/book-analysis.js. JSON fields are explicitly allowlisted.
enum BookPrompt {
    static func json(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes, .sortedKeys]), as: UTF8.self)
    }

    static func overview(_ manifest: BookManifest, mode: BookMode, through end: Int) throws -> [String] {
        let meta = manifest.meta
        let book: [String: Any] = ["title": meta.title, "byline": meta.byline ?? "", "subtitle": meta.subtitle ?? "",
            "published": meta.published ?? "", "lang": meta.lang, "words": meta.words, "bookMode": mode.rawValue]
        let toc: [[String: Any]] = manifest.chapters.prefix(end).map {
            ["id": $0.id, "index": $0.index, "title": $0.title, "part": $0.part as Any, "matter": $0.matter.rawValue, "words": $0.words]
        }
        return try ["Book: " + json(book), "Contents: " + json(toc)]
    }

    static func batches(_ chapters: [BookChapterEntry], mode: BookMode) -> [[BookChapterEntry]] {
        var result: [[BookChapterEntry]] = []
        var batch: [BookChapterEntry] = []
        var words = 0
        for chapter in chapters {
            if chapter.matter == .back {
                let title = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if ["copyright", "index", "bibliography", "references", "works cited"].contains(title) { continue }
                if chapter.words < 150 && title.range(of: #"^(appendix|afterword|epilogue)\b"#, options: .regularExpression) == nil { continue }
            }
            if !batch.isEmpty && (mode == .fiction || batch.count == 3 || words > 12_000 - chapter.words ||
                                  batch[0].words > 5_000 || chapter.words > 5_000) {
                result.append(batch)
                batch = []
                words = 0
            }
            batch.append(chapter)
            words += chapter.words
        }
        if !batch.isEmpty { result.append(batch) }
        return result
    }

    static func shortSummary(_ summary: String) -> String {
        var first = summary
        summary.enumerateSubstrings(in: summary.startIndex..., options: .bySentences) { sentence, _, _, stop in
            first = sentence ?? summary
            stop = true
        }
        let words = first.split(whereSeparator: \.isWhitespace)
        let text = words.prefix(55).joined(separator: " ")
        return text.count > 550 ? String(text.prefix(550)) + "…" : text + (words.count > 55 ? "…" : "")
    }

    @concurrent static func sample(_ blocks: [String]) async -> String {
        let text = blocks.compactMap { block -> String? in
            let plain = BookText.plain(block)
            if plain.isEmpty { return nil }
            return block.firstMatch(of: /^<h[1-6]\b/) == nil ? plain : "## " + plain
        }.joined(separator: "\n\n")
        guard text.utf16.count > 80_000 else { return text }
        var lines: [String] = []
        let split = try! NSRegularExpression(pattern: #"[^\n]{1,4000}(?:\s|$)|[^\n]{4000}"#)
        for match in split.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let range = Range(match.range, in: text) { lines.append(String(text[range])) }
        }
        var remaining = 80_000
        var selected = Set<Int>()
        func keep(_ index: Int) {
            let cost = lines[index].utf16.count + 16
            guard cost <= remaining, selected.insert(index).inserted else { return }
            remaining -= cost
        }
        for i in lines.indices where remaining > 60_000 { keep(i) }
        for i in lines.indices.reversed() where remaining > 48_000 { keep(i) }
        for i in lines.indices where remaining > 32_000 && lines[i].hasPrefix("## ") { keep(i) }
        var n = 2
        while n < lines.count * 2 && remaining > 16 {
            for j in stride(from: 1, to: n, by: 2) { keep(lines.count * j / n) }
            n *= 2
        }
        var result: [String] = []
        var previous = -1
        for index in selected.sorted() {
            if index > previous + 1 { result.append("[omitted]") }
            result.append(lines[index].trimmingCharacters(in: .whitespacesAndNewlines))
            previous = index
        }
        return result.joined(separator: "\n\n")
    }
}

private extension BookChapterDigest {
    var usable: Bool {
        ["thesis", "framework", "evidence", "case-study", "history", "counterargument", "application", "synthesis",
         "narrative", "front-matter", "back-matter"].contains(role)
            && ["read", "supercut", "outline"].contains(recommendedLens)
            && !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !recommendedWhy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

private extension BookSynthesis {
    mutating func checkReferences(_ ids: Set<String>) throws {
        func references(_ keys: [String]) -> [String] {
            var seen = Set<String>()
            return keys.filter { ids.contains($0) && seen.insert($0).inserted }
        }
        let fast = readingPaths.fastPath
        let deep = readingPaths.deepPath
        let chapters = references(fast.chapters ?? [])
        guard fast.minutes > 0, deep.minutes > 0, !chapters.isEmpty,
              [thesis, arc, fast.note, deep.note].allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw ReadError(code: "book", message: "The book map came back incomplete.")
        }
        readingPaths.fastPath.chapters = chapters
        for i in coreConcepts.indices { coreConcepts[i].chapters = references(coreConcepts[i].chapters) }
        coreConcepts.removeAll { $0.chapters.isEmpty }
        for i in parts.indices { parts[i].chapters = references(parts[i].chapters) }
        parts.removeAll { $0.chapters.isEmpty }
    }
}

private extension BookManifest {
    // The first upload assigns server blob IDs while a map may be running.
    func sameText(as previous: BookManifest) -> Bool {
        guard meta == previous.meta, chapters.count == previous.chapters.count else { return false }
        return zip(chapters, previous.chapters).allSatisfy { current, old in
            var entry = current
            entry.body = old.body
            return entry == old
        }
    }
}
