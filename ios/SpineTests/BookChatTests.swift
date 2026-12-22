import Foundation
import XCTest
@testable import Spine

@MainActor
final class BookChatTests: XCTestCase {
    private let url = "https://example.org/books/harbour"
    private let titles = ["The harbour", "A letter", "The storm", "The drowned bell"]
    private let texts = [
        "<p>Mara kept the lighthouse alone. Her brother Tomas had sailed in spring.</p>",
        "<p>A letter came from Tomas. The lighthouse lamp failed that night.</p>",
        "<p>The storm broke at dusk. Mara climbed the lighthouse stair. She found the lamp smashed. Tomas had smashed it.</p>",
        "<p>Tomas confessed beside the lighthouse. The bell had drowned him in guilt.</p>",
    ]
    /// Chapter 3 as the page numbers it.
    private let sentences = ["The storm broke at dusk.", "Mara climbed the lighthouse stair.", "She found the lamp smashed.", "Tomas had smashed it."]
    private let summaries = ["Mara keeps the light.", "Tomas writes home.", "Mara learns who broke the lamp.", "Tomas confesses to everything."]

    private var manifest: BookManifest {
        BookManifest(meta: BookMeta(url: url, title: "The Harbour Light", byline: "A. Writer", sourceFormat: "epub", words: 400, chapterCount: 4),
            chapters: titles.enumerated().map { BookChapterEntry(id: "ch-\($0.offset)", index: $0.offset, title: $0.element, words: 100, fingerprint: "\($0.offset)") })
    }

    private var chapters: [BookChapterContent] {
        titles.indices.map { BookChapterContent(bookUrl: url, chapterId: "ch-\($0)", index: $0, title: titles[$0], words: 100, blocks: [texts[$0]]) }
    }

    private var map: BookMapData {
        let path = BookReadingPath(minutes: 1, chapters: ["ch-0"], note: "Read.")
        let synthesis = BookSynthesis(bookMode: .nonfiction, thesis: "Guilt outlives the storm.", arc: "From silence to confession.",
            readingPaths: BookReadingPaths(fastPath: path, deepPath: path),
            coreConcepts: [BookConcept(name: "Keeping", summary: "Tending is a promise.", chapters: ["ch-1"])],
            tensionsAndLimits: ["The narrator hides what she knows."], parts: [])
        return BookMapData(model: "test", createdAt: 1, synthesis: synthesis, chapters: Dictionary(uniqueKeysWithValues: titles.indices.map {
            ("ch-\($0)", BookChapterDigest(chapterId: "ch-\($0)", summary: summaries[$0], role: "narrative", recommendedLens: "read",
                recommendedWhy: "It matters.", keyClaims: [], keyTerms: [], callbacks: []))
        }))
    }

    private func library(_ mode: BookMode) throws -> (library: Library, id: String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        let id = try library.saveBook(manifest: manifest, chapters: chapters, bookMap: map).id
        library.setBookMode(id, mode)
        func mark(_ chapter: Int, _ n: Int, _ quote: String, _ note: String) -> [String: Any] {
            ["id": "\(chapter)-\(n)", "chapter": "ch-\(chapter)", "color": "blue", "quote": quote, "note": note, "parts": [["n": n]], "at": 1.0]
        }
        try library.saveHighlights(id, [
            mark(0, 1, "Mara kept the lighthouse alone.", "Why alone?"), mark(2, 4, "Tomas had smashed it.", "Betrayal at last"),
            mark(3, 1, "Tomas confessed", "The ending"),
        ])
        return (library, id)
    }

    /// In chapter 3 with two of its four sentences read.
    private var place: BookChatPlace { BookChatPlace(chapterIndex: 2, sentenceN: 2, ratio: 0.5, sentences: sentences) }

    private func asked(_ text: String) -> [BookChatMessage] { [BookChatMessage(role: .user, text: text, chapterIndex: 2)] }

    private func instructions(_ mode: BookMode, _ question: String, wholeBook: Bool = false, place: BookChatPlace? = nil) async throws -> String {
        let (library, id) = try library(mode)
        let context = await BookChatContextBuilder.context(bookID: id, messages: asked(question), place: place ?? self.place,
                                                          wholeBook: wholeBook, library: library)
        return BookChatContextBuilder.instructions(try XCTUnwrap(context))
    }

    // MARK: Grounding

    func testNonfictionDrawsOnTheWholeBook() async throws {
        let text = try await instructions(.nonfiction, "What does the lighthouse stand for?")
        for title in titles { XCTAssertTrue(text.contains(title), "No chapter “\(title)”") }
        for summary in summaries { XCTAssertTrue(text.contains(summary), "No digest “\(summary)”") }
        for part in ["Guilt outlives the storm.", "From silence to confession.", "Keeping: Tending is a promise. [Ch. 2]", "The narrator hides what she knows.",
                     "Reader’s note: Why alone?", "Reader’s note: The ending", "[Ch. 1] Mara kept the lighthouse alone.", "[Ch. 4] Tomas confessed beside the lighthouse."] {
            XCTAssertTrue(text.contains(part), "Missing: \(part)")
        }
        let here = try XCTUnwrap(text.range(of: "[the reader is here]"))
        XCTAssertLessThan(try XCTUnwrap(text.range(of: "Mara climbed the lighthouse stair.")).lowerBound, here.lowerBound)
        XCTAssertGreaterThan(try XCTUnwrap(text.range(of: "She found the lamp smashed.")).lowerBound, here.lowerBound)
        XCTAssertFalse(text.contains("[Ch. 3] "), "The open chapter's text came twice")
        XCTAssertFalse(text.contains("No spoilers"))
    }

    /// Everything the later pages hold: titles, digests, the synthesis, marks,
    /// sentences and passages a search would find.
    private let ahead = ["The drowned bell", "Tomas confess", "confession", "Guilt outlives", "Tending is a promise", "narrator hides",
                         "Mara learns who broke the lamp", "smashed", "Betrayal", "The ending", "Ch. 4"]

    func testFictionStopsWhereTheReaderIs() async throws {
        // The question names everything ahead and the last chapter by number.
        let text = try await instructions(.fiction, "Who smashed the lighthouse lamp, and does Tomas confess in chapter 4 by the drowned bell?")
        for spoiler in ahead { XCTAssertFalse(text.contains(spoiler), "Gave away: \(spoiler)") }
        for part in ["No spoilers", "Ch. 1: The harbour — Mara keeps the light.", "Ch. 2: A letter — Tomas writes home.", "Ch. 3: The storm",
                     "The storm broke at dusk. Mara climbed the lighthouse stair.", "Why alone?", "[Ch. 2] A letter came from Tomas."] {
            XCTAssertTrue(text.contains(part), "Missing: \(part)")
        }
    }

    func testFictionLeavesOutTheOpenChapterWhenThePageCantSayWhatWasRead() async throws {
        let text = try await instructions(.fiction, "What broke the lamp?", place: BookChatPlace(chapterIndex: 2, sentenceN: 2, ratio: 0.5))
        for spoiler in ahead + ["storm broke"] { XCTAssertFalse(text.contains(spoiler), "Gave away: \(spoiler)") }
        XCTAssertTrue(text.contains("nothing of it has been read yet"))
    }

    func testTheWholeOfANovelOpensOnlyWhenAllowed() async throws {
        let text = try await instructions(.fiction, "Does Tomas confess?", wholeBook: true)
        for part in ["The drowned bell", "Tomas confesses to everything.", "Guilt outlives the storm.", "[Ch. 4] Tomas confessed"] {
            XCTAssertTrue(text.contains(part), "Missing: \(part)")
        }
        XCTAssertFalse(text.contains("No spoilers"))
    }

    /// The pure step holds the line by itself, whatever it's handed.
    func testInstructionsDropLaterPassagesTheyAreHanded() {
        let hits = [2, 3].map { BookSearchHit(id: "\($0)", chapterId: "ch-\($0)", chapterIndex: $0, chapterTitle: titles[$0], sentenceN: 1,
                                              snippet: $0 == 2 ? "…She found the lamp smashed.…" : "Tomas confessed beside the lighthouse.") }
        let text = BookChatContextBuilder.instructions(BookChatContext(manifest: manifest, mode: .fiction, chapterIndex: 2, sentences: sentences,
                                                                       read: 2, map: map, passages: hits))
        for spoiler in ahead { XCTAssertFalse(text.contains(spoiler), "Gave away: \(spoiler)") }
    }

    func testPlaceCountsWhatIsBehindTheReader() {
        XCTAssertEqual(place.read, 2)
        XCTAssertEqual(BookChatPlace(chapterIndex: 0, ratio: 0.5, sentences: sentences).read, 2)
        XCTAssertEqual(BookChatPlace(chapterIndex: 0, sentenceN: 9, sentences: sentences).read, 4)
        XCTAssertEqual(BookChatPlace(chapterIndex: 0, sentences: sentences).read, 0)
        // At the foot of a chapter the last screen is read too.
        XCTAssertEqual(BookChatPlace(chapterIndex: 0, sentenceN: 2, ratio: 1, sentences: sentences).read, 4)
    }

    func testLongBooksStayWithinBudget() {
        let long = (0..<4000).map { "Sentence number \($0) of a very long chapter." }
        let ahead = BookChatContextBuilder.window(long, at: 2000, limit: 14_000, ahead: true)
        XCTAssertTrue(ahead.contains(1999) && ahead.contains(2000))
        XCTAssertGreaterThan(2000 - ahead.lowerBound, ahead.upperBound - 2000)
        XCTAssertLessThanOrEqual(long[ahead].joined(separator: " ").count, 14_000)
        XCTAssertEqual(BookChatContextBuilder.window(long, at: 2000, limit: 14_000, ahead: false).upperBound, 2000)
        XCTAssertEqual(BookChatContextBuilder.window([], at: 3, limit: 14_000, ahead: true), 0..<0)
        // At the end, what's left of the room goes to what came before.
        XCTAssertGreaterThan(long[BookChatContextBuilder.window(long, at: 4000, limit: 14_000, ahead: true)].joined(separator: " ").count, 13_900)

        var manifest = manifest
        var map = map
        let wordy = String(repeating: "word ", count: 200)
        manifest.chapters = (0..<300).map { BookChapterEntry(id: "c\($0)", index: $0, title: wordy, words: 10) }
        map.chapters = Dictionary(uniqueKeysWithValues: manifest.chapters.map { entry in
            var digest = map.chapters["ch-0"]!
            digest.summary = wordy
            return (entry.id, digest)
        })
        let marks = (0..<100).map { BookHighlightRecord(id: "\($0)", chapter: "c\($0)", color: "blue", quote: wordy, note: wordy, sentenceN: 1, at: 0) }
        let text = BookChatContextBuilder.instructions(BookChatContext(manifest: manifest, mode: .nonfiction, chapterIndex: 150, sentences: long,
                                                                       read: 2000, map: map, highlights: marks))
        XCTAssertTrue(text.contains("\nCh. 300: "), "A long book lost its last chapters")
        XCTAssertLessThan(text.count, 60_000)
    }

    func testTurnsLeaveOutSpoilersAndOldHistory() {
        func turn(_ role: BookChatMessage.Role, _ text: String, _ chapter: Int?, whole: Bool = false) -> BookChatMessage {
            BookChatMessage(role: role, text: text, chapterIndex: chapter, wholeBook: whole)
        }
        var context = BookChatContext(manifest: manifest, mode: .fiction, chapterIndex: 1)
        let messages = [turn(.user, "safe", 0), turn(.assistant, "safe answer", 0), turn(.user, "later", 3), turn(.assistant, "later answer", 3),
                        turn(.user, "whole", 1, whole: true), turn(.assistant, "ending", 1, whole: true), turn(.user, "now", 1)]
        XCTAssertEqual(BookChatContextBuilder.turns(messages, context), [
            ChatTurn(role: .user, content: "safe"), ChatTurn(role: .assistant, content: "safe answer"), ChatTurn(role: .user, content: "now"),
        ])
        context.wholeBook = true
        XCTAssertEqual(BookChatContextBuilder.turns(messages, context).count, 7)

        let many = (0..<40).map { turn($0 % 2 == 0 ? .user : .assistant, "\($0)", 0) } + [turn(.user, String(repeating: "x", count: 20_000), 0)]
        let kept = BookChatContextBuilder.turns(many, context)
        XCTAssertLessThanOrEqual(kept.count, 13)
        XCTAssertEqual(kept.first?.role, .user)
        XCTAssertEqual(kept.last?.content.count, 20_000)
    }

    func testPassagesFollowTheQuestion() async {
        XCTAssertEqual(BookPassages.terms("What does the author say about empires and the Empire?"), ["empire"])
        XCTAssertEqual(BookPassages.terms("Is Pip kind?"), ["pip"])
        XCTAssertEqual(BookPassages.terms("Why?"), [])
        XCTAssertEqual(BookPassages.chapters("Compare Ch. 2 with chapter 11, not which 3"), [2, 11])
        let storm = await BookPassages.find(["Where is the storm?"], in: chapters)
        XCTAssertEqual(storm.map(\.chapterIndex), [2])
        // “Why?” is still about the storm.
        let follow = await BookPassages.find(["Where is the storm?", "Why?"], in: chapters)
        XCTAssertEqual(follow, storm)
        // The rare word outranks the one on every page.
        let rare = await BookPassages.find(["Is the letter in the lighthouse?"], in: chapters)
        XCTAssertEqual(rare.first?.chapterIndex, 1)
        let named = await BookPassages.find(["How does this chapter connect to Ch. 1?"], in: chapters)
        XCTAssertEqual(named.map(\.snippet), ["Mara kept the lighthouse alone. Her brother Tomas had sailed in spring."])
    }

    // MARK: Citations

    private func numbers(_ text: String, through last: Int? = nil) -> [Int] {
        BookChatCitations.segments(text, manifest: manifest, through: last).compactMap {
            if case .citation(let number, _, _) = $0 { number } else { nil }
        }
    }

    func testCitationsBecomeLinksToRealChapters() {
        XCTAssertEqual(BookChatCitations.segments("Alone [Ch. 1], then not [Ch. 3].", manifest: manifest), [
            .text("Alone "), .citation(chapterNumber: 1, chapterId: "ch-0", chapterTitle: "The harbour"),
            .text(", then not "), .citation(chapterNumber: 3, chapterId: "ch-2", chapterTitle: "The storm"), .text("."),
        ])
        for (text, expected) in ["[Ch. 1, 3]": [1, 3], "[Chapter 2]": [2], "[ch 2; Ch. 4]": [2, 4], "[Ch. 2–4]": [2, 3, 4], "[Ch. 1 and 2]": [1, 2],
                                 "[Ch. 2, 99]": [2], "[Ch. 0]": [], "[Ch. 5]": [], "[99]": [], "Ch. 2": [], "[Ch. 99999999999]": []] {
            XCTAssertEqual(numbers(text), expected, text)
        }
        // One that leads nowhere stays as written.
        XCTAssertEqual(BookChatCitations.segments("See [Ch. 9].", manifest: manifest), [.text("See [Ch. 9].")])
        XCTAssertEqual(numbers("[Ch. 2] [Ch. 4]", through: 3), [2], "A spoiler-free answer linked past the reader")
        XCTAssertEqual(BookChatCitations.settled("As the storm breaks [Ch"), "As the storm breaks ")
        XCTAssertEqual(BookChatCitations.settled("As the storm breaks [Ch. 3]"), "As the storm breaks [Ch. 3]")
    }

    func testAnswersKeepTheirSpacesAndLinkOnlyToChapters() throws {
        let segments = BookChatCitations.segments("It is *never* said [Ch. 1, 2] and\n\n**plain** [here](https://example.com).", manifest: manifest)
        let text = BookChatText.attributed(segments, accent: .blue)
        XCTAssertEqual(String(text.characters), "It is never said Ch.\u{00a0}1 Ch.\u{00a0}2 and\n\nplain here.")
        XCTAssertEqual(text.runs.compactMap(\.link).compactMap(BookChatText.chapter), [1, 2])
        XCTAssertEqual(text.runs.compactMap(\.link).count, 2, "A link in an answer led out of the book")
        XCTAssertEqual(BookChatText.cited(segments, manifest).map(\.id), ["ch-0", "ch-1"])
    }

    func testStartersAreShortAndFitTheBook() {
        XCTAssertEqual(BookChatStarters.starters(manifest, mode: .nonfiction, chapterIndex: 0).map(\.title), ["Main argument", "Strongest objection", "Key terms"])
        XCTAssertEqual(BookChatStarters.starters(manifest, mode: .fiction, chapterIndex: 2).map(\.title), ["Recap so far", "Track characters", "Key motifs"])
        var covered = manifest
        covered.chapters[0].matter = .front
        XCTAssertEqual(BookChatStarters.starters(covered, mode: .nonfiction, chapterIndex: 2).last?.title, "Connect to Ch. 2")
        XCTAssertEqual(BookChatStarters.starters(covered, mode: .nonfiction, chapterIndex: 1).last?.title, "Key terms")
    }

    // MARK: Keeping the chat

    func testTheChatIsKeptWithItsEdition() throws {
        let (library, id) = try library(.nonfiction)
        XCTAssertEqual(library.bookChat(id).messages, [])
        let thread = BookChatThread(messages: [BookChatMessage(role: .user, text: "Why?", chapterIndex: 1),
                                               BookChatMessage(role: .assistant, text: "Guilt [Ch. 4].", chapterIndex: 1, wholeBook: true)])
        library.saveBookChat(id, thread)
        XCTAssertEqual(library.bookChat(id), thread)
        // Saved again as it is, the book keeps its chat; a new edition starts one.
        try library.saveBook(manifest: manifest, chapters: chapters)
        XCTAssertEqual(library.bookChat(id), thread)
        try library.saveBook(manifest: manifest, chapters: chapters, replacing: true)
        XCTAssertEqual(library.bookChat(id).messages, [])
        library.saveBookChat(id, thread)
        library.clearBookChat(id)
        XCTAssertEqual(library.bookChat(id).messages, [])
        library.clearBookChat(id)
        library.remove(id)
        library.saveBookChat(id, thread)
        XCTAssertEqual(library.bookChat(id).messages, [], "A late answer came back to a book that was removed")
    }

    // MARK: Asking

    private func session(_ mode: BookMode = .nonfiction, _ converse: @escaping BookChatSession.Converse) throws -> (BookChatSession, Library, String) {
        let (library, id) = try library(mode)
        return (BookChatSession(bookID: id, library: library, converse: converse), library, id)
    }

    func testAnAnswerArrivesAndIsSaved() async throws {
        var sent: [[ChatTurn]] = []
        var seen: [String] = []
        var chat: BookChatSession?
        let (session, library, id) = try session(.fiction) { _, turns, onDelta in
            sent.append(turns)
            for part in ["Mara ", "waits [Ch. 1]."] { onDelta(part); seen.append(chat?.answer ?? "") }
            return .init(text: "Mara waits [Ch. 1].", model: "test")
        }
        chat = session
        session.ask("  Who waits? ", chapterIndex: 2) { self.place }
        XCTAssertTrue(session.asking)
        XCTAssertEqual(library.bookChat(id).messages.map(\.text), ["Who waits?"], "The question wasn't kept while its answer came")
        await session.task?.value
        XCTAssertFalse(session.asking)
        XCTAssertEqual(seen, ["Mara ", "Mara waits [Ch. 1]."])
        XCTAssertEqual(session.messages.map(\.text), ["Who waits?", "Mara waits [Ch. 1]."])
        XCTAssertEqual(session.messages.map(\.chapterIndex), [2, 2])
        XCTAssertEqual(session.messages.map(\.wholeBook), [false, false])
        XCTAssertEqual(library.bookChat(id).messages, session.messages)
        session.wholeBook = true
        session.ask("And then?", chapterIndex: 2) { self.place }
        await session.task?.value
        XCTAssertEqual(session.messages.last?.wholeBook, true)
        XCTAssertEqual(sent.map(\.count), [1, 3])
        session.clear()
        XCTAssertEqual(library.bookChat(id).messages, [])
    }

    func testAFailedQuestionCanBeAskedAgain() async throws {
        var fails = true
        let (session, _, _) = try session { _, _, _ in
            if fails { throw ReadError.usageLimit }
            return .init(text: "Because.", model: "test")
        }
        session.ask("Why?", chapterIndex: 2) { self.place }
        await session.task?.value
        XCTAssertTrue(session.unanswered)
        XCTAssertEqual(session.failure, "You’ve reached a ChatGPT usage limit. Try again later.")
        fails = false
        session.retry(chapterIndex: 2) { self.place }
        await session.task?.value
        XCTAssertNil(session.failure)
        XCTAssertEqual(session.messages.map(\.text), ["Why?", "Because."])
    }

    func testStoppingKeepsWhatArrivedOrGivesTheQuestionBack() async throws {
        var first = ""
        let (session, library, id) = try session { _, _, onDelta in
            if !first.isEmpty { onDelta(first) }
            try await Task.sleep(for: .seconds(30))
            return .init(text: "Too late.", model: "test")
        }
        session.ask("Why?", chapterIndex: 2) { self.place }
        let silent = session.task
        try await Task.sleep(for: .milliseconds(100))
        session.stop()
        await silent?.value
        XCTAssertEqual(session.draft, "Why?")
        XCTAssertEqual(session.messages, [])

        first = "Because the lamp failed [Ch"
        session.draft = ""
        session.ask("Why?", chapterIndex: 2) { self.place }
        let speaking = session.task
        for _ in 0..<100 where session.answer.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        session.stop()
        await speaking?.value
        XCTAssertFalse(session.asking)
        XCTAssertEqual(session.messages.map(\.text), ["Why?", "Because the lamp failed"])
        XCTAssertEqual(library.bookChat(id).messages, session.messages)
    }

    // MARK: The request, against a stand-in

    private func account() -> ChatGPTAccount {
        ChatGPTAccount(record: .init(clientId: "c", accessToken: "at", refreshToken: "rt", expiresAt: .distantFuture,
                                     models: [.init(slug: "gpt-5", name: "GPT-5")], modelsAt: Date()))
    }

    private func stream(_ events: [[String: Any]]) -> Stub.Reply {
        let lines = events.map { event in
            "event: \(event["type"]!)\ndata: \(String(decoding: try! JSONSerialization.data(withJSONObject: event), as: UTF8.self))\n\n"
        }
        return Stub.Reply(status: 200, type: "text/event-stream", body: Data(lines.joined().utf8))
    }

    private var answer: Stub.Reply {
        stream([["type": "response.created"], ["type": "response.output_text.delta", "delta": "Guilt "],
                ["type": "response.output_text.delta", "delta": "[Ch. 4]."], ["type": "response.completed"]])
    }

    private let turns = [ChatTurn(role: .user, content: "Why?"), ChatTurn(role: .assistant, content: "Guilt."), ChatTurn(role: .user, content: "Whose?")]

    func testAConversationKeepsToWhatAPlanAllows() async throws {
        let session = Stub.session([answer])
        var deltas = ""
        let reply = try await ChatGPTClient.converse(instructions: "Be brief.", messages: turns, account: account(), session: session) { deltas += $0 }
        XCTAssertEqual(reply.text, "Guilt [Ch. 4].")
        XCTAssertEqual(reply.model, "GPT-5")
        XCTAssertEqual(deltas, reply.text)
        XCTAssertTrue(try XCTUnwrap(Stub.requests().first).hasPrefix("POST ") && Stub.requests()[0].hasSuffix("/responses"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Stub.bodies()[0]) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["model", "instructions", "input", "reasoning", "store", "stream"])
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["instructions"] as? String, "Be brief.")
        XCTAssertEqual(body["reasoning"] as? [String: String], ["effort": "low"])
        XCTAssertEqual(body["input"] as? [[String: String]], [["role": "user", "content": "Why?"], ["role": "assistant", "content": "Guilt."],
                                                              ["role": "user", "content": "Whose?"]])
    }

    /// Reading asks as it did before the two shared a stream.
    func testReadingStillAsksForItsShape() async throws {
        let session = Stub.session([answer])
        _ = try await ChatGPTClient.read(kind: "notes", user: "An article", account: account(), session: session) { _ in }
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Stub.bodies()[0]) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["model", "instructions", "input", "text", "reasoning", "store", "stream"])
        let format = try XCTUnwrap((body["text"] as? [String: Any])?["format"] as? [String: Any])
        XCTAssertEqual(format["name"] as? String, "notes")
        XCTAssertEqual(format["type"] as? String, "json_schema")
        XCTAssertEqual(format["strict"] as? Bool, true)
        XCTAssertNotNil(format["schema"] as? [String: Any])
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertEqual(body["reasoning"] as? [String: String], ["effort": "medium"])
        XCTAssertEqual(body["input"] as? [[String: String]], [["role": "user", "content": "An article"]])
    }

    /// The renewal goes through the shared session, so the stand-in answers
    /// that too.
    func testAConversationRenewsOnceAfterA401() async throws {
        URLProtocol.registerClass(Stub.self)
        defer { URLProtocol.unregisterClass(Stub.self) }
        let session = Stub.session([.init(status: 401, json: [:]), .init(status: 200, json: ["access_token": "new", "expires_in": 3600]), answer])
        let reply = try await ChatGPTClient.converse(instructions: "", messages: turns, account: account(), session: session) { _ in }
        XCTAssertEqual(reply.text, "Guilt [Ch. 4].")
        XCTAssertEqual(Stub.tokens(), ["Bearer at", "", "Bearer new"])
        XCTAssertEqual(Stub.bodies().first, Stub.bodies().last, "The second try asked something else")
    }

    private func failure(_ session: URLSession, _ account: ChatGPTAccount) async -> String? {
        do {
            _ = try await ChatGPTClient.converse(instructions: "", messages: turns, account: account, session: session) { _ in }
            return nil
        } catch { return (error as? ReadError)?.code ?? "\(error)" }
    }

    func testAConversationExplainsFailures() async {
        for (reply, code) in [
            (Stub.Reply(status: 429, json: ["error": ["code": "subscription_sharing_usage_limit_exceeded"]]), "limit"),
            (Stub.Reply(status: 503, json: [:]), "network"),
            (stream([["type": "response.output_text.delta", "delta": "Half"], ["type": "response.incomplete"]]), "too-long"),
            (stream([["type": "response.refusal.done"]]), "refusal"),
            (stream([["type": "response.output_text.delta", "delta": "Half"]]), "chatgpt"),
        ] {
            let failure = await failure(Stub.session([reply]), account())
            XCTAssertEqual(failure, code)
        }
        let refused = account()
        let session = Stub.session([.init(status: 403, json: ["error": ["code": "subscription_sharing_user_not_eligible"]])])
        for _ in 1...2 {
            let failure = await failure(session, refused)
            XCTAssertEqual(failure, "chatgpt-plan")
        }
        XCTAssertEqual(Stub.requests().count, 1, "Spine asked again on a plan OpenAI turned down")
    }
}
