import SwiftUI
import XCTest
@testable import Spine

/// The gallery's rules: its columns, what goes under which title, and the few
/// words on a card.
@MainActor
final class LibraryGalleryTests: XCTestCase {
    private func article(_ name: String, progress: Double = 0, state: ArticleRecord.State = .ready) -> ArticleRecord {
        var record = ArticleRecord.placeholder(for: URL(string: "https://\(name).example/piece")!, title: name)
        record.state = state
        record.progress = progress
        return record
    }

    private func book(_ name: String, progress: Double = 0) -> ArticleRecord {
        var record = article(name, progress: progress)
        record.kind = .book
        record.byline = "George Eliot"
        record.chapterCount = 86
        return record
    }

    /// The library opens as a list. The button names, and shows, the view it
    /// leads to.
    func testTheButtonOffersTheOtherView() {
        XCTAssertEqual(LibraryLayout.list.other, .gallery)
        XCTAssertEqual(LibraryLayout.gallery.other, .list)
        XCTAssertEqual(LibraryLayout.list.other.label, "Gallery view")
        XCTAssertEqual(LibraryLayout.gallery.other.label, "List view")
        for layout in [LibraryLayout.list, .gallery] {
            XCTAssertNotNil(UIImage(systemName: layout.symbol), "\(layout) has no symbol")
            XCTAssertEqual(LibraryLayout(rawValue: layout.rawValue), layout)
        }
    }

    func testAPhoneHasTwoColumnsAndAWideCanvasAsManyAsFit() throws {
        for width in [320.0, 402, 559] {
            let columns = GalleryLayout.columns(width: width, accessibilitySize: false)
            XCTAssertEqual(columns.count, 2, "\(width)")
            XCTAssertEqual(columns.first?.spacing, 14, "\(width)")
        }
        for (width, count) in [(560.0, 3), (573, 3), (669, 3), (800, 4)] {
            let wide = GalleryLayout.columns(width: width, accessibilitySize: false)
            guard wide.count == 1, case .adaptive(let least, let most) = try XCTUnwrap(wide.first).size else {
                return XCTFail("\(width): a wide canvas should fit its columns to its width")
            }
            XCTAssertLessThanOrEqual(least, 168, "\(width)")
            XCTAssertEqual(most, 220, "\(width)")
            // As SwiftUI counts them.
            XCTAssertEqual(Int(((width - 2 * GalleryLayout.margin + 18) / (least + 18)).rounded(.down)), count, "\(width)")
        }
    }

    /// Two columns at the accessibility sizes left a word or two to a line.
    func testTheLargestTextHasOneColumnAtAnyWidth() throws {
        for width in [320.0, 402, 669, 1024] {
            let columns = GalleryLayout.columns(width: width, accessibilitySize: true)
            XCTAssertEqual(columns.count, 1, "\(width)")
            guard case .flexible = try XCTUnwrap(columns.first).size else { return XCTFail("\(width): not one full column") }
        }
    }

    /// Books and articles under way come first, in the library's order.
    /// Nothing is lost or shown twice.
    func testWhatsUnderWayComesFirst() {
        let reading = [article("new"), book("novel", progress: 0.01), article("essay", progress: 0.4), book("unopened"),
                       article("glanced", progress: 0.02)]
        let sections = GallerySections(reading)
        XCTAssertEqual(sections.active.map(\.title), ["novel", "essay"])
        XCTAssertEqual(sections.waiting.map(\.title), ["new", "unopened", "glanced"])
        XCTAssertEqual(Set(sections.active + sections.waiting), Set(reading))
    }

    /// As in the list, only a piece that can be opened is one to pick up again.
    func testAPieceBeingFoundOrThatFailedIsntUnderWay() {
        let sections = GallerySections([article("finding", progress: 0.4, state: .finding), article("failed", progress: 0.4, state: .failed)])
        XCTAssertTrue(sections.active.isEmpty)
        XCTAssertEqual(sections.waiting.count, 2)
    }

    /// “Up next” needs something before it.
    func testTheTitleOverWhatsWaitingIsTheLists() {
        XCTAssertEqual(GallerySections([article("a")]).waitingTitle(books: false), "To read")
        XCTAssertEqual(GallerySections([article("a"), article("b", progress: 0.5)]).waitingTitle(books: false), "Up next")
        XCTAssertEqual(GallerySections([book("a")]).waitingTitle(books: true), "Unread")
        XCTAssertEqual(GallerySections([book("a"), book("b", progress: 0.5)]).waitingTitle(books: true), "Unread")
    }

    func testUnderACoverIsThePlaceOrTheAuthor() {
        var record = book("Middlemarch")
        XCTAssertEqual(GalleryText.book(record), "George Eliot")
        record.progress = 0.276
        record.currentChapterIndex = 2
        XCTAssertEqual(GalleryText.book(record), "Ch. 3 · 28%")
        record.finishedAt = Date()
        XCTAssertEqual(GalleryText.book(record), "George Eliot")
        record.byline = nil
        XCTAssertEqual(GalleryText.book(record), "Finished")
        record.finishedAt = nil
        record.progress = 0
        XCTAssertEqual(GalleryText.book(record), "86 chapters")
    }

    /// A card is about 20 letters wide, and the reason must fit on one line.
    func testWhyACardFailedFitsOnItsLine() {
        var record = article("site", state: .failed)
        var reasons: [String] = []
        for kind in [nil, .temporary, .noArticle, .unreadable, .signIn] as [ArticleRecord.Failure?] {
            record.failureKind = kind
            reasons.append(GalleryText.failure(record))
        }
        XCTAssertEqual(reasons, ["Couldn’t open", "Couldn’t load", "No article found", "Couldn’t open", "Sign in to read"])
        XCTAssertTrue(reasons.allSatisfy { $0.count <= 18 })
    }

    /// A headline without a picture fills its card, and no size breaks a word
    /// in the narrowest column, an iPad's sidebar.
    func testAShortHeadlineIsSetLargerAndNoWordBreaks() {
        XCTAssertEqual(GalleryText.posterSize("Self-Reliance"), 24)
        XCTAssertEqual(GalleryText.posterSize("Why slowness is a kind of attention"), 21)
        XCTAssertEqual(GalleryText.posterSize("Europe’s long bet on fusion is finally paying off, at last"), 18)
        // The sidebar's 340 points, less its margins, the gap and a card's own margins.
        let room = (340 - 2 * GalleryLayout.margin - 14) / 2 - 28
        for word in ["Aggregators", "wsj.example", "Civilisations", "Responsibility"] {
            for scale in [1, 1.2] {
                let font = Newsreader.uiFont(GalleryText.posterSize(word, textScale: scale), weight: .semibold)
                let width = (word as NSString).size(withAttributes: [.font: font]).width * scale
                XCTAssertLessThanOrEqual(width, room, "“\(word)” would break at \(scale)")
            }
        }
        // Some addresses are longer than a line at any size. They get the smallest.
        XCTAssertEqual(GalleryText.posterSize("standardebooks.org"), 15)
    }

    /// A card keeps its picture at the size it shows, and a site's error page
    /// isn't one: the card then goes without.
    func testAPictureIsKeptSmallAndAnErrorPageIsntOne() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 2000), format: format).jpegData(withCompressionQuality: 0.5) {
            UIColor.brown.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 3000, height: 2000))
        }
        let picture = await CardPicture.picture(photo)
        XCTAssertEqual(try XCTUnwrap(picture).size, CGSize(width: 720, height: 480))
        let page = await CardPicture.picture(Data("<html><body>Not found</body></html>".utf8))
        XCTAssertNil(page)
    }
}
