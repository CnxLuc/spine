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

    /// The appearance sheet leaves the page live behind it, but VoiceOver
    /// can't reach the lenses it covers. It could press Read, Skim, Supercut
    /// and Outline, which the reader couldn't see (skeptic review of 3bcb500).
    @MainActor
    func testTheAppearanceSheetHidesTheLensesItCoversFromVoiceOver() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineOpen", "first"])
        let lenses = ["Read", "Skim", "Supercut", "Outline"]
        XCTAssertTrue(app.buttons["Skim"].waitForExistence(timeout: 20), "The reader has no lenses")
        app.buttons["Appearance"].tap()
        XCTAssertTrue(app.buttons["Paper theme"].waitForExistence(timeout: 10), "The appearance sheet never opened")
        // The sheet settles at its first height.
        sleep(1)
        shot("the appearance sheet")
        for lens in lenses {
            XCTAssertFalse(app.buttons[lens].exists, "VoiceOver can press \(lens), under the appearance sheet: \(app.buttons[lens].debugDescription)")
        }
        // Above the sheet, the reader's own buttons stay.
        XCTAssertTrue(app.buttons["Reading notes"].exists, "VoiceOver lost the reader’s buttons above the appearance sheet")

        // Put away, the lenses come back.
        let grabber = app.buttons["Sheet Grabber"]
        XCTAssertTrue(grabber.exists, "The appearance sheet has no grabber")
        grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        XCTAssertTrue(app.buttons["Paper theme"].waitForNonExistence(timeout: 10), "The appearance sheet didn’t go")
        for lens in lenses {
            XCTAssertTrue(app.buttons[lens].waitForExistence(timeout: 5), "\(lens) didn’t come back after the appearance sheet")
        }
        shot("the appearance sheet put away")
    }

    /// At the accessibility text sizes a chapter is taller than the contents,
    /// 1,056 to 1,237 points in a list 450 tall, and centring the one being
    /// read left its heading about 300 points above the list's top edge
    /// (skeptic review of 3bcb500). It opens with the heading at the top.
    @MainActor
    func testTheContentsOpenAtTheChaptersHeadingAtTheLargestTextSize() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineOpen", "first", "-SpineScroll", "0.9", "-SpineSheet", "contents",
                            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let current = app.buttons.matching(NSPredicate(format: "selected == true AND label CONTAINS %@ AND NOT (label CONTAINS %@)",
                                                        " min, ", "Believe your own thought")).firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 30), "The contents mark no later chapter as the one being read")
        // The list settles on the chapter.
        sleep(1)
        shot("contents at the largest text size")
        let list = app.scrollViews.containing(NSPredicate(format: "label BEGINSWITH %@", "Contents, ")).firstMatch
        XCTAssertTrue(list.exists, "The contents have no list")
        XCTAssertGreaterThanOrEqual(current.frame.minY, list.frame.minY - 1, "The chapter starts above the list's top edge: \(current.frame), list \(list.frame)")
        XCTAssertLessThan(current.frame.minY, list.frame.minY + 100, "The chapter starts far down the list: \(current.frame), list \(list.frame)")
    }
}
