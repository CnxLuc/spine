import XCTest

/// The shortest journey: a new install opens on its library, and the sample
/// essay opens in the reader. Its screenshots also prove that CI publishes them.
final class SmokeJourney: Journey {
    @MainActor
    func testNewInstallOpensTheSampleEssay() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES"])
        let sample = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Self-Reliance")).firstMatch
        XCTAssertTrue(sample.waitForExistence(timeout: 15), "The library has no sample essay")
        shot("library")
        sample.tap()
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 15), "The sample didn't open")
        sleep(2)
        shot("sample essay")
    }
}
