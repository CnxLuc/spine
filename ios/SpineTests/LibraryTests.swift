import XCTest
@testable import Spine

/// The library's own rules: the order it keeps, what it says when a link
/// fails, and what it does with a preview.
@MainActor
final class LibraryTests: XCTestCase {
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
        let pdf = Library.failure(FetchError.unsupported("Spine reads web pages. PDFs aren’t supported yet."))
        XCTAssertEqual(pdf.message, "Spine reads web pages. PDFs aren’t supported yet.")
        XCTAssertEqual(pdf.kind, .unreadable)
        XCTAssertEqual(Library.failure(FetchError.status(404)).message, "This page doesn’t exist any more.")
        XCTAssertEqual(Library.failure(FetchError.status(404)).kind, .unreadable)
        XCTAssertEqual(Library.failure(FetchError.status(400)).kind, .temporary)
        XCTAssertEqual(Library.failure(FetchError.empty).kind, .temporary)
        XCTAssertEqual(Library.failure(ExtractError.notReady).message, "Spine couldn’t get ready to read this page. Try again.")
        XCTAssertEqual(Library.failure(ExtractError.notReady).kind, .temporary)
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
}
