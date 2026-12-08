import XCTest

/// A page Spine can't reach, the way a reader meets it. Nothing answers at
/// 127.0.0.1:9, so this runs offline (TroubleJourney d, polish review).
final class UnreachablePageJourney: Journey {
    @MainActor
    func testAPageSpineCantReachSaysSo() throws {
        // “Finding the article…” stays up 8 seconds here, not 2: CI looked
        // for it 1.12 seconds after the tap (run 48060192593), and a slower
        // runner could look after it had gone.
        launch(["-SpineOnboarded", "YES", "-SpineAdd", "http://127.0.0.1:9/essay", "-SpineOpen", "first", "-SpineRetryHold", "8"])
        XCTAssertTrue(app.staticTexts["Couldn’t open this page"].waitForExistence(timeout: 30), "Spine never said it couldn’t open the page")
        shot("couldn't open the page")

        // Try again shows Spine trying. The page fails at once, and the screen
        // didn't change at all (TroubleJourney run 1, D9A0FEF9, 152B84D6).
        app.buttons["Try again"].tap()
        XCTAssertTrue(app.staticTexts["Finding the article…"].waitForExistence(timeout: 2), "Try again showed no sign of trying")
        shot("trying again")
        XCTAssertTrue(app.staticTexts["Couldn’t open this page"].waitForExistence(timeout: 20), "After trying again, Spine didn’t say it couldn’t open the page")

        // The reading notes say why ChatGPT has nothing to read.
        app.buttons["Reading notes"].tap()
        let why = app.staticTexts["Spine couldn’t open this page, so there’s nothing for ChatGPT to read."]
        XCTAssertTrue(why.waitForExistence(timeout: 10), "The reading notes don’t say Spine couldn’t open the page")
        shot("the reading notes")
        // VoiceOver reads no picture there: it read the notes' sparkles as
        // “Sparkle” (skeptic review of 3bcb500).
        let pictures = app.images.allElementsBoundByIndex.map(\.label)
        XCTAssertFalse(pictures.contains { $0.lowercased().hasPrefix("sparkle") }, "VoiceOver reads a picture in the reading notes: \(pictures)")

        // In the library the row names the site once, and VoiceOver with it:
        // it said “127.0.0.1, 127.0.0.1” (TroubleJourney run 1, E78612E5).
        app.terminate()
        launch(["-SpineOnboarded", "YES"], reset: false)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Spine couldn’t reach the site")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "The library has no row for the page Spine couldn’t open")
        shot("the library")
        XCTAssertEqual(row.label.components(separatedBy: "127.0.0.1").count - 1, 1, "VoiceOver names the site more than once: \(row.label)")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "127.0.0.1")).count, 1, "The row shows the site more than once")
    }
}
