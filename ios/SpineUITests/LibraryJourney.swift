import XCTest

/// Dan reads a lot and keeps many articles in Spine. One evening he sends it
/// six at once and watches them arrive, reads one halfway and comes back to
/// it, reads another to the end to see what comes next, reads a third whose
/// site keeps most of it for subscribers, tidies the library, and opens Spine
/// again to check it kept everything.
///
/// The tests run in order, as one evening: each picks up the library the one
/// before it left. The last one empties the simulator again, as the tests
/// after this class expect.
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
    static let sample = "Self-Reliance"
    static let lensNames = ["Read", "Skim", "Supercut", "Outline"]

    /// The words that found the article he reads halfway, for the later tests.
    @MainActor static var halfwayKey = "Noahpinion"

    // MARK: The evening

    @MainActor
    func testA_SendsSixArticlesAndWatchesThemArrive() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineAdd", Self.addresses.joined(separator: " ")])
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

        XCTAssertEqual(findingCount(), 0, "Rows were still finding their article \(seconds(since: opened)) s after opening")
        let notReady = seen.filter { !isReady($0) }
        XCTAssertTrue(notReady.isEmpty, "Rows without a reading time: \(notReady)")
        XCTAssertEqual(seen.count, 7, "Expected the six articles and the sample, saw \(seen.count) rows")
        let leMonde = seen.first { $0.localizedCaseInsensitiveContains("Le Monde") || $0.localizedCaseInsensitiveContains("data centers") || $0.localizedCaseInsensitiveContains("lemonde") }
        note("Le Monde's row: \(leMonde ?? "not found")")

        // Ars Technica's piece from its first paragraph: about 850 words, not
        // the 480 after its first ad.
        let ars = seen.first { $0.localizedCaseInsensitiveContains("Ars Technica") || $0.localizedCaseInsensitiveContains("space weapon") }
        let arsMinutes = ars.flatMap { label -> Int? in
            guard let range = label.range(of: #"\d+(?= min)"#, options: .regularExpression) else { return nil }
            return Int(label[range])
        }
        note("Ars Technica's row: \(ars ?? "not found")")
        XCTAssertGreaterThanOrEqual(arsMinutes ?? 0, 4, "Ars Technica's piece reads in \(arsMinutes ?? 0) min: it starts partway down")
    }

    /// At the end of a piece its site keeps for subscribers: Spine says it has
    /// only the part the site shows everyone, and doesn't call it finished.
    @MainActor
    func expectPreviewEnd(_ end: Page, site: String) {
        let preview = staticText(containing: "shows everyone").exists
        note("At the end of \(site)'s piece, the note that Spine has only a preview: \(preview)")
        XCTAssertTrue(preview, "No word at the end that Spine has only the part \(site) shows everyone")
        XCTAssertFalse(end.meter?.hasPrefix("Finished") == true, "The top bar says Finished at the end of a preview: \(end.meter ?? "no meter")")
    }

    @MainActor
    func testB_ReadsOneHalfwayAndPicksItUpAgain() throws {
        // Later that evening he opens Spine again.
        launch(reset: false)
        XCTAssertTrue(addButton.waitForExistence(timeout: 30), "The library never showed")
        sleep(1)
        shot("library, later that evening")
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
        sleep(2)
        shot("the article opens")
        note("Opened: \(page().summary)")
        printNativeTree("reader")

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

        // He stops there for now.
        goBack()
        XCTAssertTrue(addButton.exists, "Didn't get back to the library")
        shot("back in the library")
        note("Library: \(visibleRows())")

        // Later still, he picks it up again.
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Continue reading")).firstMatch
        if resume.waitForExistence(timeout: 5) {
            note("Continue reading: \(resume.label)")
            resume.tap()
        } else {
            XCTFail("The library has no Continue reading card")
            let again = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", key)).firstMatch
            if again.exists { again.tap() }
        }
        XCTAssertTrue(waitForReader(), "It didn't open again")
        let picked = staticText(containing: "Picked up where you left off").waitForExistence(timeout: 6)
        shot("opened again")
        let again = page()
        note("Opened again: \(again.summary); said it picked up: \(picked)")
        XCTAssertTrue(picked, "No word that it picked up where he left off")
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
        sleep(2)
        shot("another article opens")
        note("Opened: \(page().summary)")

        // He reads it all the way down.
        let end = scrollToTheEnd()
        sleep(1)
        shot("the end of the article")
        note("At the end: \(end.summary)")
        expectPreviewEnd(end, site: "Le Monde")

        // What comes next.
        let upNext = upNextButton()
        guard upNext.waitForExistence(timeout: 3) else {
            XCTFail("Nothing comes next at the end of the article")
            note("The page's last buttons: \(app.webViews.firstMatch.buttons.allElementsBoundByIndex.suffix(8).map(\.label))")
            goBack()
            return
        }
        note("Up next: \(upNext.label)")
        upNext.tap()
        // The word that it picked up his place shows for a few seconds only.
        let picked = staticText(containing: "Picked up where you left off").waitForExistence(timeout: 10)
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
        let then = upNextButton()
        if then.waitForExistence(timeout: 3) {
            if !then.isHittable {
                app.webViews.firstMatch.swipeUp()
                sleep(1)
            }
            shot("what comes after it")
            note("Up next after it: \(then.label)")
        } else {
            note("Nothing comes next after it")
        }

        goBack()
        shot("library after finishing two")
        note("Library: \(visibleRows())")

        // The ones he finished.
        let finished = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Finished ·")).firstMatch
        if scrollTo(finished) {
            note("The finished section: \(finished.label)")
            finished.tap()
            sleep(1)
            listSwipeUp()
            shot("the finished pieces")
            note("With the finished pieces: \(visibleRows())")
        } else {
            shot("no finished section")
            XCTFail("No Finished section after reading two to the end")
        }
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
        sleep(2)
        shot("the third article opens")
        note("Opened: \(page().summary)")
        let end = scrollToTheEnd()
        sleep(1)
        shot("the end of the third article")
        note("At the end: \(end.summary)")
        expectPreviewEnd(end, site: "Stratechery")
        goBack()
    }

    @MainActor
    func testE_TidiesUpAndOpensSpineAgain() throws {
        launch(reset: false)
        XCTAssertTrue(addButton.waitForExistence(timeout: 30), "The library never showed")
        sleep(1)
        shot("library before tidying")

        // One he won't read after all: a swipe, then a change of heart.
        if let found = findRow(preferring: Self.deletePick, avoiding: [Self.halfwayKey]) {
            let (row, key) = found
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
        XCTAssertEqual(after, before, "The library changed when Spine opened again")
        XCTAssertFalse(after.contains { $0.contains(Self.sample) }, "The sample came back")

        tryLandscape("the library with the phone on its side")

        // Leave the simulator as the tests after this one expect: nothing saved.
        app.terminate()
        launch(reset: true)
        app.terminate()
    }

    // MARK: The library

    @MainActor var addButton: XCUIElement { app.buttons["Add a link"] }

    @MainActor
    func findingCount() -> Int {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Finding the article")).count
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

    /// Every row, scrolling down the list and back up again.
    @MainActor
    func allRows(shooting name: String? = nil) -> [String] {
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

    /// Waits for an article to open: false if it doesn't, or Spine finds no article.
    @MainActor
    func waitForReader(timeout: TimeInterval = 25) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if lens("Read").waitForExistence(timeout: 2) { return true }
            if staticText(containing: "No article here").exists { return false }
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
