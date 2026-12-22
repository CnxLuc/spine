import XCTest

/// She turns her library into a gallery, opens a piece from it, comes back and
/// turns it into a list again.
final class GalleryJourney: Journey {
    @MainActor private var toGallery: XCUIElement { app.buttons["Gallery view"] }
    @MainActor private var toList: XCUIElement { app.buttons["List view"] }
    @MainActor private var sample: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Self-Reliance")).firstMatch
    }

    @MainActor
    func testTheGalleryOpensAPieceAndTurnsBackIntoAList() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES"])
        XCTAssertTrue(toGallery.waitForExistence(timeout: 20), "A new library isn't a list with a button to the gallery")
        XCTAssertFalse(toList.exists, "The list offers itself")
        XCTAssertTrue(sample.waitForExistence(timeout: 10), "The library has no sample essay")
        let row = sample.frame
        shot("list view")

        toGallery.tap()
        XCTAssertTrue(toList.waitForExistence(timeout: 5), "The gallery has no button back to the list")
        XCTAssertTrue(toGallery.waitForNonExistence(timeout: 5), "The gallery offers itself")
        XCTAssertTrue(sample.waitForExistence(timeout: 5), "The gallery has no sample essay")
        // The list fades out.
        sleep(1)
        shot("gallery view")
        XCTAssertTrue(sample.isHittable, "The essay's card can't be tapped")
        XCTAssertLessThan(sample.frame.width, row.width * 0.6, "The card is as wide as the list's row: \(sample.frame), row \(row)")
        XCTAssertGreaterThan(sample.frame.height, sample.frame.width, "The card isn't upright: \(sample.frame)")
        for words in ["Standard Ebooks", "New", "42 min", "20 min supercut"] {
            XCTAssertTrue(sample.label.localizedCaseInsensitiveContains(words), "VoiceOver doesn't say “\(words)”: \(sample.label)")
        }
        checkButtonsHaveNames("the gallery")

        sample.tap()
        let page = app.webViews.firstMatch.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "eminent painter")).firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 20), "The card opened no essay")
        shot("the essay, from the gallery")

        let back = app.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label == 'Back'")).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "The reader has no Back button")
        back.tap()
        XCTAssertTrue(toList.waitForExistence(timeout: 10), "Coming back left the gallery")
        XCTAssertTrue(sample.waitForExistence(timeout: 5), "The essay left the gallery")

        toList.tap()
        XCTAssertTrue(toGallery.waitForExistence(timeout: 5), "The list never came back")
        XCTAssertTrue(sample.waitForExistence(timeout: 5), "The list lost the essay")
        shot("list view again")
    }

    /// The choice outlives the app, and a reset forgets it: other journeys
    /// start from a list.
    @MainActor
    func testTheGalleryIsKeptUntilAReset() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineLibraryLayout", "gallery"])
        XCTAssertTrue(toList.waitForExistence(timeout: 20), "Spine didn't start in the gallery")
        app.terminate()
        launch(["-SpineOnboarded", "YES"], reset: false)
        XCTAssertTrue(toList.waitForExistence(timeout: 20), "Spine forgot the gallery")
        app.terminate()
        launchAsNewInstall(["-SpineOnboarded", "YES"])
        XCTAssertTrue(toGallery.waitForExistence(timeout: 20), "A reset kept the gallery")
    }
}
