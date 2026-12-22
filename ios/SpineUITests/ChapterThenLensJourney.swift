import XCTest

/// She chooses a chapter from the contents, then another lens. The chapter
/// stays at the top of the screen, and the sample isn't marked finished.
/// The first testers, at reading sizes 21 and 54, were thrown to the end of
/// Outline and Supercut instead, and at 21 the top bar said Finished: the
/// contents scrolled to the chapter smoothly, and when the next lens made the
/// page shorter, the iPhone's web view scrolled to that old target again,
/// which only the new page's end could reach. Playwright's WebKit never did.
final class ChapterThenLensJourney: Journey {
    /// Each change starts from a chapter chosen in the contents. At the top
    /// afterwards: the chapter's heading or its words. Outline keeps words
    /// that were at the top there, above the chapter's note, but hides them
    /// from VoiceOver as part of the folded section (reader.js), so a test
    /// can't see them: in Outline the note's first words count too.
    private let changes: [(from: String, chapter: String, words: String, note: String, to: String)] = [
        ("Skim", "Who is the Trustee?", "The magnetism which all original action", "Self-trust rests on Spontaneity or Instinct", "Outline"),
        ("Skim", "Insist on yourself; never imitate", "for want of self-culture", "my giant goes with me wherever I go", "Supercut"),
        ("Read", "Insist on yourself; never imitate", "for want of self-culture", "my giant goes with me wherever I go", "Outline"),
        ("Read", "Who is the Trustee?", "The magnetism which all original action", "Self-trust rests on Spontaneity or Instinct", "Supercut"),
    ]

    @MainActor
    func testAtTheUsualSize() throws {
        guard openSample() else { return }
        for change in changes { check(change) }
    }

    /// As the first tester had it: Night, and the text two sizes larger.
    @MainActor
    func testInNightTwoSizesLarger() throws {
        guard openSample() else { return }
        tapButton("Appearance")
        let night = button("Night theme")
        guard night.waitForExistence(timeout: 10) else { return XCTFail("Appearance opened no sheet") }
        night.tap()
        sleep(1)
        let larger = button("Larger text")
        XCTAssertTrue(larger.waitForExistence(timeout: 5), "The appearance sheet has no Larger text")
        larger.tap()
        sleep(1)
        larger.tap()
        sleep(2)
        shot("Night, two sizes larger")
        pullDown(night)
        for change in changes { check(change) }
    }

    /// In Outline, she chooses a chapter, goes back to her library and taps
    /// Continue reading: the chapter is at the top again. It opened most of a
    /// screen above, under the chapter before: Outline's folds settled after
    /// the reader had placed the page (ComfortJourney, 3428bfe).
    @MainActor
    func testContinueReadingInOutline() throws {
        guard openSample() else { return }
        let chapter = changes[0].chapter
        tapLens("Outline")
        guard choose(chapter) else { return }
        shot("Outline, after choosing \(chapter)")
        let left = topBar()
        let before = top(of: chapter)
        let back = app.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label == 'Back'")).firstMatch
        guard back.waitForExistence(timeout: 5), back.isHittable else { return XCTFail("The reader has no Back button to tap") }
        back.tap()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Continue reading")).firstMatch
        guard card.waitForExistence(timeout: 10), card.isHittable else { return XCTFail("The library has no Continue reading card to tap") }
        shot("the library, with Continue reading")
        card.tap()
        guard button("Skim").waitForExistence(timeout: 20) else { return XCTFail("The essay never opened again") }
        sleep(3)
        shot("Continue reading, in Outline")
        let after = top(of: chapter)
        if let before, let after {
            XCTAssertLessThanOrEqual(abs(after - before), 40, "Continue reading in Outline: “\(chapter)” was at y \(Int(before)) on leaving, and is at y \(Int(after)) now. Top bar on leaving: \(left); now: \(topBar()).")
        } else {
            XCTFail("Continue reading in Outline: “\(chapter)” isn't on the screen \(before == nil ? "on leaving" : "now"). Top bar on leaving: \(left); now: \(topBar()).")
        }
        XCTAssertFalse(topBar().hasPrefix("Finished"), "Continue reading in Outline: the top bar says “\(topBar())”.")
    }

    @MainActor
    private func openSample() -> Bool {
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineLens", "skim"])
        let sample = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Self-Reliance")).firstMatch
        guard sample.waitForExistence(timeout: 20) else {
            XCTFail("The library has no sample essay")
            return false
        }
        sample.tap()
        guard button("Skim").waitForExistence(timeout: 20) else {
            XCTFail("The sample essay never showed its lenses")
            return false
        }
        sleep(2)
        return true
    }

    @MainActor
    private func check(_ change: (from: String, chapter: String, words: String, note: String, to: String)) {
        let name = "\(change.from), “\(change.chapter)” from the contents, then \(change.to)"
        tapLens(change.from)
        guard choose(change.chapter) else { return }
        shot("\(change.from), after choosing \(change.chapter)")
        let before = topBar()
        tapLens(change.to)
        sleep(2)
        shot("\(change.to), from \(change.from) in \(change.chapter)")
        let after = topBar()
        let place = change.to == "Outline" ? [change.chapter, change.words, change.note] : [change.chapter, change.words]
        if !place.contains(where: { onScreen($0) }) {
            // Whether the page came late or lost the place: once, 4 seconds
            // after the tap, the page still showed Read under Outline's tab,
            // and Outline came about 10 seconds after it (631e129).
            var waited = 0
            while waited < 12, !place.contains(where: { onScreen($0) }) {
                sleep(1)
                waited += 1
            }
            let late = place.contains { onScreen($0) }
            if late { shot("\(change.to), from \(change.from) in \(change.chapter), late") }
            XCTFail("\(name): none of “\(place.joined(separator: "”, “"))” is near the top 4 seconds after the tap, \(late ? "and one is about \(waited) seconds later" : "nor 12 seconds later"). Top bar before: \(before); after: \(after); \(late ? "then" : "at the end"): \(topBar()).")
        }
        XCTAssertFalse(after.hasPrefix("Finished"), "\(name): the top bar says “\(after)”.")
    }

    /// More, Contents, then the chapter: a person pulls the sheet up or
    /// scrolls it when the chapter is out of view.
    @MainActor
    private func choose(_ title: String) -> Bool {
        let more = button("More")
        guard more.waitForExistence(timeout: 10) else {
            XCTFail("The reader has no More button")
            return false
        }
        more.tap()
        let contents = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Contents")).firstMatch
        guard contents.waitForExistence(timeout: 5) else {
            XCTFail("More has no Contents")
            return false
        }
        contents.tap()
        let chapter = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch
        guard chapter.waitForExistence(timeout: 10) else {
            XCTFail("The contents never listed “\(title)”")
            return false
        }
        sleep(1)
        if !chapter.isHittable {
            let grabber = button("Sheet Grabber")
            if grabber.exists { drag(grabber, by: -500) }
            sleep(1)
        }
        // The list opens at the chapter she's reading, so this one is above or
        // below. On a slow Mac the sheet can also stay as short as it opened.
        let list = app.scrollViews.containing(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch
        for _ in 1...6 where !chapter.isHittable {
            if chapter.frame.midY < list.frame.midY { list.swipeDown(velocity: .slow) } else { list.swipeUp(velocity: .slow) }
            sleep(1)
        }
        guard chapter.isHittable else {
            XCTFail("“\(title)” can't be tapped in the contents")
            return false
        }
        chapter.tap()
        sleep(3)
        return true
    }

    @MainActor
    private func tapLens(_ name: String) {
        let lens = button(name)
        guard lens.waitForExistence(timeout: 5), lens.isHittable else { return XCTFail("No \(name) lens to tap") }
        lens.tap()
        sleep(2)
    }

    /// The top bar's time: “4 min left. Contents”, or “Finished. Contents”.
    @MainActor
    private func topBar() -> String {
        let time = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", ". Contents")).firstMatch
        return time.exists ? time.label : "no time in the top bar"
    }

    /// Words on the page, between the top buttons and three quarters down.
    @MainActor
    private func onScreen(_ words: String) -> Bool {
        let found = app.webViews.firstMatch.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", words))
        let height = app.frame.height
        return found.allElementsBoundByIndex.contains { $0.frame.minY > 60 && $0.frame.minY < height * 0.75 }
    }

    /// The top of the highest element on the screen whose words include these.
    @MainActor
    private func top(of words: String) -> CGFloat? {
        let found = app.webViews.firstMatch.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", words))
        return found.allElementsBoundByIndex.map(\.frame.minY).filter { $0 > 40 && $0 < app.frame.height }.min()
    }

    @MainActor
    private func button(_ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    @MainActor
    private func pullDown(_ marker: XCUIElement) {
        let grabber = button("Sheet Grabber")
        guard grabber.exists else { return XCTFail("The appearance sheet has no grabber") }
        drag(grabber, by: app.frame.height)
        XCTAssertTrue(marker.waitForNonExistence(timeout: 5), "The appearance sheet didn't close")
        sleep(1)
    }

    @MainActor
    private func drag(_ element: XCUIElement, by distance: CGFloat) {
        let frame = element.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: frame.midX, dy: frame.midY))
        let end = origin.withOffset(CGVector(dx: frame.midX, dy: min(max(frame.midY + distance, 60), app.frame.maxY - 6)))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }
}
