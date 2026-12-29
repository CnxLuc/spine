import XCTest

/// Signed in with the stand-in, Settings, then the reading notes on the
/// sample essay. The notes open with the last thing in them, “Ask ChatGPT to
/// read it”, whole: at their first height it was cut in half by the sheet's
/// foot (ChatGPTJourney run 1, polish review).
final class SignedInNotesJourney: Journey {
    @MainActor
    func testPairingIsVisibleFromTheLibraryAndTheReader() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES"])
        let sample = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Self-Reliance")).firstMatch
        XCTAssertTrue(sample.waitForExistence(timeout: 20))
        for screen in ["library", "reader"] {
            if screen == "reader" {
                sample.tap()
                XCTAssertTrue(app.buttons["Appearance"].waitForExistence(timeout: 15))
            }
            // In the reader, the … menu has it: Share is in the bar.
            if screen == "reader" { app.buttons["More"].tap() }
            XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10), "No Settings in the \(screen)")
            shot("Settings button in the \(screen)")
            tapButton("Settings")
            let pair = app.buttons["Pair this iPhone"]
            XCTAssertTrue(pair.waitForExistence(timeout: 10))
            XCTAssertFalse(pair.isEnabled)
            XCTAssertLessThan(pair.frame.maxY, app.windows.firstMatch.frame.maxY)
            XCTAssertTrue(app.secureTextFields.firstMatch.isHittable)
            shot("Pairing from the \(screen)")
            tapButton("Done")
            XCTAssertTrue(pair.waitForNonExistence(timeout: 5))
        }
        XCTAssertTrue(app.buttons["Appearance"].isHittable)
    }

    @MainActor
    func testTheNotesOpenWithTheirLastButtonWhole() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES"])
        tapButton("Settings", timeout: 20)
        // Signed out, Settings says once what Spine sends, before Continue
        // with ChatGPT: signing in there agrees to it, so the reader's card
        // that asks never shows (skeptic review of 3bcb500).
        let signIn = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Continue with ChatGPT")).firstMatch
        XCTAssertTrue(app.buttons["Turn on sync"].firstMatch.waitForExistence(timeout: 15), "Settings never opened")
        scrollDown(to: signIn)
        XCTAssertTrue(signIn.waitForExistence(timeout: 15), "Settings has no Continue with ChatGPT")
        let disclosure = app.staticTexts["Once you sign in, Spine sends OpenAI’s ChatGPT the text you open. Book chats also send your questions and marks."]
        XCTAssertTrue(disclosure.exists, "Signed out, Settings doesn’t say what Spine sends to ChatGPT")
        XCTAssertLessThan(disclosure.frame.maxY, signIn.frame.minY, "Settings says what Spine sends after Continue with ChatGPT")
        let saidSignedOut = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Spine sends")).count
        XCTAssertEqual(saidSignedOut, 1, "Signed out, Settings says what goes to ChatGPT more than once")
        shot("Settings, signed out")
        tapButton("Continue with ChatGPT", timeout: 15)
        allowSignInSheet(timeout: 20)
        // OpenAI's notice, once, after signing in.
        let gotIt = app.buttons["Got it"]
        if gotIt.waitForExistence(timeout: 45) { gotIt.tap() }
        XCTAssertTrue(app.buttons["Sign out of ChatGPT"].waitForExistence(timeout: 30), "Signing in from Settings didn’t sign in")
        shot("Settings, signed in")
        // Settings says once what goes to ChatGPT: it said it under Who
        // reads and again under Reading (ChatGPTJourney run 1, FA7F30CB).
        // Library sync now comes first. The form creates the Reading footer
        // as it scrolls into view, so look for it beside the switches.
        let disclosures = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Spine sends"))
        for _ in 0..<3 {
            if disclosures.firstMatch.exists && disclosures.firstMatch.isHittable { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(disclosures.firstMatch.waitForExistence(timeout: 5), "Missing ChatGPT disclosure under Reading")
        XCTAssertEqual(disclosures.count, 1, "Settings should say what goes to ChatGPT once")
        shot("Reading and ChatGPT disclosure")
        tapButton("Done")

        let sample = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Self-Reliance")).firstMatch
        XCTAssertTrue(sample.waitForExistence(timeout: 15), "The library has no sample essay")
        sample.tap()
        tapButton("Reading notes", timeout: 15)
        let again = app.buttons["Ask ChatGPT to read it"]
        XCTAssertTrue(again.waitForExistence(timeout: 10), "The notes don’t offer to read the sample")
        // The sheet settles at its first height.
        sleep(1)
        shot("the reading notes")
        // The sheet floats 8 points above the foot of the screen.
        let foot = app.windows.firstMatch.frame.maxY - 8
        XCTAssertLessThanOrEqual(again.frame.maxY, foot, "“Ask ChatGPT to read it” runs past the sheet: \(again.frame), foot \(foot)")
    }
}
