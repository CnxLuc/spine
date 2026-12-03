import XCTest

/// Ben has ChatGPT Plus and wants to read an essay he saw on Hacker News. He
/// installs Spine, signs in with ChatGPT from the first screens, types the
/// essay's address into the add-link sheet and watches ChatGPT read it. Later
/// he looks for his usage in Settings, signs out and signs in again.
///
/// The two tests run in order, as one person's day: the second picks up the
/// library and the sign-in the first one left, and clears them at the end.
final class ChatGPTJourney: Journey {
    static let essay = "http://www.paulgraham.com/superlinear.html"
    static let lensNames = ["Read", "Skim", "Supercut", "Outline"]

    @MainActor
    func testA_SignsInWithChatGPTAndReadsAnEssay() throws {
        launchAsNewInstall(standIn: .normal)

        // What Spine does.
        let next = app.buttons["Continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 30), "The first screen has no Continue")
        sleep(1)
        shot("first screen")
        next.tap()

        // Who reads: ChatGPT, on his own plan.
        waitFor("Let ChatGPT read with you")
        sleep(1)
        shot("ChatGPT screen")
        checkButtonsHaveNames("the ChatGPT screen")
        tapButton("Continue with ChatGPT")
        signInSheet()

        // OpenAI's notice, once, after the sheet goes away.
        let notice = staticText(containing: "using your ChatGPT plan")
        if notice.waitForExistence(timeout: 30) {
            sleep(1)
            shot("OpenAI's notice")
            checkButtonsHaveNames("OpenAI's notice")
            tapButton("Got it")
        } else {
            shot("no notice after signing in")
            XCTFail("OpenAI's notice never showed after signing in")
            print(app.debugDescription)
        }

        // How to send Spine an article.
        if !staticText(containing: "Send Spine an article").waitForExistence(timeout: 15) {
            XCTFail("Signing in didn't move on to the next screen")
            shot("stuck after signing in")
            print(app.debugDescription)
            if app.alerts.firstMatch.exists { app.alerts.firstMatch.buttons.firstMatch.tap() }
            tapButton("Not now")
        }
        sleep(1)
        shot("share screen")
        tapButton("Start reading")

        // The library, with the sample essay.
        let add = app.buttons["Add a link"]
        XCTAssertTrue(add.waitForExistence(timeout: 15), "The library has no Add a link")
        sleep(1)
        shot("library")
        checkButtonsHaveNames("the library")
        add.tap()

        // He types the essay's address.
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "The add-link sheet has no field")
        sleep(1)
        shot("add-link sheet")
        field.tap()
        field.typeText(Self.essay)
        shot("address typed")
        let addButton = app.buttons.matching(NSPredicate(format: "label == %@", "Add")).firstMatch
        XCTAssertTrue(addButton.waitForExistence(timeout: 5), "The add-link sheet has no Add")
        XCTAssertTrue(addButton.isEnabled, "Add stays off with a whole address typed")
        addButton.tap()

        // Spine finds the essay; he watches until it opens.
        let added = Date()
        note("Added the essay")
        var opened = false
        var failed = false
        repeat {
            shot("\(seconds(since: added)) s after adding")
            opened = lens("Skim").waitForExistence(timeout: 3)
            failed = !opened && staticText(containing: "No article here").exists
        } while !opened && !failed && Date().timeIntervalSince(added) < 60
        guard opened else {
            shot("the essay never opened")
            XCTFail("The essay didn't open within a minute of adding it")
            print(app.debugDescription)
            return
        }
        let open = Date()
        note("The essay opened \(seconds(since: added)) s after adding. \(glance())")
        shot("the essay opens")
        print(app.debugDescription)

        // Every 3 seconds for about 20 seconds, trying each lens as ChatGPT reads.
        for name in ["Supercut", "Outline", "Read", "Skim", nil, nil] as [String?] {
            let tick = Date()
            if let name {
                tapLens(name)
                shot("\(name), \(seconds(since: open)) s into reading")
            } else {
                shot("\(seconds(since: open)) s into reading")
            }
            note("\(seconds(since: open)) s into reading: \(glance())")
            let rest = 3 - Date().timeIntervalSince(tick)
            if rest > 0 { usleep(UInt32(rest * 1_000_000)) }
        }

        // He closes the essay and comes back to it.
        closeArticle()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Superlinear")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "The essay isn't in the library")
        sleep(1)
        shot("library with the essay")
        note("Library row: \(row.label)")
        let reopened = Date()
        note("Opening the essay again")
        row.tap()
        shot("opening it again")
        XCTAssertTrue(lens("Supercut").waitForExistence(timeout: 10), "The essay didn't open again")
        note("Opened again after \(seconds(since: reopened)) s: \(glance())")
        shot("opened again")
        // At once, with its notes: no reading line, and the lenses have their times.
        let readingAgain = staticText(containing: "ChatGPT is reading")
        XCTAssertFalse(readingAgain.waitForExistence(timeout: 4), "ChatGPT read the essay again")
        let supercut = lens("Supercut")
        XCTAssertTrue((supercut.value as? String)?.contains("minutes") == true, "Supercut has no time on opening again: \(String(describing: supercut.value))")
        shot("a few seconds after opening again")

        // The reading notes say where the notes came from, and how to manage usage.
        tapButton("Reading notes")
        waitFor("Notes saved from before", timeout: 8)
        sleep(1)
        shot("reading notes")
        dismissSheet()
        closeArticle()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10), "Didn't get back to the library")
    }

    @MainActor
    func testB_FindsManageUsageSignsOutAndInAgain() throws {
        // Later the same day: Spine opens as he left it.
        launch(standIn: .normal, reset: false)
        let settingsButton = app.buttons["Settings"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 30), "The library has no Settings")
        sleep(1)
        shot("library, later")
        settingsButton.tap()

        // Where's his usage?
        waitFor("Who reads")
        sleep(1)
        shot("Settings")
        print(app.debugDescription)
        checkButtonsHaveNames("Settings")
        let manage = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Manage usage")).firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 10), "Settings has no Manage usage")
        if manage.exists {
            note("Manage usage: \(manage.debugDescription)")
            manage.tap()
            let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
            note("Manage usage opened Safari: \(safari.wait(for: .runningForeground, timeout: 15))")
            sleep(5)
            shot("Manage usage")
            app.activate()
            XCTAssertTrue(staticText(containing: "Who reads").waitForExistence(timeout: 15), "Settings wasn't there on coming back")
            shot("back in Settings")
        }

        // He signs out.
        tapButton("Sign out of ChatGPT")
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "Sign out")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "No Sign out to confirm")
        sleep(1)
        shot("sign-out question")
        if confirm.exists { confirm.tap() }
        waitFor("Use your ChatGPT plan", timeout: 15)
        sleep(1)
        shot("signed out")

        // The notes Spine saved stay, as the question promised.
        tapButton("Done")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Superlinear")).firstMatch
        if row.waitForExistence(timeout: 10) {
            row.tap()
            XCTAssertTrue(lens("Supercut").waitForExistence(timeout: 10), "The essay didn't open signed out")
            sleep(2)
            shot("the essay, signed out")
            note("Signed out: \(glance())")
            let supercut = lens("Supercut")
            XCTAssertTrue((supercut.value as? String)?.contains("minutes") == true, "The saved notes went with the sign-out: \(String(describing: supercut.value))")
            closeArticle()
        } else {
            XCTFail("The essay isn't in the library")
        }

        // He signs in again, from Settings.
        tapButton("Settings")
        waitFor("Use your ChatGPT plan", timeout: 10)
        tapButton("Continue with ChatGPT")
        signInSheet()
        shot("signing in again")
        XCTAssertTrue(app.buttons["Sign out of ChatGPT"].waitForExistence(timeout: 30), "Not signed in again")
        sleep(1)
        shot("signed in again")
        // OpenAI's notice is once only.
        XCTAssertFalse(staticText(containing: "using your ChatGPT plan").waitForExistence(timeout: 4), "OpenAI's notice showed a second time")
        tapButton("Done")
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10), "Didn't get back to the library")
        shot("library at the end")

        // Leave the simulator as the tests after this one expect: nothing saved, signed out.
        app.terminate()
        launch(standIn: .normal, reset: true)
        app.terminate()
    }

    // MARK: Helpers

    /// iOS asks before the sign-in sheet opens; the stand-in then signs in by itself.
    @MainActor
    func signInSheet() {
        let asked = springboard.alerts.firstMatch.waitForExistence(timeout: 20)
        note("iOS asked before the sign-in sheet: \(asked)")
        if !asked {
            shot("no question from iOS")
            print(springboard.debugDescription)
            print(app.debugDescription)
            let inApp = app.alerts.firstMatch.buttons["Continue"]
            if inApp.exists { inApp.tap() }
        }
        allowSignInSheet(timeout: 5)
        shot("sign-in sheet")
    }

    /// A lens in the reader's lens bar.
    @MainActor
    func lens(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
    }

    @MainActor
    func staticText(containing text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

    /// Taps a lens; one without notes yet opens the reading notes instead.
    @MainActor
    func tapLens(_ name: String) {
        let segment = lens(name)
        guard segment.waitForExistence(timeout: 5), segment.isHittable else {
            XCTFail("No \(name) lens to tap")
            return
        }
        segment.tap()
        if staticText(containing: "Reading ideas").waitForExistence(timeout: 1) {
            shot("\(name) opens the reading notes")
            dismissSheet()
        }
    }

    /// Back to the library, with the back button, or the edge swipe people use.
    @MainActor
    func closeArticle() {
        let back = app.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label == 'Back'")).firstMatch
        if back.waitForExistence(timeout: 5), back.isHittable {
            back.tap()
        } else {
            note("No back button; swiping from the edge")
            print(app.navigationBars.firstMatch.debugDescription)
            let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
            edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
        }
        sleep(1)
    }

    /// Closes a sheet that stops short of the top, by tapping above it.
    @MainActor
    func dismissSheet() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        if staticText(containing: "Reading ideas").waitForExistence(timeout: 2) {
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
            top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
            sleep(1)
        }
    }

    /// What the reader shows just now: each lens's time and the status line,
    /// from one snapshot of the screen.
    @MainActor
    func glance() -> String {
        guard let root = try? app.snapshot() else { return "no snapshot" }
        var lenses: [String: String] = [:]
        var status: [String] = []
        let lines = ["ChatGPT is reading", "Writing section notes", "Writing bridges", "Ready", "Let ChatGPT read", "Usage limit reached", "Read with ChatGPT", "A short piece", "ChatGPT couldn"]
        func walk(_ node: any XCUIElementSnapshot) {
            if node.elementType == .button, Self.lensNames.contains(node.label), lenses[node.label] == nil {
                lenses[node.label] = "\((node.value as? String) ?? "no value")\(node.isSelected ? ", chosen" : "")"
            }
            if node.elementType == .staticText, lines.contains(where: { node.label.hasPrefix($0) }) {
                status.append(node.label)
            }
            for child in node.children { walk(child) }
        }
        walk(root)
        let bar = Self.lensNames.map { "\($0) \(lenses[$0] ?? "missing")" }.joined(separator: "; ")
        return "lenses [\(bar)] status [\(status.joined(separator: " | "))]"
    }

    func seconds(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start).rounded())
    }

    /// A line in ui-tests.log, easy to find, with the time to match the stand-in's log.
    func note(_ text: String) {
        print("JOURNEY \(ISO8601DateFormatter().string(from: Date())): \(text)")
    }
}
