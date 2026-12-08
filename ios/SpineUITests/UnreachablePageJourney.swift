import XCTest

/// A page Spine can't reach, the way a reader meets it. Nothing answers at
/// 127.0.0.1:9, so this runs offline (TroubleJourney d, polish review).
final class UnreachablePageJourney: Journey {
    @MainActor
    func testAPageSpineCantReachSaysSo() throws {
        launch(["-SpineOnboarded", "YES", "-SpineAdd", "http://127.0.0.1:9/essay", "-SpineOpen", "first"])
        XCTAssertTrue(app.staticTexts["Couldn’t open this page"].waitForExistence(timeout: 30), "Spine never said it couldn’t open the page")
        shot("couldn't open the page")

        // The reading notes say why ChatGPT has nothing to read.
        app.buttons["Reading notes"].tap()
        let why = app.staticTexts["Spine couldn’t open this page, so there’s nothing for ChatGPT to read."]
        XCTAssertTrue(why.waitForExistence(timeout: 10), "The reading notes don’t say Spine couldn’t open the page")
        shot("the reading notes")
    }
}
