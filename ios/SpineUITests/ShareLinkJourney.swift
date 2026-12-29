import XCTest

/// Sending a piece as a Spine link, and opening one that was sent. A share
/// server on this computer stands in for the real one, with a link in it from
/// Ada: `node test/share-server.mjs 8769`, which CI starts before the tests.
final class ShareLinkJourney: Journey {
    private let server = StandIn.share.address
    // A device that server's test key signs for, as there's no App Attest in
    // the simulator to vouch for this one. It opens nothing else.
    private let device = "BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc.tzAMC0TyHz9SmZbA--oD6E2-SLXjkiLrHG3Q7dIIcok"

    /// The first link asks who it's from. After that, Share goes straight to
    /// iOS's sheet, until the link is stopped from the … menu.
    @MainActor
    func testAPieceIsSharedAndStopped() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineOpen", "first", "-SpineShareServer", server, "-SpineShareDevice", device])
        let share = app.buttons["Share"]
        XCTAssertTrue(share.waitForExistence(timeout: 30), "The essay has no Share button")
        // Settings made room for it, so the time left still shows.
        XCTAssertFalse(app.buttons["Settings"].exists, "Settings and Share crowd out the time left")
        waitFor("eminent painter", timeout: 20)
        shot("the essay, with Share")
        share.tap()
        let question = app.alerts["Who’s it from?"]
        XCTAssertTrue(question.waitForExistence(timeout: 10), "The first link didn’t ask who it’s from")
        question.textFields.firstMatch.tap()
        question.textFields.firstMatch.typeText("Ada")
        shot("who it's from")
        question.buttons["Continue"].tap()
        closeTheShareSheet("the share sheet")

        share.tap()
        closeTheShareSheet("the share sheet, the second time")

        app.buttons["More"].tap()
        let stop = app.buttons["Stop sharing"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10), "A shared piece can’t be stopped")
        shot("the menu")
        stop.tap()
        let sure = app.alerts["Stop sharing?"]
        XCTAssertTrue(sure.waitForExistence(timeout: 10), "Stop sharing didn’t ask first")
        sure.buttons["Stop sharing"].tap()
        waitFor("Link deleted")
        shot("the link is deleted")
    }

    /// With no computer and no code to paste, one tap starts a library, and the
    /// assistant's section then has the code to sign in with.
    @MainActor
    func testSyncTurnsOnWithoutACode() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineShareServer", server, "-SpineShareDevice", device, "-SpineMemorySyncVault", "YES"])
        tapButton("Settings")
        let turnOn = app.buttons["Turn on sync"].firstMatch
        XCTAssertTrue(turnOn.waitForExistence(timeout: 10), "Settings can’t turn on sync")
        shot("sync is off")
        turnOn.tap()
        XCTAssertTrue(app.staticTexts["Sync is on"].waitForExistence(timeout: 30), "Sync never turned on")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Last synced")).firstMatch.waitForExistence(timeout: 30), "The new library never synced")
        shot("sync is on")
        let code = app.buttons["Copy pairing code"]
        let guide = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "See the setup guide")).firstMatch
        for _ in 0..<14 where !(code.exists && guide.exists && guide.isHittable) {
            // A swipe coasts past the section, and the form drops rows off screen.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.8))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.4)),
                       withVelocity: .default, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(code.exists, "There’s no code to sign an assistant in with")
        XCTAssertTrue(guide.exists, "There’s no way to the guide")
        shot("the assistant section")
        code.tap()
        XCTAssertTrue(app.buttons["Copied (expires in 10 min)"].waitForExistence(timeout: 5), "The code wasn’t copied")
    }

    /// From “Open in the app” on the link's page: the piece says who sent it,
    /// every lens works at once with nobody signed in, and it stays in the
    /// library under its own name.
    @MainActor
    func testALinkOpensWithItsSenderAndNotes() throws {
        launch(["-SpineOnboarded", "YES", "-SpineShareServer", server])
        XCTAssertTrue(app.buttons["Add a link"].waitForExistence(timeout: 15), "The library never showed")
        app.open(try XCTUnwrap(URL(string: "spine://open?url=\(server)/FromAda1")))
        waitFor("Ada shared this with you", timeout: 30)
        for lens in ["Read", "Skim", "Supercut", "Outline"] {
            let ready = app.buttons.matching(NSPredicate(format: "label == %@ AND value CONTAINS %@", lens, "minute")).firstMatch
            XCTAssertTrue(ready.waitForExistence(timeout: 15), "\(lens) isn’t ready: the notes didn’t come with the link")
        }
        shot("a piece from Ada")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Self-Reliance", "From Ada")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "The library doesn’t say who the piece is from")
        XCTAssertFalse(app.staticTexts["A shared article"].exists, "The link stayed in the library beside its piece")
        shot("the library")
    }

    /// Someone new who taps a link gets the piece first, even with the welcome
    /// screens up. Those come back the next time they open Spine by itself.
    @MainActor
    func testANewcomerGetsThePieceBeforeTheWelcome() throws {
        let link = try XCTUnwrap(URL(string: "spine://open?url=\(server)/FromAda1"))
        launch(["-SpineShareServer", server])
        let welcome = app.buttons["Continue with ChatGPT"]
        XCTAssertTrue(welcome.waitForExistence(timeout: 15), "A new install shows no welcome screens")
        XCUIDevice.shared.system.open(link)
        waitFor("Ada shared this with you", timeout: 30)
        XCTAssertTrue(welcome.waitForNonExistence(timeout: 5), "The welcome screens cover the piece")
        shot("the piece, before the welcome")

        app.terminate()
        launch(["-SpineShareServer", server], reset: false)
        XCTAssertTrue(welcome.waitForExistence(timeout: 15), "The welcome screens never came back")
        shot("the welcome, the next time")

        // This time the link starts Spine.
        app.terminate()
        app.open(link)
        waitFor("Ada shared this with you", timeout: 30)
        XCTAssertFalse(welcome.exists, "The welcome screens cover the piece when a link starts Spine")
    }

    @MainActor
    func testALinkThatStoppedWorkingSaysSo() throws {
        launch(["-SpineOnboarded", "YES", "-SpineShareServer", server, "-SpineAdd", "\(server)/NotThere", "-SpineOpen", "first"])
        waitFor("This link doesn’t work any more", timeout: 30)
        shot("a link that's gone")
    }

    /// The sheet takes the piece's title from the link's own page, so seeing it
    /// there means the link works.
    @MainActor
    private func closeTheShareSheet(_ name: String) {
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 20), "The share sheet never opened")
        let title = sheet.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Self-Reliance")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20), "The share sheet shows no title from the link’s page")
        shot(name)
        // Above the sheet, which has no button to close it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), "The share sheet stayed open")
    }
}
