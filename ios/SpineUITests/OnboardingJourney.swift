import XCTest

/// The welcome: skimming on a page to play with, sharing an article, loading
/// a book, reading with ChatGPT, then the library.
final class OnboardingJourney: Journey {
    private let headlines = ["Skim the spine", "Share any article", "Load your books", "Read with ChatGPT"]
    private let lastWords = ["Key sentences stay sharp.", "Tap Share, then Spine.", "EPUB, PDF, or Markdown", "Counts toward plan limits."]

    @MainActor
    func testTheFourPagesLeadToTheLibrary() throws {
        launchAsNewInstall()
        see(0)
        // The page plays through the lenses by itself, a few seconds each. On a
        // slow runner a look can miss one, so any lens after Read will do.
        let playing = app.scrollViews.buttons.matching(NSPredicate(format: "selected == true AND label IN %@", ["Skim", "Supercut", "Outline"])).firstMatch
        XCTAssertTrue(playing.waitForExistence(timeout: 30), "The demo never leaves Read by itself")
        shot("1 playing by itself")
        checkNames(0)

        // Then it's the reader's: each lens she taps stays until the next.
        for name in ["Supercut", "Outline", "Read", "Skim"] {
            lens(name).tap()
            XCTAssertTrue(lens(name).waitToBeSelected(timeout: 3), "Tapping \(name) didn’t choose it")
            XCTAssertTrue(app.images["Sample page in \(name)"].exists, "The sample page isn’t in \(name)")
            sleep(1)
            shot("1 \(name), tapped")
        }
        // Longer than Skim lasts when the demo plays by itself.
        sleep(4)
        XCTAssertTrue(lens("Skim").isSelected, "The demo went on by itself after a tap")
        app.images["Sample page in Skim"].coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.42)).tap()
        sleep(1)
        shot("1 a faded paragraph, tapped")

        for page in 1...3 {
            app.buttons["Continue"].tap()
            see(page)
            sleep(2)
            checkNames(page)
            shot("\(page + 1) \(headlines[page])")
        }
        XCTAssertFalse(app.buttons["Continue"].exists, "The last page still says Continue")
        XCTAssertTrue(app.links["Privacy"].exists, "The ChatGPT page has no link to the privacy policy")

        app.buttons["Not now"].tap()
        let sample = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Self-Reliance")).firstMatch
        XCTAssertTrue(sample.waitForExistence(timeout: 15), "The welcome doesn’t end in the library")
        XCTAssertTrue(app.staticTexts[headlines[3]].waitForNonExistence(timeout: 5), "The welcome covers the library")
        shot("5 the library")

        app.terminate()
        launch(reset: false)
        XCTAssertTrue(sample.waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts[headlines[0]].exists, "The welcome came back after it was done")
    }

    /// Swiping turns the pages too, from the sample page as well as beside it.
    @MainActor
    func testSwipingAndGoingBack() throws {
        launchAsNewInstall()
        see(0)
        XCTAssertFalse(app.buttons["Back"].exists, "The first page has a way back")
        lens("Skim").tap()
        XCTAssertTrue(lens("Skim").waitToBeSelected(timeout: 5))
        app.images.matching(NSPredicate(format: "label BEGINSWITH %@", "Sample page")).firstMatch.swipeLeft()
        see(1)
        app.swipeLeft()
        see(2)
        app.swipeRight()
        see(1)
        app.buttons["Back"].tap()
        see(0)
    }

    /// Signing in ends the welcome: OpenAI's notice shows over the library.
    /// Shown again after that, it doesn't ask to sign in again.
    @MainActor
    func testSigningInGoesStraightToTheLibrary() throws {
        launchAsNewInstall()
        for page in 0...2 {
            see(page)
            app.buttons["Continue"].tap()
        }
        see(3)
        app.buttons["Continue with ChatGPT"].tap()
        allowSignInSheet(timeout: 20)
        let gotIt = app.buttons["Got it"]
        XCTAssertTrue(gotIt.waitForExistence(timeout: 45), "OpenAI’s notice never showed after signing in")
        XCTAssertFalse(app.staticTexts[headlines[3]].exists, "The welcome is still there after signing in")
        sleep(1)
        shot("the notice, over the library")
        gotIt.tap()
        waitFor("Self-Reliance")
        XCTAssertTrue(gotIt.waitForNonExistence(timeout: 5))
        shot("the library, signed in")

        tapButton("Settings")
        showItAgain()
        for page in 0...2 {
            see(page)
            app.buttons["Continue"].tap()
        }
        see(3)
        XCTAssertFalse(app.buttons["Continue with ChatGPT"].exists, "Signed in, the introduction asks to sign in again")
        shot("the last page, signed in")
        app.buttons["Start reading"].tap()
        XCTAssertTrue(app.buttons["Show introduction"].waitForExistence(timeout: 5), "Finishing the introduction didn’t go back to Settings")
    }

    @MainActor
    func testSettingsShowsItAgain() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES"])
        tapButton("Settings", timeout: 20)
        let again = showItAgain()
        see(0)
        sleep(1)
        shot("the introduction, from Settings")
        app.buttons["Close"].tap()
        XCTAssertTrue(again.waitForExistence(timeout: 5), "Closing the introduction didn’t go back to Settings")
        XCTAssertTrue(app.staticTexts[headlines[0]].waitForNonExistence(timeout: 5))

        again.tap()
        for page in 0...2 {
            see(page)
            app.buttons["Continue"].tap()
        }
        see(3)
        app.buttons["Not now"].tap()
        XCTAssertTrue(again.waitForExistence(timeout: 5), "Finishing the introduction didn’t go back to Settings")
    }

    /// At the largest text the pages scroll under buttons that stay in reach.
    @MainActor
    func testTheLargestTextKeepsEveryPageInReach() throws {
        launchAsNewInstall(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        for page in 0...3 {
            see(page)
            sleep(1)
            shot("largest text, page \(page + 1)")
            // The page's last words scroll clear of the buttons, which stay put.
            // Under them the words still count as hittable, so go by where
            // they are.
            let last = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", lastWords[page])).firstMatch
            let button = app.buttons[page < 3 ? "Continue" : "Continue with ChatGPT"]
            for _ in 0..<6 where last.frame.maxY > button.frame.minY {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)))
            }
            XCTAssertLessThanOrEqual(last.frame.maxY, button.frame.minY, "“\(lastWords[page])” stays under the buttons at the largest text")
            shot("largest text, page \(page + 1), scrolled")
            let next = app.buttons[page < 3 ? "Continue" : "Not now"]
            XCTAssertTrue(next.isHittable, "“\(next.label)” can’t be reached at the largest text")
            next.tap()
        }
        waitFor("Self-Reliance")
    }

    // MARK: Pieces

    /// Taps Show introduction, in Settings under About.
    @MainActor
    @discardableResult
    private func showItAgain() -> XCUIElement {
        let again = app.buttons["Show introduction"]
        for _ in 0..<12 where !(again.exists && again.isHittable) { app.swipeUp() }
        XCTAssertTrue(again.isHittable, "Settings can’t show the introduction")
        shot("Settings, About")
        again.tap()
        return again
    }

    @MainActor
    private func see(_ page: Int) {
        let headline = app.staticTexts[headlines[page]]
        XCTAssertTrue(headline.waitForExistence(timeout: 30), "Never got to “\(headlines[page])”")
        XCTAssertTrue(app.descendants(matching: .any)["Page \(page + 1) of 4"].waitForExistence(timeout: 5), "The dots don’t say page \(page + 1)")
        for other in headlines where other != headlines[page] {
            XCTAssertTrue(app.staticTexts[other].waitForNonExistence(timeout: 5), "VoiceOver can wander from “\(headlines[page])” to “\(other)”")
        }
    }

    /// The welcome's lens, which scrolls with its page. On an iPad the reader
    /// is open underneath, with a lens bar of its own that doesn't.
    @MainActor
    private func lens(_ name: String) -> XCUIElement { app.scrollViews.buttons[name] }

    /// VoiceOver hears every button by a name, and no picture but the sample
    /// page: it read the others by their files' names. The library underneath
    /// has pictures too, which can't be tapped from here. One with no name is
    /// decorative, like the logo inside Continue with ChatGPT.
    @MainActor
    private func checkNames(_ page: Int) {
        checkButtonsHaveNames("“\(headlines[page])”")
        let pictures = app.images.allElementsBoundByIndex.filter(\.isHittable).map(\.label).filter { !$0.isEmpty && !$0.hasPrefix("Sample page in ") }
        XCTAssertEqual(pictures, [], "VoiceOver reads pictures on “\(headlines[page])”")
    }
}

private extension XCUIElement {
    @MainActor
    func waitToBeSelected(timeout: TimeInterval) -> Bool {
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND selected == true"), object: self)
        return XCTWaiter().wait(for: [selected], timeout: timeout) == .completed
    }
}
