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
        // The reader's web view is there from the first moment, under
        // “Opening…”, so waiting for it proved nothing: the test passed on a
        // screenshot of “Opening…” (TroubleJourney run 1, AA01CAE5). Wait for
        // the essay's words, and for “Opening…” to go.
        let words = app.webViews.firstMatch.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "eminent painter")).firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 20), "The sample's words never showed")
        XCTAssertTrue(app.staticTexts["Opening…"].waitForNonExistence(timeout: 15), "The sample still says “Opening…”")
        // The paper over the page fades out.
        sleep(1)
        shot("sample essay")
    }

    /// VoiceOver reads no picture on the first run's ChatGPT page by its
    /// file's name: it said “ChatGPTLogo” and “gauge.with.dots.needle.33percent”
    /// (FirstRunJourney run 2, log lines 105 and 113).
    @MainActor
    func testTheChatGPTPageNamesNoPictureByItsFile() throws {
        launchAsNewInstall()
        let next = app.buttons["Continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 30), "The first screen has no Continue")
        next.tap()
        waitFor("Let ChatGPT read with you")
        shot("the ChatGPT page")
        let pictures = app.images.allElementsBoundByIndex.map(\.label)
        for name in ["ChatGPTLogo", "gauge.with.dots.needle.33percent", "Plain Text Document", "Lock"] {
            XCTAssertFalse(pictures.contains(name), "VoiceOver reads a picture on the ChatGPT page as “\(name)”: \(pictures)")
        }
    }

    /// The contents open at the chapter being read, not at the first: they
    /// went to the chapter the sheet opened with, before the reader said
    /// where it was (FirstRunJourney run 2, 94BA4C55).
    @MainActor
    func testTheContentsOpenAtTheChapterBeingRead() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineOpen", "first", "-SpineScroll", "0.9", "-SpineSheet", "contents"])
        // A row is a chapter: its name, its minutes, its note.
        let rows = NSPredicate(format: "label CONTAINS %@", " min, ")
        XCTAssertTrue(app.buttons.matching(rows).firstMatch.waitForExistence(timeout: 20), "The contents never opened")
        let current = app.buttons.matching(NSPredicate(format: "selected == true AND label CONTAINS %@ AND NOT (label CONTAINS %@)",
                                                        " min, ", "Believe your own thought")).firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 10), "The contents mark no later chapter as the one being read")
        let shown = expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: current)
        wait(for: [shown], timeout: 5)
        shot("contents near the end")
    }
}
