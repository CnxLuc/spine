import UIKit
import XCTest

/// Dan reads a lot and keeps many articles in Spine. One evening he sends it
/// six at once and watches them arrive, reads one halfway and comes back to
/// it, reads another to the end to see what comes next, reads a third whose
/// site keeps most of it for subscribers, reads a short one through, tidies
/// the library, and opens Spine again to check it kept everything. Last, he
/// clears what he won't get to, until all that's left are previews he has
/// read as far as they go.
///
/// The tests run in order, as one evening: each picks up the library the one
/// before it left. The last one empties the simulator again, as the tests
/// after this class expect.
///
/// Each log line that starts with CHECK says whether a problem testers found
/// on 8 December is gone or still there, or whether something that should now
/// be true holds, or that this run can't tell. Where the accessibility tree
/// can't show it, such as blank paper or how full a row's bar is, the check
/// measures the screen's pixels and keeps that screenshot, named
/// "LibraryJourney measured, …".
final class LibraryJourney: Journey {
    static let addresses = [
        "https://www.noahpinion.blog/p/humanity-was-hitting-a-wall-before",
        "https://stratechery.com/2026/aws-reinvent-structural-security-containing-agents/",
        "https://www.lesswrong.com/posts/drteSvhc4fX3Tu9y7/a-cat-belling-problem-for-fdt",
        "https://arstechnica.com/space/2026/12/pentagon-official-confirms-report-of-chinese-space-weapon-demo/",
        "https://blog.ethereum.org/en/2026/11/25/devcon-mumbai-wrap",
        // Le Monde turns a plain request away: Spine should read it in its hidden browser.
        "https://www.lemonde.fr/les-decodeurs/article/2026/12/03/comment-les-futurs-data-centers-en-france-risquent-d-accaparer-l-eau-et-l-electricite_6817826_4355771.html",
    ]

    /// Words that pick out a row, by its site or its title.
    static let halfwayPick = ["Noahpinion", "hitting a wall", "Humanity"]
    /// The piece Spine had to read in its hidden browser.
    static let endPick = ["Le Monde", "lemonde", "data centers", "accaparer"]
    /// A piece whose site keeps most of it for subscribers.
    static let teaserPick = ["Stratechery", "re:Invent", "Structural Security"]
    static let deletePick = ["LessWrong", "Cat-Belling", "cat belling", "FDT"]
    /// The piece that began partway down its story on 8 December.
    static let arsPick = ["Ars Technica", "space weapon"]
    /// One of the two he clears out at the end of the evening, with LessWrong's.
    static let ethereumPick = ["Ethereum", "Devcon"]
    /// Le Monde, Noahpinion and Stratechery keep most of the piece for subscribers.
    static let subscriberPicks = halfwayPick + endPick + teaserPick
    static let sample = "Self-Reliance"
    static let lensNames = ["Read", "Skim", "Supercut", "Outline"]

    /// The words that found the article he reads halfway, for the later tests.
    @MainActor static var halfwayKey = "Noahpinion"
    /// The rows as Spine first lists them, top to bottom, for the next launch to keep.
    @MainActor static var firstOrder: [String] = []

    // MARK: The evening

    @MainActor
    func testA_SendsSixArticlesAndWatchesThemArrive() throws {
        // A new install reads in Auto (Paper by day), at size 19, in Skim.
        // A reset keeps the reader's settings, so without these the classes
        // before this one carry over: ChapterThenLensJourney leaves Night at
        // two sizes larger, and the rows' bars can't be measured in Night.
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineAdd", Self.addresses.joined(separator: " "),
                            "-SpineTheme", "auto", "-SpineSize", "19", "-SpineLens", "skim"])
        let opened = Date()
        XCTAssertTrue(addButton.waitForExistence(timeout: 30), "The library never showed")
        shot("library as Spine opens")
        note("As Spine opens: \(visibleRows())")

        // He watches the rows fill in, glancing now and then.
        var glanced = Date()
        while findingCount() > 0, Date().timeIntervalSince(opened) < 100 {
            if Date().timeIntervalSince(glanced) > 20 {
                shot("library \(seconds(since: opened)) s after opening")
                note("\(seconds(since: opened)) s: \(visibleRows())")
                glanced = Date()
            }
            sleep(2)
        }
        note("The top of the library settled after \(seconds(since: opened)) s")
        sleep(1)
        shot("the top of the library")
        var seen = visibleRows()
        note("Top rows: \(seen)")
        printNativeTree("library")
        checkButtonsHaveNames("the library")

        // The rest of the list.
        listSwipeUp()
        while findingCount() > 0, Date().timeIntervalSince(opened) < 130 { sleep(3) }
        shot("further down the library")
        for label in visibleRows() where !seen.contains(label) { seen.append(label) }
        note("Every row, top to bottom, \(seconds(since: opened)) s after opening:\n" + seen.joined(separator: "\n"))
        Self.firstOrder = seen

        XCTAssertEqual(findingCount(), 0, "Rows were still finding their article \(seconds(since: opened)) s after opening")
        let notReady = seen.filter { !isReady($0) }
        XCTAssertTrue(notReady.isEmpty, "Rows without a reading time: \(notReady)")
        XCTAssertEqual(seen.count, 7, "Expected the six articles and the sample, saw \(seen.count) rows")
        let leMonde = seen.first { $0.localizedCaseInsensitiveContains("Le Monde") || $0.localizedCaseInsensitiveContains("data centers") || $0.localizedCaseInsensitiveContains("lemonde") }
        note("Le Monde's row: \(leMonde ?? "not found")")

        // Ars Technica's piece from its first paragraph: about 850 words, not
        // the 480 after its first ad.
        let ars = seen.first { $0.localizedCaseInsensitiveContains("Ars Technica") || $0.localizedCaseInsensitiveContains("space weapon") }
        let arsMinutes = ars.flatMap { Self.rowMinutes($0) }
        note("Ars Technica's row: \(ars ?? "not found")")
        XCTAssertGreaterThanOrEqual(arsMinutes ?? 0, 4, "Ars Technica's piece reads in \(arsMinutes ?? 0) min: it starts partway down")
        check("[1] Ars Technica's piece starts partway down (its row)", gone: ars == nil ? nil : (arsMinutes ?? 0) >= 4,
              "the row says \(arsMinutes.map { "\($0) min" } ?? "no time"); the whole piece takes about 4")

        // Stratechery's piece is its one-sentence teaser. On 8 December its row
        // said 3 min: the subscription offer, prices and FAQ after the teaser
        // counted as the piece.
        let strat = seen.first { label in Self.teaserPick.contains { label.localizedCaseInsensitiveContains($0) } }
        let stratMinutes = strat.flatMap { Self.rowMinutes($0) }
        note("Stratechery's row: \(strat ?? "not found")")
        check("Stratechery's row counts its subscription offer as the piece (3 min on 8 December)",
              gone: stratMinutes.map { $0 <= 1 },
              "the row says \(stratMinutes.map { "\($0) min" } ?? "no time"); its teaser alone takes 1")
        if strat != nil {
            XCTAssertLessThanOrEqual(stratMinutes ?? 99, 1, "Stratechery's row says \(stratMinutes.map { "\($0) min" } ?? "no time"): more than its teaser")
        }

        // Three of the six are kept for subscribers: their rows say Preview,
        // and no other row does.
        var previews: [String] = []
        for (site, words) in [("Le Monde", Self.endPick), ("Noahpinion", Self.halfwayPick), ("Stratechery", Self.teaserPick)] {
            let row = seen.first { label in words.contains { label.localizedCaseInsensitiveContains($0) } }
            if let row, Self.parts(row).contains("Preview") { previews.append(site) }
        }
        let wholeSayingPreview = seen.filter { label in
            Self.parts(label).contains("Preview") && !Self.subscriberPicks.contains { label.localizedCaseInsensitiveContains($0) }
        }
        check("[0] subscriber-only pieces look complete (their rows)", gone: previews.count == 3 && wholeSayingPreview.isEmpty,
              "rows that say Preview: \(previews), of Le Monde, Noahpinion and Stratechery; whole pieces that say Preview: \(wholeSayingPreview)")
        XCTAssertEqual(previews.count, 3, "Only \(previews) of Le Monde, Noahpinion and Stratechery say Preview on their row")
        XCTAssertTrue(wholeSayingPreview.isEmpty, "Whole pieces say Preview: \(wholeSayingPreview)")
        let signInPrompt = leMonde?.contains("Cet article vous est offert") == true
        check("[0] Le Monde's row shows the site's sign-in prompt", gone: leMonde == nil ? nil : !signInPrompt, "Le Monde's row: \(leMonde ?? "not found")")
        XCTAssertFalse(signInPrompt, "Le Monde's row still shows the site's sign-in prompt")

        // The Ethereum blog writes its summary in Markdown.
        let ethereum = seen.first { $0.localizedCaseInsensitiveContains("Ethereum") || $0.localizedCaseInsensitiveContains("Devcon") }
        let starred = seen.filter { $0.contains("*") }
        check("[6] stray asterisk in the Ethereum row", gone: ethereum == nil ? nil : starred.isEmpty,
              "Ethereum's row: \(ethereum ?? "not found"); rows with a star: \(starred)")
        XCTAssertTrue(starred.isEmpty, "Rows with a Markdown star: \(starred)")

        // The line under the title counts the pieces he can read: a link
        // Spine couldn't open isn't one.
        scrollListToTop()
        let line = headerLine()
        let failed = seen.filter { !isReady($0) && !$0.contains("Finding the article") }
        let readable = seen.count - failed.count
        let counted = line.flatMap { Self.piecesToRead($0) }
        let count = counted.map { String($0) } ?? "nothing"
        note("The line under the title: \(line ?? "none")")
        check("failed links count as pieces to read", gone: failed.isEmpty ? nil : counted == readable,
              failed.isEmpty
                  ? "every link loaded, so no failed link could be counted; the line counts \(count) and \(readable) rows can be read"
                  : "the line counts \(count); \(readable) rows can be read and \(failed.count) failed")
        XCTAssertEqual(counted, readable, "The line under the title, “\(line ?? "none")”, doesn't count the \(readable) pieces he can read")
    }

    /// At the end of a piece its site keeps for subscribers: Spine says it has
    /// only the part the site shows everyone, doesn't call it finished, and
    /// its top bar says “End of preview”, not “0 min left”. walls are the
    /// site's own sign-in and subscription lines, which stay out of the piece.
    /// lastWords, when given, are the words the piece should end on, just
    /// before the note.
    @MainActor
    func expectPreviewEnd(_ end: Page, site: String, walls: [String] = [], lastWords: String? = nil) {
        let preview = staticText(containing: "shows everyone").exists
        note("At the end of \(site)'s piece, the note that Spine has only a preview: \(preview)")
        XCTAssertTrue(preview, "No word at the end that Spine has only the part \(site) shows everyone")
        XCTAssertFalse(end.meter?.hasPrefix("Finished") == true, "The top bar says Finished at the end of a preview: \(end.meter ?? "no meter")")
        let said = preview ? staticText(containing: "shows everyone").label : ""
        let namesSite = said.localizedCaseInsensitiveContains(site)
        let finished = end.meter?.hasPrefix("Finished") == true
        check("[0] \(site) looks complete and is marked Finished (the reader)", gone: preview && namesSite && !finished,
              "the note at the end: “\(said)”; the top bar: “\(end.meter ?? "hidden")”")
        let endOfPreview = end.meter?.hasPrefix("End of preview") == true
        expect("the top bar at the end of a preview says “End of preview” (\(site))", holds: end.meter == nil ? nil : endOfPreview,
               "the top bar: “\(end.meter ?? "hidden")”")
        if end.meter != nil {
            XCTAssertTrue(endOfPreview, "The top bar at the end of \(site)'s preview says “\(end.meter ?? "")”, not “End of preview”")
        }
        let left = walls.filter { inThePage($0) }
        check("\(site)'s own sign-in or subscription lines stay in the piece", gone: left.isEmpty,
              "the site's own lines still in the piece: \(left)")
        XCTAssertTrue(left.isEmpty, "\(site)'s own sign-in or subscription lines are still in the piece: \(left)")

        // What the piece ends on, just before the note. The note's label is
        // set in capitals, and the page's text says it so.
        let texts = pageTexts()
        let noteAt = texts.firstIndex { $0.localizedCaseInsensitiveContains("Only a preview") }
            ?? texts.firstIndex { $0.contains("shows everyone") }
        let last = noteAt.map { Array(texts[max(0, $0 - 3)..<$0]) } ?? []
        note("\(site)'s piece ends on: \(last.map { "“\($0)”" }.joined(separator: " / ")), then the note")
        if let lastWords {
            let endsThere = last.last?.contains(lastWords) == true
            expect("\(site)'s piece ends at its teaser, then says it is a preview",
                   holds: noteAt == nil ? false : endsThere && left.isEmpty,
                   "the last words before the note: “\(last.last ?? "none")”; the teaser ends “\(lastWords)”; the lenses: \(end.lenses)")
        }
        checkNoSignInNudge(site)
    }

    /// No piece shows the line some sites put under a byline, by a date or in
    /// the text, “Already a subscriber? Sign in”: Spine drops it from a free
    /// piece, and a paid piece stops before it. None of the six pages this
    /// journey reads carried that bare line when this check was written, so
    /// it only shows that the line stays out.
    @MainActor
    func checkNoSignInNudge(_ site: String) {
        let shown = inThePage("Already a subscriber")
        check("“Already a subscriber? Sign in” shows in the piece (\(site))", gone: !shown,
              shown ? "the page has the line" : "the page has no such line")
        XCTAssertFalse(shown, "\(site)'s piece shows “Already a subscriber? Sign in”")
    }

    @MainActor
    func testB_ReadsOneHalfwayAndPicksItUpAgain() throws {
        // Later that evening he opens Spine again.
        launch(reset: false)
        XCTAssertTrue(addButton.waitForExistence(timeout: 30), "The library never showed")
        sleep(1)
        shot("library, later that evening")
        let reopened = allRows(shooting: "library, later that evening")
        note("Opened again, top to bottom:\n" + reopened.joined(separator: "\n"))
        // The same order as when the pieces came in, newest first, with the
        // sample essay he didn't add at the bottom.
        if Self.firstOrder.isEmpty {
            check("[2] pieces added at once lose their order on reopening", gone: nil, "the first launch's order wasn't recorded")
        } else {
            let first = Self.firstOrder.map { title(of: $0) }
            let now = reopened.map { title(of: $0) }
            let sampleLast = reopened.last?.contains(Self.sample) == true
            check("[2] pieces added at once lose their order on reopening", gone: now == first && sampleLast,
                  "as they came in: \(first); opened again: \(now)")
            XCTAssertEqual(now, first, "The library's order changed when Spine opened again")
            XCTAssertTrue(sampleLast, "The sample essay isn't at the bottom: \(reopened.last ?? "no rows")")
        }
        guard let found = findRow(preferring: Self.halfwayPick) else {
            XCTFail("No article was ready to read")
            printNativeTree("library with nothing to read")
            return
        }
        let (row, key) = found
        Self.halfwayKey = key
        note("Opening, to read halfway: \(row.label)")
        row.tap()
        guard waitForReader() else {
            shot("the article doesn't open")
            XCTFail("The article didn't open")
            printNativeTree("reader that didn't open")
            return
        }
        let shown = Date()
        sleep(2)
        shot("the article opens")
        checkNotBlank("Noahpinion", since: shown)
        let start = page()
        note("Opened: \(start.summary)")
        printNativeTree("reader")
        checkUpNext(start.upNext, after: "Noahpinion")

        // ChatGPT offers to read it with him. Tonight he just reads.
        if staticText(containing: "Let ChatGPT read this with you").exists {
            tapButton("Not now")
            sleep(1)
            shot("after Not now")
        } else {
            note("No ChatGPT card on opening")
        }

        // He reads down to about the middle.
        scroll(toAbout: 0.5)
        shot("about halfway")
        revealChrome()
        let halfway = page()
        note("About halfway, the bars back: \(halfway.summary)")
        shot("the bars come back")
        checkSpokenMinutes(halfway, at: "halfway through Noahpinion")

        // He stops there for now.
        goBack()
        XCTAssertTrue(addButton.exists, "Didn't get back to the library")
        shot("back in the library")
        note("Library: \(visibleRows())")

        // Later still, he picks it up again. The card is at the top of the
        // list, above where he left it if he opened the piece further down.
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Continue reading")).firstMatch
        if !resume.waitForExistence(timeout: 2) {
            scrollListToTop()
            shot("the top of the library")
            note("Library, from the top: \(visibleRows())")
        }
        if resume.waitForExistence(timeout: 5) {
            note("Continue reading: \(resume.label)")
            resume.tap()
        } else {
            XCTFail("The library has no Continue reading card")
            let again = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", key)).firstMatch
            if again.exists { again.tap() }
        }
        XCTAssertTrue(waitForReader(), "It didn't open again")
        let shownAgain = Date()
        let picked = staticText(containing: "Picked up where you left off").waitForExistence(timeout: 6)
        shot("opened again")
        checkNotBlank("Noahpinion, opened again", since: shownAgain)
        let again = page()
        note("Opened again: \(again.summary); said it picked up: \(picked)")
        XCTAssertTrue(picked, "No word that it picked up where he left off")
        checkSpokenMinutes(again, at: "Noahpinion opened again")
        if let before = halfway.offset, let after = again.offset {
            note("Before closing he was \(Int(before)) pt down; it opened \(Int(after)) pt down")
            XCTAssertLessThan(abs(before - after), 600, "It didn't open where he left off")
        }
        sleep(4)
        shot("a few seconds later")
        goBack()
        shot("library after picking it up")
    }

    @MainActor
    func testC_ReadsAnotherToTheEnd() throws {
        launch(reset: false)
        XCTAssertTrue(addButton.waitForExistence(timeout: 30), "The library never showed")
        sleep(1)
        shot("library")
        // The piece he began waits at the top, with the time it has left.
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Continue reading")).firstMatch
        let cardLabel = card.waitForExistence(timeout: 3) ? card.label : nil
        note("Continue reading: \(cardLabel ?? "no card")")
        guard let found = findRow(preferring: Self.endPick, avoiding: [Self.halfwayKey]) else {
            XCTFail("No other article was ready to read")
            printNativeTree("library with nothing else to read")
            return
        }
        let row = found.row
        note("Opening, to read to the end: \(row.label)")
        row.tap()
        guard waitForReader() else {
            shot("the article doesn't open")
            XCTFail("The article didn't open")
            return
        }
        let shown = Date()
        sleep(2)
        shot("another article opens")
        checkNotBlank("Le Monde", since: shown)
        checkLeMondeOpening()
        let start = page()
        note("Opened: \(start.summary)")
        checkSpokenMinutes(start, at: "Le Monde opens")

        // He reads it all the way down.
        let end = scrollToTheEnd()
        sleep(1)
        shot("the end of the article")
        note("At the end: \(end.summary)")
        expectPreviewEnd(end, site: "Le Monde", walls: ["Il vous reste", "La suite est réservée", "Se connecter", "Inscrivez-vous", "connectez-vous"])

        // What comes next.
        let upNext = upNextButton()
        guard upNext.waitForExistence(timeout: 3) else {
            XCTFail("Nothing comes next at the end of the article")
            note("The page's last buttons: \(app.webViews.firstMatch.buttons.allElementsBoundByIndex.suffix(8).map(\.label))")
            goBack()
            return
        }
        let nextLabel = upNext.label
        note("Up next: \(nextLabel)")
        checkUpNext(nextLabel, after: "Le Monde")
        // When it's the piece he began, it says how long is left, as the
        // library's card does.
        if let cardLabel, nextLabel.localizedCaseInsensitiveContains(title(of: cardLabel)) {
            let cardLeft = minutesLeft(in: cardLabel)
            let nextLeft = minutesLeft(in: nextLabel)
            check("[4] Up next shows a half-read piece's full length", gone: nextLeft != nil && nextLeft == cardLeft,
                  "Up next: “\(nextLabel)”; the library's card: “\(cardLabel)”")
            XCTAssertNotNil(nextLeft, "Up next shows the whole length of a piece he's begun: \(nextLabel)")
            XCTAssertEqual(nextLeft, cardLeft, "Up next and the library's card disagree on the time left")
        } else {
            check("[4] Up next shows a half-read piece's full length", gone: nil,
                  "Up next isn't the piece he began: “\(nextLabel)”; the library's card: “\(cardLabel ?? "none")”")
        }
        // The tap waits for Spine to settle, about 2 seconds, so the clock
        // starts before it and the screen is kept as soon as it returns. On
        // 8 December the query for the word below came first and took 4 s.
        let tapped = Date()
        upNext.tap()
        let first = firstLook("the piece Up next opened", since: tapped, from: "the tap")
        // The word that it picked up his place shows for 5 seconds only.
        let pickedUp = staticText(containing: "Picked up where you left off")
        var picked = pickedUp.exists
        judgeNotBlank("the piece Up next opened", first, opening: app.staticTexts["Opening…"].exists, since: tapped, from: "the tap")
        if !picked { picked = pickedUp.waitForExistence(timeout: 10) }
        shot("Up next opens")
        guard waitForReader() else {
            XCTFail("Up next didn't open an article")
            goBack()
            return
        }
        note("Up next opened: \(page().summary); said it picked up: \(picked)")
        XCTAssertTrue(picked, "No word that it picked up where he left off")

        // He reads that one to the end too.
        let second = scrollToTheEnd()
        sleep(1)
        shot("the end of the next one")
        note("At the end of the next one: \(second.summary)")
        if Self.halfwayPick.contains(where: { nextLabel.localizedCaseInsensitiveContains($0) }) {
            expectPreviewEnd(second, site: "Noahpinion", walls: ["Keep reading with a", "to keep reading", "for paid subscribers"])
        }
        let then = upNextButton()
        if then.waitForExistence(timeout: 3) {
            if !then.isHittable {
                app.webViews.firstMatch.swipeUp()
                sleep(1)
            }
            shot("what comes after it")
            note("Up next after it: \(then.label)")
            checkUpNext(then.label, after: "the next one")
        } else {
            note("Nothing comes next after it")
        }

        goBack()
        shot("library after finishing two")
        note("Library: \(visibleRows())")

        // The ones he finished. Both were previews: Spine has the rest of
        // neither, so neither counts as read.
        let finished = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Finished ·")).firstMatch
        var finishedRows: [String] = []
        if scrollTo(finished) {
            note("The finished section: \(finished.label)")
            finished.tap()
            sleep(1)
            listSwipeUp()
            shot("the finished pieces")
            let shown = visibleRows()
            note("With the finished pieces: \(shown)")
            finishedRows = shown.filter { Self.parts($0).contains("Finished") }
        } else {
            shot("no finished section")
            note("No Finished section after reading two previews to the end")
        }
        scrollListToTop()
        let rows = allRows(shooting: "the library after reading two previews")
        let read = rows.filter { label in (Self.endPick + Self.halfwayPick).contains { label.localizedCaseInsensitiveContains($0) } }
        let marked = (read + finishedRows).filter { Self.parts($0).contains("Finished") }
        let sayPreview = read.filter { Self.parts($0).contains("Preview") }
        note("The two he read to the end, in the library:\n" + read.joined(separator: "\n"))
        check("[0] previews marked Finished (the library)", gone: read.count == 2 ? marked.isEmpty && sayPreview.count == 2 : (marked.isEmpty ? nil : false),
              "rows marked Finished: \(marked); of the two he read, \(sayPreview.count) say Preview")
        XCTAssertTrue(marked.isEmpty, "Previews marked Finished: \(marked)")

        // Each row shows how far he got: to the end of what Spine has. On
        // 8 December they looked as if he'd never opened them.
        checkPreviewRead("Le Monde", words: Self.endPick)
        if Self.halfwayPick.contains(where: { nextLabel.localizedCaseInsensitiveContains($0) }) {
            checkPreviewRead("Noahpinion", words: Self.halfwayPick)
        }
        checkPiecesToRead("after reading two previews to the end")
    }

    @MainActor
    func testD_ReadsOneKeptForSubscribers() throws {
        launch(reset: false)
        XCTAssertTrue(addButton.waitForExistence(timeout: 30), "The library never showed")
        sleep(1)
        shot("library")
        guard let found = findRow(preferring: Self.teaserPick, avoiding: [Self.halfwayKey]) else {
            XCTFail("No article was ready to read")
            return
        }
        note("Opening, to read through: \(found.row.label)")
        found.row.tap()
        guard waitForReader() else {
            shot("the article doesn't open")
            XCTFail("The article didn't open")
            return
        }
        let shown = Date()
        sleep(2)
        shot("the third article opens")
        checkNotBlank("Stratechery", since: shown)
        note("Opened: \(page().summary)")
        let end = scrollToTheEnd()
        sleep(1)
        shot("the end of the third article")
        note("At the end: \(end.summary)")
        // On 8 December the subscription offer, its prices and FAQ followed
        // the teaser inside the piece. Round 5 ends the piece at the teaser.
        expectPreviewEnd(end, site: "Stratechery",
                         walls: ["for full access", "Subscribe to Stratechery Plus", "Already subscribed", "With Stratechery Plus", "/ month", "gifts page"],
                         lastWords: "open weights model")
        checkUpNext(end.upNext, after: "Stratechery")
        goBack()
        checkPreviewRead("Stratechery", words: Self.teaserPick)

        // Before tidying up he looks at how the Ars Technica piece begins.
        scrollListToTop()
        if glanceAtTheArsPiece() {
            // It's short, and Spine has all of it: he reads on to the end.
            readTheArsPieceToTheEnd()
        }
    }

    @MainActor
    func testE_TidiesUpAndOpensSpineAgain() throws {
        launch(reset: false)
        XCTAssertTrue(addButton.waitForExistence(timeout: 30), "The library never showed")
        sleep(1)
        shot("library before tidying")
        let listed = allRows(shooting: "library before tidying")
        note("Before tidying, the whole list:\n" + listed.joined(separator: "\n"))

        // One he won't read after all: a swipe, then a change of heart.
        if let found = findRow(preferring: Self.deletePick, avoiding: [Self.halfwayKey]) {
            let (row, key) = found
            let was = listed.firstIndex { $0.localizedCaseInsensitiveContains(key) }
            note("Deleting, then undoing: \(row.label)")
            deleteWithSwipe(row, shooting: "swiped left")
            let undo = app.buttons["Undo"]
            let offered = undo.waitForExistence(timeout: 2)
            shot("deleted, Undo offered")
            if offered { undo.tap() } else { XCTFail("No Undo after deleting") }
            sleep(1)
            shot("after Undo")
            note("After Undo, on screen: \(visibleRows())")
            // Where it went: he looks down the list for it.
            let rows = allRows(shooting: "after Undo")
            let place = rows.firstIndex { $0.localizedCaseInsensitiveContains(key) }
            note("After Undo, the whole list:\n" + rows.joined(separator: "\n"))
            note("“\(key)” is back at row \(place.map { String($0 + 1) } ?? "none") of \(rows.count)")
            XCTAssertNotNil(place, "Undo didn't bring “\(key)” back")
            let wasRow = was.map { String($0 + 1) } ?? "none"
            let isRow = place.map { String($0 + 1) } ?? "none"
            check("[3] Undo puts a deleted piece back at the bottom", gone: was == nil ? nil : place == was,
                  "“\(key)” was row \(wasRow) of \(listed.count) before the delete, and is row \(isRow) of \(rows.count) after Undo")
            XCTAssertEqual(place, was, "Undo put “\(key)” back at row \(isRow), not row \(wasRow) where it was")
        } else {
            XCTFail("No article to delete")
        }

        // The sample essay, which he doesn't need.
        let sample = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", Self.sample)).firstMatch
        scrollTo(sample)
        shot("the sample essay")
        if sample.exists {
            deleteWithSwipe(sample, shooting: "the sample swiped")
            shot("the sample deleted")
        } else {
            XCTFail("No sample essay in the library")
        }
        sleep(6)
        shot("the toast has gone")
        let before = allRows()
        note("Before opening Spine again:\n" + before.joined(separator: "\n"))
        XCTAssertFalse(before.contains { $0.contains(Self.sample) }, "The sample is still in the library")

        // He opens Spine again.
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(addButton.waitForExistence(timeout: 30), "The library never showed")
        sleep(1)
        shot("Spine opened again")
        let after = allRows(shooting: "Spine opened again")
        note("After opening Spine again:\n" + after.joined(separator: "\n"))
        expect("the library keeps its rows and their order when Spine opens again", holds: after == before,
               "before: \(before.map { title(of: $0) }); after: \(after.map { title(of: $0) })")
        XCTAssertEqual(after, before, "The library changed when Spine opened again")
        XCTAssertFalse(after.contains { $0.contains(Self.sample) }, "The sample came back")

        tryLandscape("the library with the phone on its side")

        // Before he puts the phone down he starts to add one more, typing the
        // site's name rather than its link.
        tryAWordForALink("noahpinion")

        // He has read what Spine has of the Stratechery piece and won't
        // subscribe tonight, so he marks it finished himself.
        markAPreviewFinished()

        // It's late. He won't get to the LessWrong post or the Devcon recap
        // this week after all, so he clears them out. What's left to read are
        // the previews he has read as far as they go.
        clearAllButReadPreviews()

        // Leave the simulator as the tests after this one expect: nothing saved.
        app.terminate()
        launch(reset: true)
        app.terminate()
    }

    // MARK: The problems found on 8 December

    /// A line in the log that says plainly whether a problem is gone: true
    /// for gone, false for still there, nil when this run can't tell.
    func check(_ problem: String, gone: Bool?, _ detail: String) {
        let verdict = gone.map { $0 ? "gone" : "STILL THERE" } ?? "cannot tell"
        note("CHECK \(problem): \(verdict). \(detail)")
    }

    /// A line in the log that says plainly whether something that should now
    /// be true holds: true, false, or nil when this run can't tell.
    func expect(_ point: String, holds: Bool?, _ detail: String) {
        let verdict = holds.map { $0 ? "holds" : "FAILS" } ?? "cannot tell"
        note("CHECK \(point): \(verdict). \(detail)")
    }

    /// Known on this build: Le Monde's piece opens with the site's date line,
    /// “Publié le … modifié le …”, which repeats the date under the byline,
    /// and its kicker runs into the words after it, “Enquête« Black-out”. The
    /// screenshot “another article opens” shows both.
    @MainActor
    func checkLeMondeOpening() {
        let texts = pageTexts()
        let date = texts.first { $0.localizedCaseInsensitiveContains("publié le") || $0.localizedCaseInsensitiveContains("modifié le") }
        check("Le Monde's piece opens with the site's date line (known)", gone: texts.isEmpty ? nil : date == nil,
              "the date line: “\(date.map { String($0.prefix(90)) } ?? "none")”")
        let kicker = texts.firstIndex { $0.lowercased().hasPrefix("enquête") }
        let words = kicker.map { texts[$0..<min(texts.count, $0 + 2)].map { String($0.prefix(50)) } } ?? []
        let joined = words.first?.lowercased().hasPrefix("enquête«") == true
        let spaced = words.first?.lowercased().hasPrefix("enquête «") == true
        check("Le Monde's kicker runs into the next words, “Enquête« Black-out” (known)", gone: joined ? false : (spaced ? true : nil),
              "the kicker and the words after it: \(words.map { "“\($0)”" }); the screenshot shows how they sit")
    }

    /// Up next offers his own pieces before the sample essay he never added.
    @MainActor
    func checkUpNext(_ label: String?, after piece: String) {
        let sample = label?.contains(Self.sample) == true
        check("[2] the sample essay becomes Up next (at the end of \(piece))", gone: label == nil ? nil : !sample, "Up next: \(label ?? "none")")
        XCTAssertFalse(sample, "Up next at the end of \(piece) offers the sample essay ahead of his own pieces: \(label ?? "")")
    }

    /// VoiceOver says "1 minute", not "1 minutes", in the top bar and the
    /// lenses. Only a count of 1 can show it.
    func checkSpokenMinutes(_ page: Page, at place: String) {
        let spoken = [page.meter].compactMap { $0 } + page.lenses
        let wrong = spoken.filter { $0.range(of: #"\b1 minutes\b"#, options: .regularExpression) != nil }
        let one = spoken.contains { $0.range(of: #"\b1 minute\b"#, options: .regularExpression) != nil }
        check("[5] VoiceOver says “1 minutes left” (\(place))", gone: !wrong.isEmpty ? false : (one ? true : nil),
              "top bar “\(page.meter ?? "hidden")”; lenses \(page.lenses)")
        XCTAssertTrue(wrong.isEmpty, "VoiceOver says “1 minutes” \(place): \(wrong)")
    }

    /// Opens the Ars Technica piece and looks at how it begins. True when the
    /// piece is open, to read on.
    @MainActor
    func glanceAtTheArsPiece() -> Bool {
        let problem = "[1] Ars Technica's piece starts partway down (the reader)"
        guard let found = findRow(preferring: Self.arsPick), Self.arsPick.contains(found.key) else {
            XCTFail("No Ars Technica piece was ready to open")
            check(problem, gone: nil, "its row wasn't ready to open")
            return false
        }
        note("Opening, to see how it begins: \(found.row.label)")
        found.row.tap()
        guard waitForReader() else {
            shot("the Ars Technica piece doesn't open")
            XCTFail("The Ars Technica piece didn't open")
            check(problem, gone: nil, "it didn't open")
            return false
        }
        let shown = Date()
        sleep(2)
        shot("the Ars Technica piece opens")
        checkNotBlank("Ars Technica", since: shown)
        let opening = webText(containing: "China has tested a space-based weapon")
        let later = webText(containing: "These types of orbiting weapons")
        let hasOpening = opening.waitForExistence(timeout: 5)
        // He nudges the page up until its first paragraph is in view.
        let height = app.frame.height
        var nudges = 0
        while hasOpening, opening.frame.minY > height * 0.6, nudges < 3 {
            nudgeUp()
            nudges += 1
        }
        shot("how the Ars Technica piece begins")
        let start = page()
        note("The Ars Technica piece: \(start.summary)")
        let minutes = start.lenses.first { $0.hasPrefix("Read ") }.flatMap { Self.minutes(in: $0) }
        let openingAt = hasOpening ? Int(opening.frame.minY) : nil
        let laterAt = later.exists ? Int(later.frame.minY) : nil
        let laterFirst = openingAt != nil && laterAt != nil && laterAt! < openingAt!
        check(problem, gone: hasOpening && !laterFirst && (minutes ?? 0) >= 4,
              "“China has tested a space-based weapon…” at \(openingAt.map { "\($0) pt" } ?? "nowhere"); “These types of orbiting weapons…” at \(laterAt.map { "\($0) pt" } ?? "nowhere"); the Read lens says \(minutes.map { "\($0) min" } ?? "nothing")")
        XCTAssertTrue(hasOpening, "The Ars Technica piece has no “China has tested a space-based weapon…”")
        XCTAssertFalse(laterFirst, "The Ars Technica piece begins further down its story")
        XCTAssertGreaterThanOrEqual(minutes ?? 0, 4, "The Ars Technica piece reads in \(minutes ?? 0) min, not about 4")
        return true
    }

    /// Reads the open Ars Technica piece to its end and goes back. Spine has
    /// all of it, so the top bar says Finished there, and its row goes under
    /// Finished, says so, and has no bar. The journey had no such check after
    /// ffe628a, which took out the Finished checks meant for previews.
    @MainActor
    func readTheArsPieceToTheEnd() {
        let end = scrollToTheEnd()
        sleep(1)
        shot("the end of the Ars Technica piece")
        note("At the end of the Ars Technica piece: \(end.summary)")
        let finished = end.meter?.hasPrefix("Finished") == true
        let previewNote = staticText(containing: "shows everyone").exists
        expect("a whole piece read to its end says Finished (the top bar at the end of Ars Technica)",
               holds: end.meter == nil ? nil : finished && !previewNote,
               "the top bar: “\(end.meter ?? "hidden")”; a note that Spine has only a preview: \(previewNote)")
        if end.meter != nil {
            XCTAssertTrue(finished, "The top bar at the end of the Ars Technica piece says “\(end.meter ?? "")”, not Finished")
        }
        XCTAssertFalse(previewNote, "The Ars Technica piece, which Spine has whole, ends with the note for a preview")
        // A free piece reads whole: nothing in it asks subscribers to sign in.
        checkNoSignInNudge("Ars Technica, a free piece read whole")
        checkUpNext(end.upNext, after: "Ars Technica")
        goBack()
        shot("library after finishing the Ars Technica piece")

        // Its row goes under Finished, the only one there: the previews he
        // read to their end aren't finished.
        let point = "a whole piece read to its end says Finished (its row, Ars Technica)"
        guard let heading = openFinishedSection() else {
            expect(point, holds: false, "the library has no Finished section")
            XCTFail("No Finished section after reading the Ars Technica piece to its end")
            return
        }
        let count = Self.finishedCount(heading)
        expect("previews read to their end are never marked Finished (the Finished section)", holds: count.map { $0 == 1 },
               "the section's heading: “\(heading)”; only the Ars Technica piece should be under it")
        XCTAssertEqual(count, 1, "The Finished section doesn't hold the Ars Technica piece alone: “\(heading)”")
        guard let row = showRow(Self.arsPick, finished: true) else {
            shot("no Ars Technica row under Finished")
            expect(point, holds: false, "no Ars Technica row under Finished")
            XCTFail("The Ars Technica piece isn't under Finished")
            return
        }
        shot("the Ars Technica piece under Finished")
        checkFloatingButtons("the list scrolled to the Ars Technica row under Finished")
        let label = row.label
        let bar = bar(under: row, "the Ars Technica row under Finished")
        let saysFinished = Self.parts(label).contains("Finished")
        expect(point, holds: saysFinished ? bar.isAbsent : false, "the row: “\(label)”; under it: \(bar)")
        XCTAssertTrue(saysFinished, "The Ars Technica row under Finished doesn't say Finished: \(label)")
        if case .filled(let share) = bar {
            XCTFail("The finished Ars Technica row has a bar, \(Int((share * 100).rounded()))% full")
        }
        checkPiecesToRead("after finishing the Ars Technica piece")
    }

    /// A preview he read as far as Spine has it: its row says “Read as far as
    /// it goes” over a full bar, and isn't finished. On 8 December such rows
    /// had no bar and looked unopened.
    @MainActor
    func checkPreviewRead(_ site: String, words: [String]) {
        let point = "a preview read to its end shows a full bar and “Read as far as it goes” on its row (\(site))"
        guard let row = showRow(words) else {
            shot("no row for \(site) to read")
            expect(point, holds: false, "\(site) has no row among the pieces to read")
            XCTFail("\(site)'s row isn't among the pieces to read")
            return
        }
        shot("\(site)'s row, read to its end")
        let label = row.label
        let says = label.contains("Read as far as it goes")
        let finished = Self.parts(label).contains("Finished")
        let bar = bar(under: row, "\(site)'s row, read to its end")
        expect(point, holds: says && !finished ? bar.isFull : false, "the row: “\(label)”; under it: \(bar)")
        XCTAssertTrue(says, "\(site)'s row doesn't say “Read as far as it goes”: \(label)")
        XCTAssertFalse(finished, "\(site)'s row says Finished: \(label)")
        switch bar {
        case .absent: XCTFail("\(site)'s row has no bar")
        case .filled(let share): XCTAssertGreaterThanOrEqual(share, 0.95, "\(site)'s bar is \(Int((share * 100).rounded()))% full")
        case .unmeasured: break
        }
    }

    /// The line under the title counts the pieces left to read: not a preview
    /// read as far as it goes, nor a finished piece, nor a link Spine couldn't
    /// open.
    @MainActor
    func checkPiecesToRead(_ moment: String) {
        let rows = allRows()
        let toRead = rows.filter { isReady($0) && !$0.contains("Read as far as it goes") && !Self.parts($0).contains("Finished") }
        let readPreviews = rows.filter { $0.contains("Read as far as it goes") }
        let line = headerLine()
        shot("the line under the title, \(moment)")
        let counted = line.flatMap { Self.piecesToRead($0) }
        expect("previews read to their end aren't counted in “N pieces to read” (\(moment))",
               holds: line == nil ? nil : counted == toRead.count,
               "the line: “\(line ?? "none")”; \(toRead.count) rows left to read; \(readPreviews.count) previews read as far as they go: \(readPreviews.map { title(of: $0) })")
        XCTAssertEqual(counted, toRead.count, "The line under the title, “\(line ?? "none")”, doesn't count the \(toRead.count) pieces left to read")
    }

    /// He marks the Stratechery preview finished with a swipe. It goes under
    /// Finished and says so, with no bar under it, like every finished row.
    @MainActor
    func markAPreviewFinished() {
        let point = "a preview marked finished by hand shows Finished and no bar (Stratechery)"
        guard let row = showRow(Self.teaserPick) else {
            shot("no Stratechery row to mark finished")
            expect(point, holds: nil, "Stratechery has no row among the pieces to read")
            XCTFail("No Stratechery row to mark finished")
            return
        }
        note("Marking finished: \(row.label)")
        shot("Stratechery before he marks it finished")
        finishWithSwipe(row, shooting: "Stratechery swiped right")
        shot("Stratechery marked finished")
        openFinishedSection()
        var done = showRow(Self.teaserPick, finished: true)
        if done == nil {
            // The section may have been open already, and the tap closed it.
            openFinishedSection()
            done = showRow(Self.teaserPick, finished: true)
        }
        guard let done else {
            shot("no Stratechery row under Finished")
            expect(point, holds: false, "no Stratechery row under Finished; to read: \(visibleRows())")
            XCTFail("Stratechery isn't under Finished after he marked it finished")
            return
        }
        shot("Stratechery under Finished")
        checkFloatingButtons("the list scrolled to the Stratechery row under Finished")
        let label = done.label
        let bar = bar(under: done, "the Stratechery row under Finished")
        let saysFinished = Self.parts(label).contains("Finished") && !label.contains("Read as far as it goes")
        expect(point, holds: saysFinished ? bar.isAbsent : false, "the row: “\(label)”; under it: \(bar)")
        XCTAssertTrue(saysFinished, "Stratechery's row under Finished doesn't say Finished: \(label)")
        if case .filled(let share) = bar {
            XCTFail("Stratechery's finished row still has a bar, \(Int((share * 100).rounded()))% full")
        }
    }

    /// He deletes the two pieces he hasn't begun. What's left to read are
    /// previews he has read as far as they go, still under To read, and the
    /// line under the title says why: “All read, as far as the previews go.”
    /// On 8 December it said “All read.” alone, over a To read list of two.
    @MainActor
    func clearAllButReadPreviews() {
        for (name, words) in [("LessWrong", Self.deletePick), ("Ethereum", Self.ethereumPick)] {
            guard let row = showRow(words) else {
                note("No \(name) row to delete")
                continue
            }
            note("Deleting: \(row.label)")
            deleteWithSwipe(row, shooting: "\(name) swiped left")
            sleep(1)
        }
        // The Undo toast goes.
        sleep(6)
        scrollListToTop()
        shot("all read")
        let line = headerLine()
        let heading = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "To read")).firstMatch.exists
        let rows = allRows(shooting: "all read")
        let toRead = rows.filter { isReady($0) && !Self.parts($0).contains("Finished") }
        let onlyReadPreviews = !toRead.isEmpty && toRead.allSatisfy { $0.contains("Read as far as it goes") }
        let wanted = "All read, as far as the previews go. Share an article to Spine to add it."
        let says = line?.contains(wanted) == true
        let bare = line?.contains("All read. Share an article") == true
        let under = "the line under the title: “\(line ?? "none")”; a To read heading: \(heading ? "yes" : "no"); under it: \(toRead.map { title(of: $0) })"
        expect("a list holding only previews read to their end says “\(wanted)”", holds: onlyReadPreviews ? says : nil, under)
        check("“All read” alone sits above a To read list of previews (8 December)", gone: onlyReadPreviews ? says && !bare : nil, under)
        if onlyReadPreviews {
            XCTAssertTrue(says, "With only previews read as far as they go left to read, the line under the title says “\(line ?? "nothing")”")
        } else {
            note("The list still holds more than previews read to their end: \(toRead)")
        }
    }

    // MARK: What the screen shows

    /// Whether an opened piece shows its words about 2 seconds after it
    /// opened, not blank paper. On 8 December Noahpinion and Le Monde showed
    /// blank paper then (A53649E4, E551477E) while the tree held their text,
    /// so this measures the screen: the share of ink between the top bar and
    /// the middle of the screen, where the title or the text is. Blank paper
    /// had none; a page of text has about 5 to 10%.
    @MainActor
    func checkNotBlank(_ piece: String, since opened: Date) {
        let first = firstLook(piece, since: opened)
        judgeNotBlank(piece, first, opening: app.staticTexts["Opening…"].exists, since: opened)
    }

    /// The screen about 2 seconds after the moment given, kept and measured
    /// at once: what follows can take seconds to query on a long page.
    @MainActor
    func firstLook(_ piece: String, since opened: Date, from moment: String = "it opened") -> (seconds: String, share: Double?) {
        let wait = 2 - Date().timeIntervalSince(opened)
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        return inkSinceOpening(piece, since: opened, from: moment)
    }

    @MainActor
    func judgeNotBlank(_ piece: String, _ first: (seconds: String, share: Double?), opening: Bool, since opened: Date,
                       from moment: String = "it opened") {
        let problem = "a piece shows blank paper 2 s after it opens (\(piece))"
        guard let share = first.share else {
            check(problem, gone: nil, "the screen couldn't be measured")
            return
        }
        let shows = share > 0.005 && !opening
        var detail = "\(first.seconds) s after \(moment), \(Self.percent(share)) of the page between the top bar and the middle of the screen is ink"
        if opening { detail += ", and it still says Opening…" }
        if !shows {
            sleep(3)
            let later = inkSinceOpening(piece, since: opened, from: moment)
            detail += "; \(later.seconds) s after, \(later.share.map { Self.percent($0) } ?? "not measured")"
        }
        check(problem, gone: shows, detail)
        XCTAssertTrue(shows, "\(piece) shows blank paper about 2 s after \(moment): \(detail)")
    }

    @MainActor
    func inkSinceOpening(_ piece: String, since opened: Date, from moment: String = "it opened") -> (seconds: String, share: Double?) {
        let seconds = String(format: "%.1f", Date().timeIntervalSince(opened))
        let pixels = measure("\(piece), \(seconds) s after \(moment)")
        return (seconds, pixels?.inkShare(from: 110, to: Double(app.frame.height) * 0.45))
    }

    /// The bar under a library row in full view, from the screen's pixels:
    /// the tree doesn't hold it.
    @MainActor
    fileprivate func bar(under row: XCUIElement, _ name: String) -> RowBar {
        let frame = row.frame
        guard let pixels = measure(name) else { return .unmeasured("the screen couldn't be measured") }
        return pixels.bar(in: frame)
    }

    /// Keeps a screenshot with the run, named “LibraryJourney measured, …”,
    /// and returns its pixels to measure.
    @MainActor
    fileprivate func measure(_ name: String) -> ScreenPixels? {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "LibraryJourney measured, \(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        note("Measured the screen, kept as “LibraryJourney measured, \(name)”")
        guard let image = screenshot.image.cgImage else { return nil }
        return ScreenPixels(image, pointHeight: Double(app.frame.height))
    }

    static func percent(_ share: Double) -> String {
        String(format: "%.1f%%", share * 100)
    }

    /// The count in the Finished section's heading, such as “Finished · 2”.
    static func finishedCount(_ heading: String) -> Int? {
        guard let range = heading.range(of: #"(?<=Finished · )\d+"#, options: .regularExpression) else { return nil }
        return Int(heading[range])
    }

    /// Types a word that isn't a link into Add and taps Add, as people do.
    @MainActor
    func tryAWordForALink(_ word: String) {
        addButton.tap()
        let field = app.textFields.firstMatch
        guard field.waitForExistence(timeout: 5) else {
            shot("Add doesn't open")
            XCTFail("Add a link didn't open")
            check("a word that isn't a link gets no explanation", gone: nil, "Add a link didn't open")
            return
        }
        field.tap()
        field.typeText(word)
        app.buttons.matching(NSPredicate(format: "label == %@", "Add")).firstMatch.tap()
        let hint = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "a web address")).firstMatch
        let explained = hint.waitForExistence(timeout: 3)
        shot("Add with a word that isn't a link")
        check("a word that isn't a link gets no explanation", gone: explained,
              explained ? "Spine says: “\(hint.label)”" : "nothing says why Add didn't add “\(word)”")
        XCTAssertTrue(explained, "Nothing says why “\(word)” wasn't added")
        let cancel = app.buttons["Cancel"]
        if cancel.exists { cancel.tap() } else { app.swipeDown() }
        sleep(1)
    }

    /// The parts of a row's label: site, title, summary, time and so on.
    static func parts(_ label: String) -> [String] {
        label.components(separatedBy: ", ")
    }

    /// The count in the line under the library's title.
    static func piecesToRead(_ line: String) -> Int? {
        if line.contains("Nothing to read") || line.contains("All read") { return 0 }
        guard let range = line.range(of: #"\d+(?= pieces? to read)"#, options: .regularExpression) else { return nil }
        return Int(line[range])
    }

    /// The minutes in a library row's label, such as "…, 4 min, ·, Preview".
    static func rowMinutes(_ label: String) -> Int? {
        guard let range = label.range(of: #"\d+(?= min\b)"#, options: .regularExpression) else { return nil }
        return Int(label[range])
    }

    /// The minutes in a lens's label and value, such as "Read 4 minutes, chosen".
    static func minutes(in text: String) -> Int? {
        guard let range = text.range(of: #"\d+(?= minutes?\b)"#, options: .regularExpression) else { return nil }
        return Int(text[range])
    }

    /// The minutes left in a label such as "Noahpinion · 1 min left".
    func minutesLeft(in label: String) -> Int? {
        guard let range = label.range(of: #"\d+(?= min left)"#, options: .regularExpression) else { return nil }
        return Int(label[range])
    }

    // MARK: The library

    @MainActor var addButton: XCUIElement { app.buttons["Add a link"] }

    @MainActor
    func findingCount() -> Int {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Finding the article")).count
    }

    /// The line under the library's title, such as "Spine, 7 pieces to read"
    /// or "Spine, All read. Share an article to Spine to add it."
    @MainActor
    func headerLine() -> String? {
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@",
                                                        "piece to read", "pieces to read", "Nothing to read", "All read")).firstMatch
        return line.waitForExistence(timeout: 3) ? line.label : nil
    }

    /// A row is ready once it says how long it takes.
    func isReady(_ label: String) -> Bool {
        !label.contains("Finding the article") && label.range(of: #"\b\d+ min\b"#, options: .regularExpression) != nil
    }

    /// The labels of the list's rows on screen, top to bottom, from one snapshot.
    @MainActor
    func visibleRows() -> [String] {
        guard let root = try? app.snapshot() else { return [] }
        let height = root.frame.height
        var rows: [(y: CGFloat, label: String)] = []
        func walk(_ node: any XCUIElementSnapshot, inList: Bool) {
            let inside = inList || node.elementType == .collectionView
            if inside, node.elementType == .button, !node.label.isEmpty {
                let skip = node.label.hasPrefix("Finished ·") || ["Delete", "Finished", "Not finished", "Undo"].contains(node.label)
                if !skip, node.frame.maxY > 0, node.frame.minY < height { rows.append((node.frame.minY, node.label)) }
                return
            }
            for child in node.children { walk(child, inList: inside) }
        }
        walk(root, inList: false)
        return rows.sorted { $0.y < $1.y }.map(\.label)
    }

    /// Every row, from the top of the list down and back up again. It starts
    /// at the top: on 8 December it started where showRow had left the list,
    /// and missed the top row.
    @MainActor
    func allRows(shooting name: String? = nil) -> [String] {
        scrollListToTop()
        var seen: [String] = []
        for pass in 0..<3 {
            for label in visibleRows() where !seen.contains(label) { seen.append(label) }
            guard pass < 2 else { break }
            listSwipeUp()
            if let name { shot("\(name), further down") }
        }
        scrollListToTop()
        return seen
    }

    /// The first row ready to read with one of the words, scrolling down the
    /// list to find it; failing that, the first one ready at the top.
    @MainActor
    func findRow(preferring words: [String], avoiding avoid: [String] = []) -> (row: XCUIElement, key: String)? {
        var fallback: String?
        for pass in 0..<3 {
            let rows = visibleRows().filter { label in
                isReady(label) && !label.hasPrefix("Continue reading") && !label.contains(Self.sample)
                    && !avoid.contains { label.localizedCaseInsensitiveContains($0) }
            }
            if let label = rows.first(where: { label in words.contains { label.localizedCaseInsensitiveContains($0) } }),
               let key = words.first(where: { label.localizedCaseInsensitiveContains($0) }) {
                return (app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch, key)
            }
            if pass == 0 { fallback = rows.first }
            if pass < 2 { listSwipeUp() }
        }
        scrollListToTop()
        guard let fallback else { return nil }
        let key = title(of: fallback)
        note("None of \(words) is ready; taking \(fallback)")
        return (app.buttons.matching(NSPredicate(format: "label CONTAINS %@", key)).firstMatch, key)
    }

    /// The title in a row's label, which reads "site, [New,] title, …", or
    /// "Continue reading, title, …" on the card.
    func title(of label: String) -> String {
        var parts = label.components(separatedBy: ", ").filter { $0 != "New" }
        if parts.first == "Continue reading" { parts.removeFirst() } else if parts.count > 1 { parts.removeFirst() }
        return String((parts.first ?? label).prefix(40))
    }

    @MainActor
    func listSwipeUp() {
        let list = app.collectionViews.firstMatch
        let target: XCUIElement = list.exists ? list : app
        target.swipeUp()
        sleep(1)
    }

    @MainActor
    func scrollListToTop() {
        let list = app.collectionViews.firstMatch
        let target: XCUIElement = list.exists ? list : app
        for _ in 0..<3 { target.swipeDown(velocity: .fast) }
        sleep(1)
    }

    /// Scrolls down the list until the element is on screen.
    @MainActor
    @discardableResult
    func scrollTo(_ element: XCUIElement, swipes: Int = 3) -> Bool {
        for _ in 0..<swipes {
            if element.exists && element.isHittable { return true }
            listSwipeUp()
        }
        return element.exists && element.isHittable
    }

    /// A swipe to the left, and Delete if the swipe doesn't delete by itself.
    @MainActor
    func deleteWithSwipe(_ row: XCUIElement, shooting name: String) {
        row.swipeLeft()
        let undo = app.buttons["Undo"]
        let delete = app.buttons.matching(NSPredicate(format: "label == %@", "Delete")).firstMatch
        let deadline = Date().addingTimeInterval(3)
        while !undo.exists, !delete.exists, Date() < deadline { usleep(200_000) }
        if delete.exists, !undo.exists {
            shot(name)
            delete.tap()
        } else {
            note("The swipe deleted it by itself: Undo \(undo.exists), Delete \(delete.exists)")
        }
    }

    /// A swipe to the right, and Finished if the swipe doesn't finish it by
    /// itself; failing both, Mark as finished from the long-press menu.
    @MainActor
    func finishWithSwipe(_ row: XCUIElement, shooting name: String) {
        let label = row.label
        row.swipeRight()
        let finish = app.buttons.matching(NSPredicate(format: "label == %@", "Finished")).firstMatch
        if finish.waitForExistence(timeout: 3) {
            shot(name)
            finish.tap()
        } else {
            note("The swipe marked it finished by itself")
        }
        sleep(1)
        let still = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
        if still.exists, !Self.parts(still.label).contains("Finished") {
            note("Still not finished after the swipe; marking it from the long-press menu")
            still.press(forDuration: 1.2)
            let mark = app.buttons["Mark as finished"]
            if mark.waitForExistence(timeout: 3) { mark.tap() } else { XCTFail("No “Mark as finished” in the long-press menu") }
            sleep(1)
        }
    }

    /// Scrolls the list until the row with one of the words is in full view,
    /// below the floating buttons and above the Undo toast while it shows: a
    /// row to read, or with finished, a row under Finished. The list's last
    /// row can't rise above the home indicator's inset, so a row that stays
    /// put after a drag and is whole on screen counts as in view.
    @MainActor
    func showRow(_ words: [String], finished: Bool = false) -> XCUIElement? {
        scrollListToTop()
        let height = app.frame.height
        var last: CGRect?
        for _ in 0..<8 {
            let label = visibleRows().first { label in
                !label.hasPrefix("Continue reading") && Self.parts(label).contains("Finished") == finished
                    && words.contains { label.localizedCaseInsensitiveContains($0) }
            }
            guard let label else {
                dragList(by: height * 0.45)
                last = nil
                continue
            }
            let row = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
            let frame = row.frame
            let floor = app.buttons["Undo"].exists ? height - 100 : height - 40
            if frame.minY >= 110, frame.maxY <= floor { return row }
            if let last, abs(last.minY - frame.minY) < 2, frame.minY >= 110, frame.maxY <= height {
                note("“\(label)” is the list's last row: its foot stays at \(Int(frame.maxY)) of \(Int(height)) points")
                return row
            }
            last = frame
            dragList(by: frame.maxY > floor ? frame.maxY - (height - 160) : frame.minY - 160)
        }
        return nil
    }

    /// Drags the list up by about so many points, or down for fewer than
    /// none, slowly and holding at the end, so it stops where the finger does.
    @MainActor
    func dragList(by points: CGFloat) {
        let height = app.frame.height
        let from: CGFloat = points > 0 ? 0.85 : 0.25
        let to = min(0.95, max(0.15, from - points / height))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
    }

    /// Known on this build: the floating Settings and + buttons sit over the
    /// rows that scroll under them. Names the row text under each button,
    /// from one snapshot, with a screenshot of the same moment.
    @MainActor
    func checkFloatingButtons(_ moment: String) {
        guard let root = try? app.snapshot() else { return }
        shot("the floating buttons, \(moment)")
        var buttons: [(name: String, frame: CGRect)] = []
        var texts: [(label: String, frame: CGRect)] = []
        func walk(_ node: any XCUIElementSnapshot, inList: Bool) {
            let inside = inList || node.elementType == .collectionView
            if !inside, node.elementType == .button, ["Settings", "Add a link"].contains(node.label) { buttons.append((node.label, node.frame)) }
            // A row's own lines, not the header's or a row's whole label.
            if inside, node.elementType == .staticText, !node.label.isEmpty, node.frame.width < 380 { texts.append((node.label, node.frame)) }
            for child in node.children { walk(child, inList: inside) }
        }
        walk(root, inList: false)
        let under = buttons.map { button in (button.name, texts.filter { $0.frame.intersects(button.frame) }.map { String($0.label.prefix(40)) }) }
        let covered = under.contains { !$0.1.isEmpty }
        check("the floating Settings and + buttons sit over rows (known; \(moment))", gone: buttons.isEmpty ? nil : (covered ? false : nil),
              under.map { "under \($0.0): \($0.1.isEmpty ? "nothing" : $0.1.map { "“\($0)”" }.joined(separator: ", "))" }.joined(separator: "; "))
    }

    /// Taps the Finished section's heading, which opens it when closed, as it
    /// is each time Spine opens. Returns the heading, such as “Finished · 1”.
    @MainActor
    @discardableResult
    func openFinishedSection() -> String? {
        scrollListToTop()
        let heading = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Finished ·")).firstMatch
        guard scrollTo(heading) else { return nil }
        let label = heading.label
        note("The finished section: \(label)")
        heading.tap()
        sleep(1)
        return label
    }

    // MARK: The reader

    /// The card at the foot of an article that opens the next one.
    @MainActor
    func upNextButton() -> XCUIElement {
        app.webViews.firstMatch.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "up next")).firstMatch
    }

    @MainActor
    var backButton: XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label == 'Back'")).firstMatch
    }

    @MainActor
    func lens(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
    }

    @MainActor
    func staticText(containing text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

    /// Text in the article's page, wherever it is on the page.
    @MainActor
    func webText(containing text: String) -> XCUIElement {
        app.webViews.firstMatch.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

    /// Whether the article's page has the words, as text, a link or a button.
    @MainActor
    func inThePage(_ text: String) -> Bool {
        let web = app.webViews.firstMatch
        let has = NSPredicate(format: "label CONTAINS[c] %@", text)
        return web.staticTexts.matching(has).firstMatch.exists || web.links.matching(has).firstMatch.exists || web.buttons.matching(has).firstMatch.exists
    }

    /// The page's text, top to bottom, from one snapshot: each piece of text
    /// in the web view, in the order the page has it.
    @MainActor
    func pageTexts() -> [String] {
        guard let root = try? app.snapshot() else { return [] }
        var texts: [String] = []
        func walk(_ node: any XCUIElementSnapshot, inWeb: Bool) {
            let web = inWeb || node.elementType == .webView
            if web, node.elementType == .staticText, !node.label.isEmpty { texts.append(node.label) }
            for child in node.children { walk(child, inWeb: web) }
        }
        walk(root, inWeb: false)
        return texts
    }

    /// A short drag up the page, the way a person nudges it. It starts above
    /// the cards at the foot of the screen.
    @MainActor
    func nudgeUp() {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
        sleep(1)
    }

    /// Waits for an article to open: false if it doesn't, or Spine finds no article.
    @MainActor
    func waitForReader(timeout: TimeInterval = 25) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if lens("Read").waitForExistence(timeout: 2) { return true }
            if staticText(containing: "No article here").exists || staticText(containing: "Couldn’t open this page").exists { return false }
        } while Date() < deadline
        return false
    }

    /// What the reader shows just now, from one snapshot of the screen.
    struct Page {
        var offset: Double?
        var height: Double?
        var screen: Double = 874
        var topLine: String?
        var meter: String?
        var lenses: [String] = []
        var bottom: [String] = []
        var upNext: String?
        var upNextOnScreen = false

        /// How far down the page is, roughly: the page has room for the bars
        /// above and below the article.
        var fraction: Double? {
            guard let offset, let height else { return nil }
            return min(1, max(0, offset / max(1, height + 220 - screen)))
        }

        var summary: String {
            var parts: [String] = []
            if let offset, let height {
                parts.append("\(Int(offset)) of \(Int(height)) pt down (about \(Int((fraction ?? 0) * 100))%)")
            } else {
                parts.append("no article in the page")
            }
            parts.append("top bar “\(meter ?? "hidden")”")
            parts.append("lenses [\(lenses.joined(separator: "; "))]")
            if !bottom.isEmpty { parts.append("above the lenses [\(bottom.joined(separator: " | "))]") }
            if let topLine { parts.append("top line “\(topLine)”") }
            if let upNext { parts.append("up next “\(upNext)”\(upNextOnScreen ? " on screen" : "")") }
            return parts.joined(separator: ", ")
        }
    }

    @MainActor
    func page() -> Page {
        var page = Page()
        guard let root = try? app.snapshot() else { return page }
        let screen = root.frame.height
        page.screen = Double(screen)
        func walk(_ node: any XCUIElementSnapshot, inWeb: Bool) {
            let web = inWeb || node.elementType == .webView
            if web {
                if page.offset == nil, node.label.hasSuffix(", article") {
                    page.offset = Double(-node.frame.minY)
                    page.height = Double(node.frame.height)
                }
                if page.topLine == nil, node.elementType == .staticText, node.frame.minY > 130, node.frame.maxY < screen - 160, node.label.count > 20 {
                    page.topLine = String(node.label.prefix(90))
                }
                if node.label.localizedCaseInsensitiveContains("up next"), node.elementType == .button || page.upNext == nil {
                    page.upNext = node.label
                    page.upNextOnScreen = node.frame.minY < screen && node.frame.maxY > 0
                }
            } else {
                if node.elementType == .button, Self.lensNames.contains(node.label) {
                    page.lenses.append("\(node.label) \((node.value as? String) ?? "-")\(node.isSelected ? ", chosen" : "")")
                }
                if node.elementType == .button, node.label.hasSuffix("Contents") { page.meter = node.label }
                if node.elementType == .staticText, node.frame.minY > screen - 360, !node.label.isEmpty {
                    page.bottom.append(node.label)
                }
            }
            for child in node.children { walk(child, inWeb: web) }
        }
        walk(root, inWeb: false)
        return page
    }

    /// Reads down to about a share of the page, the way a person flicks.
    @MainActor
    @discardableResult
    func scroll(toAbout target: Double, within limit: TimeInterval = 80) -> Page {
        let view = app.webViews.firstMatch
        let start = Date()
        var now = page()
        note("Before scrolling: \(now.summary)")
        var swipes = 0
        while Date().timeIntervalSince(start) < limit {
            if let fraction = now.fraction, fraction >= target - 0.1 { break }
            if now.fraction == nil, swipes >= 4 { break }
            let far = (now.fraction ?? 0) < target - 0.25
            view.swipeUp(velocity: far ? .fast : .default)
            swipes += 1
            sleep(1)
            now = page()
            note("After \(swipes) swipes: \(now.summary)")
        }
        if let fraction = now.fraction, fraction > target + 0.2 {
            view.swipeDown(velocity: .default)
            sleep(1)
            now = page()
            note("Back up a little: \(now.summary)")
        }
        return now
    }

    /// Reads down until the page stops, or the top bar says Finished.
    @MainActor
    @discardableResult
    func scrollToTheEnd(within limit: TimeInterval = 100) -> Page {
        let view = app.webViews.firstMatch
        let start = Date()
        var now = page()
        var swipes = 0
        while Date().timeIntervalSince(start) < limit {
            if now.meter?.hasPrefix("Finished") == true { break }
            let before = now.offset
            view.swipeUp(velocity: .fast)
            swipes += 1
            sleep(1)
            now = page()
            note("After \(swipes) swipes: \(now.summary)")
            if let before, let after = now.offset, abs(after - before) < 5 { break }
        }
        return now
    }

    /// A little scroll back up, which brings the bars back, as people do.
    @MainActor
    func revealChrome() {
        if backButton.exists && backButton.isHittable { return }
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
        from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.58)))
        sleep(1)
    }

    /// Back to the library with the back button, bringing the bars back first.
    @MainActor
    func goBack() {
        revealChrome()
        if backButton.waitForExistence(timeout: 3), backButton.isHittable {
            backButton.tap()
        } else {
            note("No back button; swiping from the edge")
            swipeFromTheEdge()
        }
        if !addButton.waitForExistence(timeout: 8) { note("Not back in the library") }
        sleep(1)
    }

    @MainActor
    func swipeFromTheEdge() {
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
        sleep(1)
    }

    // MARK: The phone

    /// Turns the phone to landscape and back: Spine is portrait only.
    @MainActor
    func tryLandscape(_ name: String) {
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot(name)
        let window = app.windows.firstMatch.frame
        note("Phone turned to landscape: the app's window is \(Int(window.width))×\(Int(window.height))")
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
    }

    /// The screen's elements outside the web view, one per line, for the log.
    @MainActor
    func printNativeTree(_ name: String) {
        guard let root = try? app.snapshot() else { return }
        var lines: [String] = []
        func walk(_ node: any XCUIElementSnapshot, depth: Int) {
            let indent = String(repeating: "  ", count: depth)
            let frame = node.frame
            let place = "{\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height))}"
            if node.elementType == .webView {
                lines.append("\(indent)WebView \(place) (its page left out)")
                return
            }
            let named = !node.label.isEmpty || !node.identifier.isEmpty
            if named || [.button, .staticText, .cell, .collectionView, .navigationBar, .image].contains(node.elementType) {
                var line = "\(indent)\(typeName(node.elementType)) \(place)"
                if !node.identifier.isEmpty { line += " id '\(node.identifier)'" }
                if !node.label.isEmpty { line += " '\(node.label)'" }
                if let value = node.value as? String, !value.isEmpty { line += " value '\(value)'" }
                if node.isSelected { line += " selected" }
                lines.append(line)
            }
            for child in node.children { walk(child, depth: depth + 1) }
        }
        walk(root, depth: 0)
        print("TREE \(name)\n" + lines.joined(separator: "\n") + "\nEND TREE")
    }

    func typeName(_ type: XCUIElement.ElementType) -> String {
        switch type {
        case .button: "Button"
        case .staticText: "StaticText"
        case .image: "Image"
        case .cell: "Cell"
        case .collectionView: "CollectionView"
        case .navigationBar: "NavigationBar"
        case .link: "Link"
        case .other: "Other"
        case .window: "Window"
        case .application: "Application"
        case .scrollView: "ScrollView"
        case .textField: "TextField"
        case .toolbar: "Toolbar"
        case .alert: "Alert"
        case .sheet: "Sheet"
        default: "Type\(type.rawValue)"
        }
    }

    func seconds(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start).rounded())
    }

    /// A line in ui-tests.log, easy to find, with the time.
    func note(_ text: String) {
        print("JOURNEY \(ISO8601DateFormatter().string(from: Date())): \(text)")
    }
}

// MARK: Pixels

/// What lies under a library row: no bar, a bar filled so far, or nothing
/// this run could measure.
fileprivate enum RowBar: CustomStringConvertible {
    case absent
    case filled(Double)
    case unmeasured(String)

    var description: String {
        switch self {
        case .absent: "no bar"
        case .filled(let share): "a bar \(Int((share * 100).rounded()))% full"
        case .unmeasured(let why): "a bar that couldn't be measured: \(why)"
        }
    }

    /// Whether the bar is full: nil when it couldn't be measured.
    var isFull: Bool? {
        switch self {
        case .absent: false
        case .filled(let share): share >= 0.95
        case .unmeasured: nil
        }
    }

    /// Whether the row has no bar: nil when it couldn't be measured.
    var isAbsent: Bool? {
        switch self {
        case .absent: true
        case .filled: false
        case .unmeasured: nil
        }
    }
}

/// The screen as pixels, for what the accessibility tree can't show: a page
/// with nothing drawn on it, or how far a row's bar is filled. Rows count
/// down from the top of the screen.
fileprivate struct ScreenPixels {
    let bytes: [UInt8]
    let width: Int
    let height: Int
    /// Pixels to a point.
    let scale: Double

    init?(_ image: CGImage, pointHeight: Double) {
        let width = image.width, height = image.height
        guard width > 0, height > 0, pointHeight > 0 else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.bytes = bytes
        self.width = width
        self.height = height
        scale = Double(height) / pointHeight
    }

    /// Red, green and blue at a pixel, 0 to 255.
    func rgb(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let i: Int = (y * width + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }

    /// How far apart two colours are, squared.
    static func distance(_ a: (r: Int, g: Int, b: Int), _ b: (r: Int, g: Int, b: Int)) -> Int {
        let red: Int = a.r - b.r
        let green: Int = a.g - b.g
        let blue: Int = a.b - b.b
        return red * red + green * green + blue * blue
    }

    /// A channel of the paper under ink at 10%.
    static func mix(_ paper: Int, _ ink: Int) -> Int {
        (paper * 9 + ink) / 10
    }

    /// The shade of a colour, 0 to 255, as the eye weighs its channels.
    static func shade(_ c: (r: Int, g: Int, b: Int)) -> Int {
        let weighed: Int = 299 * c.r + 587 * c.g + 114 * c.b
        return min(255, (weighed + 500) / 1000)
    }

    /// The share of the pixels between two heights, in points, that stand
    /// apart from the paper: text, pictures and rules. Blank paper is 0. The
    /// paper is the shade with the most pixels within 6 shades of it, so a
    /// surface that shades gently counts as one, and ink is 60 or more
    /// shades from it, out of 255.
    func inkShare(from top: Double, to bottom: Double) -> Double {
        var shades = [Int](repeating: 0, count: 256)
        for y in stride(from: max(0, Int(top * scale)), to: min(height, Int(bottom * scale)), by: 3) {
            for x in stride(from: 0, to: width, by: 3) {
                shades[Self.shade(rgb(x, y))] += 1
            }
        }
        let total = shades.reduce(0, +)
        let near = shades.indices.map { shade in shades[max(0, shade - 6)...min(255, shade + 6)].reduce(0, +) }
        guard total > 0, let paper = near.indices.max(by: { near[$0] < near[$1] }) else { return 0 }
        let ink = shades.indices.filter { abs($0 - paper) > 60 }.reduce(0) { $0 + shades[$1] }
        return Double(ink) / Double(total)
    }

    /// The bar under a library row: up to 160 points long from the row's
    /// text, 4 tall and 16 above the row's foot, in Paper's accent (#2e637a)
    /// over a wash of its ink (#1f1e1d at 10%) on the paper (#f0eee6). Of the
    /// row's lower lines, it takes the one most like a bar. A bar is at least
    /// 60 points of accent and wash; less is no bar.
    func bar(in frame: CGRect) -> RowBar {
        let minX = Double(frame.minX), maxY = Double(frame.maxY)
        let left = max(0, Int((minX + 18) * scale)), right = min(width, Int((minX + 230) * scale))
        let top = max(0, Int((maxY - 46) * scale)), bottom = min(height, Int((maxY - 6) * scale))
        guard left < right, top < bottom, Int((maxY - 8) * scale) < height else { return .unmeasured("the row's foot is off the screen") }
        // The paper, in the row's padding at its foot, right of the longest bar.
        let paper = rgb(min(width - 1, Int((minX + 300) * scale)), Int((maxY - 8) * scale))
        guard Self.distance(paper, (r: 240, g: 238, b: 230)) < 20 * 20 else {
            return .unmeasured("the row isn't on Paper's paper: \(paper)")
        }
        let wash = (r: Self.mix(paper.r, 31), g: Self.mix(paper.g, 30), b: Self.mix(paper.b, 29))
        // A bar ends by 182 points; a line that goes on past 200, like the
        // separator under the row, isn't one.
        let beyond = min(width - 1, Int((minX + 200) * scale))
        var best = (filled: 0, empty: 0)
        for y in top..<bottom where Self.distance(rgb(beyond, y), wash) >= 12 * 12 {
            var filled = 0, empty = 0
            for x in left..<right {
                let pixel = rgb(x, y)
                if Self.distance(pixel, (r: 46, g: 99, b: 122)) < 40 * 40 {
                    filled += 1
                } else if Self.distance(pixel, wash) < 12 * 12 {
                    empty += 1
                }
            }
            if filled + empty > best.filled + best.empty { best = (filled, empty) }
        }
        guard Double(best.filled + best.empty) / scale >= 60 else { return .absent }
        return .filled(Double(best.filled) / Double(best.filled + best.empty))
    }
}
