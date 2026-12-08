import XCTest

/// Typing a word that isn't a link into Add a link. At the largest text size
/// the sheet is taller than the room above the keyboard, which is always up:
/// the hint and Add went under the keyboard, and nothing scrolled them back
/// (app review of 8a985c0). Offline: nothing is added or fetched.
final class AddLinkJourney: Journey {
    private let hint = "This isn’t a link. Paste a web address, like example.com/essay."

    @MainActor
    func testTheHintAndAddStayInReachAtTheLargestTextSize() throws {
        launch(["-SpineOnboarded", "YES", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let add = typeAWordThatIsntALink("largest text")

        // Add sits under the keyboard at first: the sheet scrolls to it.
        if !add.isHittable {
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Paste the link")).firstMatch.swipeUp()
            shot("largest text: scrolled to Add")
        }
        XCTAssertTrue(add.isHittable, "Add can't be reached at the largest text size")
        add.tap()
        checkTheHintShowsWithAddInReach("largest text")
    }

    /// At the usual size the sheet looks as it did, with nothing to scroll.
    @MainActor
    func testTheHintShowsAtTheUsualTextSize() throws {
        launch(["-SpineOnboarded", "YES"])
        let add = typeAWordThatIsntALink("usual text")
        XCTAssertTrue(add.isHittable, "Add is out of reach at the usual text size")
        add.tap()
        checkTheHintShowsWithAddInReach("usual text")
    }

    /// Opens Add a link from the library and types “hello”. Returns Add.
    @MainActor
    private func typeAWordThatIsntALink(_ size: String) -> XCUIElement {
        let open = app.buttons["Add a link"]
        XCTAssertTrue(open.waitForExistence(timeout: 15), "The library has no Add a link button")
        open.tap()
        let field = app.textFields.firstMatch
        // The test's first look at the sheet at the largest size took 9 seconds in CI.
        XCTAssertTrue(field.waitForExistence(timeout: 20), "Add a link has no field")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10), "The keyboard didn't come up")
        field.typeText("hello")
        shot("\(size): hello typed")
        return app.buttons["Add"]
    }

    @MainActor
    private func checkTheHintShowsWithAddInReach(_ size: String) {
        XCTAssertTrue(app.staticTexts[hint].waitForExistence(timeout: 5), "No hint after Add")
        let reachable = expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: app.buttons["Add"])
        wait(for: [reachable], timeout: 5)
        XCTAssertTrue(app.keyboards.firstMatch.exists, "The keyboard should stay up for the next try")
        shot("\(size): hint, with Add in reach")
    }
}
