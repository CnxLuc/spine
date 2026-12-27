import XCTest

/// The welcome: four lenses on a real page to play with, sharing any article,
/// and bringing your own ChatGPT plan, all navigated by swiping with titles
/// pinned consistently at the top and the primary CTA unlocked at the end.
final class OnboardingJourney: Journey {
    private let headlines = ["Four ways to read", "Share any article", "Bring your ChatGPT plan"]

    @MainActor
    func testTheThreePagesLeadToTheLibrary() throws {
        launchAsNewInstall()
        see(0)

        // Title sits at the top, above the sample page card.
        let headline = app.staticTexts[headlines[0]]
        let samplePage = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", "Sample page")).firstMatch
        XCTAssertTrue(samplePage.waitForExistence(timeout: 15), "Sample page never appeared")
        XCTAssertLessThan(headline.frame.maxY, samplePage.frame.minY, "Headline should sit above the sample page")

        // No redundant Continue button; primary CTA stays disabled until the last page.
        XCTAssertFalse(app.buttons["Continue"].exists, "Onboarding should not have a separate Continue button")
        let cta = app.buttons["Continue with ChatGPT"]
        XCTAssertTrue(cta.waitForExistence(timeout: 5), "Continue with ChatGPT button should be visible")
        XCTAssertFalse(cta.isEnabled, "Continue with ChatGPT should be disabled before the last page")
        XCTAssertFalse(app.buttons["Not now"].exists, "Not now should not show before the last page")
        shot("1 read initial")

        // The page plays through the lenses by itself, starting on Read then shifting.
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
        sleep(5)
        XCTAssertTrue(lens("Skim").isSelected, "The demo went on by itself after a tap")
        app.images["Sample page in Skim"].coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.42)).tap()
        sleep(1)
        shot("1 a faded paragraph, tapped")

        // Swipe to Page 2 (Share any article): CTA still disabled.
        app.swipeLeft()
        see(1)
        sleep(2)
        XCTAssertFalse(cta.isEnabled, "Continue with ChatGPT should still be disabled on page 2")
        checkNames(1)
        shot("2 \(headlines[1])")

        // Swipe to Page 3 (Bring your ChatGPT plan): CTA unlocks and Not now appears.
        app.swipeLeft()
        see(2)
        sleep(1)
        XCTAssertTrue(cta.isEnabled, "Continue with ChatGPT should enable on the last page")
        XCTAssertTrue(app.links["Privacy"].exists, "The ChatGPT page has no link to the privacy policy")
        checkNames(2)
        shot("3 \(headlines[2])")

        app.buttons["Not now"].tap()
        let sample = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Self-Reliance")).firstMatch
        XCTAssertTrue(sample.waitForExistence(timeout: 15), "The welcome doesn’t end in the library")
        XCTAssertTrue(app.staticTexts[headlines[2]].waitForNonExistence(timeout: 5), "The welcome covers the library")
        shot("4 the library")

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
        see(0)
        app.swipeLeft()
        see(1)
        app.swipeLeft()
        see(2)
        app.buttons["Continue with ChatGPT"].tap()
        allowSignInSheet(timeout: 20)
        let gotIt = app.buttons["Got it"]
        XCTAssertTrue(gotIt.waitForExistence(timeout: 45), "OpenAI’s notice never showed after signing in")
        XCTAssertFalse(app.staticTexts[headlines[2]].exists, "The welcome is still there after signing in")
        sleep(1)
        shot("the notice, over the library")
        gotIt.tap()
        waitFor("Self-Reliance")
        XCTAssertTrue(gotIt.waitForNonExistence(timeout: 5))
        shot("the library, signed in")

        tapButton("Settings")
        showItAgain()
        see(0)
        XCTAssertTrue(app.buttons["Start reading"].exists, "Signed in, replay should show Start reading")
        XCTAssertFalse(app.buttons["Start reading"].isEnabled, "Start reading should stay disabled until the last page")
        app.swipeLeft()
        see(1)
        app.swipeLeft()
        see(2)
        XCTAssertFalse(app.buttons["Continue with ChatGPT"].exists, "Signed in, the introduction asks to sign in again")
        XCTAssertTrue(app.buttons["Start reading"].isEnabled, "Start reading should enable on the last page")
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
        see(0)
        app.swipeLeft()
        see(1)
        app.swipeLeft()
        see(2)
        app.buttons["Not now"].tap()
        XCTAssertTrue(again.waitForExistence(timeout: 5), "Finishing the introduction didn’t go back to Settings")
    }

    /// At the largest text the pages scroll under the pinned footer.
    @MainActor
    func testTheLargestTextKeepsEveryPageInReach() throws {
        launchAsNewInstall(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let bottomMarkers = [
            NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
                        "Starts as the full article", "The full article", "Key sentences stay sharp", "Only the key sentences", "Every section collapses"),
            NSPredicate(format: "label BEGINSWITH %@", "Missing?"),
            NSPredicate(format: "label CONTAINS %@", "Sign-in stays in Keychain."),
        ]
        for page in 0..<headlines.count {
            see(page)
            sleep(1)
            shot("largest text, page \(page + 1)")
            let last = app.staticTexts.matching(bottomMarkers[page]).firstMatch
            let button = app.buttons["Continue with ChatGPT"]
            for _ in 0..<8 where !last.exists || last.frame.maxY > button.frame.minY {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)))
            }
            XCTAssertTrue(last.exists, "Bottom content missing on page \(page + 1) at largest text")
            XCTAssertLessThanOrEqual(last.frame.maxY, button.frame.minY, "Bottom content stays under the footer on page \(page + 1) at the largest text")
            shot("largest text, page \(page + 1), scrolled")
            if page < headlines.count - 1 {
                app.swipeLeft()
            } else {
                let notNow = app.buttons["Not now"]
                XCTAssertTrue(notNow.isHittable, "“Not now” can’t be reached at the largest text")
                notNow.tap()
            }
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
        XCTAssertTrue(app.descendants(matching: .any)["Page \(page + 1) of \(headlines.count)"].waitForExistence(timeout: 5), "The dots don’t say page \(page + 1)")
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
