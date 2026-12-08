import XCTest

/// Ben has ChatGPT Plus and wants to read an essay he saw on Hacker News. He
/// installs Spine, signs in with ChatGPT from the first screens, types the
/// essay's address into the add-link sheet and watches ChatGPT read it,
/// trying the lenses as it goes. He closes the essay and opens it again. Then,
/// with Spine still open, he looks for his usage in Settings, signs out and
/// signs in again.
///
/// The two tests are one afternoon, in order. The second picks up the Spine
/// the first left running, rather than launching it again: on CI, which
/// builds without signing, Spine launched again had lost the sign-in.
final class ChatGPTJourney: Journey {
    static let essay = "http://www.paulgraham.com/superlinear.html"
    static let title = "Superlinear Returns"
    static let site = "paulgraham.com"
    static let lensNames = ["Read", "Skim", "Supercut", "Outline"]
    static let readingLines = ["ChatGPT is reading", "Writing section notes", "Writing bridges for the folds"]

    @MainActor
    func testA_SignsInWithChatGPTAndReadsAnEssay() throws {
        launchAsNewInstall(standIn: .normal)

        // What Spine does.
        let next = app.buttons["Continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 30), "The first screen has no Continue")
        sleep(2)
        shot("first screen")
        next.tap()

        // Who reads: ChatGPT, on his own plan.
        waitFor("Let ChatGPT read with you")
        sleep(1)
        shot("ChatGPT screen")
        checkButtonsHaveNames("the ChatGPT screen")
        tapButton("Continue with ChatGPT")
        note("Tapped Continue with ChatGPT")
        allowSignInSheet(timeout: 20)
        note("Allowed the sign-in sheet")
        usleep(500_000)
        shot("sign-in sheet")

        // OpenAI's notice, once, after the sheet goes away.
        let gotIt = app.buttons["Got it"]
        if gotIt.waitForExistence(timeout: 45) {
            note("OpenAI's notice showed")
            sleep(1)
            shot("OpenAI's notice")
            checkButtonsHaveNames("OpenAI's notice")
            gotIt.tap()
        } else {
            shot("no notice after signing in")
            XCTFail("OpenAI's notice never showed after signing in")
            reportAlert()
            print(app.debugDescription)
        }

        // How to send Spine an article.
        if !app.staticTexts["Send Spine an article"].waitForExistence(timeout: 15) {
            shot("stuck after signing in")
            XCTFail("Signing in didn't move on to the share screen")
            print(app.debugDescription)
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
        XCTAssertTrue(field.waitForExistence(timeout: 15), "The add-link sheet has no field")
        shot("add-link sheet")
        field.tap()
        field.typeText(Self.essay)
        shot("address typed")
        let addButton = app.buttons.matching(NSPredicate(format: "label == %@", "Add")).firstMatch
        XCTAssertTrue(addButton.waitForExistence(timeout: 5), "The add-link sheet has no Add")
        XCTAssertTrue(addButton.isEnabled, "Add stays off with a whole address typed")
        addButton.tap()
        let added = Date()
        note("Added the essay")

        // He watches ChatGPT read, with a look every 3 seconds, and tries each
        // lens as soon as the lenses are there.
        var toTry = ["Supercut", "Outline", "Read", "Skim"]
        watch(since: added, "after adding", trying: &toTry)
        note("After watching: \(glance())")

        // No essay yet: he gives Spine longer, and if it gives up, he takes
        // its offer to try again.
        if !lens("Supercut").exists {
            let noArticle = app.staticTexts["No article here"]
            waitForEither(lens("Supercut"), noArticle, timeout: 45)
            shot("\(seconds(since: added)) s after adding")
            note("Still waiting \(seconds(since: added)) s after adding: \(glance()), No article here: \(noArticle.exists)")
            if noArticle.exists {
                XCTFail("Spine found no article at the essay's address, \(seconds(since: added)) s after adding")
                note("The reader says: \(app.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | "))")
                checkButtonsHaveNames("the reader with no article")
                tapButton("Try again")
                let retried = Date()
                note("Tapped Try again")
                sleep(3)
                shot("3 s after trying again")
                waitForEither(lens("Supercut"), noArticle, timeout: 60)
                note("\(seconds(since: retried)) s after trying again: \(glance()), No article here: \(noArticle.exists)")
                if lens("Supercut").exists {
                    watch(since: Date(), "after it opened", trying: &toTry)
                } else {
                    shot("\(seconds(since: retried)) s after trying again")
                }
            }
        }
        guard lens("Supercut").exists else {
            XCTFail("The essay never opened")
            closeArticle()
            shot("library, the essay unread")
            let row = essayRow
            note("Library row: \(row.waitForExistence(timeout: 10) ? row.label : "none")")
            return
        }
        if !toTry.isEmpty { XCTFail("Never got to try \(toTry.joined(separator: ", ")) while ChatGPT read") }
        closeNotesIfOpen()

        // He closes the essay and comes back to it.
        closeArticle()
        let row = essayRow
        XCTAssertTrue(row.waitForExistence(timeout: 15), "The essay isn't in the library")
        sleep(1)
        shot("library with the essay")
        note("Library row: \(row.label)")
        let reopened = Date()
        row.tap()
        note("Opening the essay again")
        shot("opening it again")
        let back = lens("Supercut").waitForExistence(timeout: 15)
        note("Lenses there \(seconds(since: reopened)) s after tapping: \(back)")
        shot("opened again")
        note("Opened again: \(glance())")
        // At once, with its notes: no reading line, and the lenses have their times.
        let readingAgain = app.staticTexts.matching(NSPredicate(format: "label IN %@", Self.readingLines)).firstMatch
        XCTAssertFalse(readingAgain.waitForExistence(timeout: 4), "ChatGPT read the essay again")
        let supercut = lens("Supercut").value as? String
        XCTAssertTrue(supercut?.contains("minutes") == true, "Supercut has no time on opening again: \(String(describing: supercut))")
        shot("a few seconds after opening again")

        // The reading notes say where the notes came from.
        tapButton("Reading notes")
        let saved = app.staticTexts["Notes saved from before"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10), "The reading notes don't say the notes were saved from before")
        sleep(1)
        shot("reading notes")
        let usage = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Manage usage")).firstMatch
        note("Manage usage in the reading notes: \(usage.exists)")
        closeNotesIfOpen()
        shot("reading notes closed")
        closeArticle()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10), "Didn't get back to the library")
        shot("library after reading")
    }

    @MainActor
    func testB_FindsManageUsageSignsOutAndInAgain() throws {
        // A little later, in the Spine he left open.
        resumeSpine()
        let settingsButton = app.buttons["Settings"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 20), "The library has no Settings")
        shot("library, a little later")
        settingsButton.tap()

        // Where's his usage?
        XCTAssertTrue(app.staticTexts["Who reads"].waitForExistence(timeout: 15), "Settings didn't open")
        sleep(1)
        shot("Settings")
        print(app.debugDescription)
        checkButtonsHaveNames("Settings")
        if !app.buttons["Sign out of ChatGPT"].exists {
            XCTFail("Settings shows him signed out before he signed out")
            shot("Settings, signed out already")
            signInFromSettings()
        }
        let manage = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Manage usage")).firstMatch
        if manage.waitForExistence(timeout: 10) {
            note("Manage usage in Settings: \(manage.debugDescription)")
            manage.tap()
            let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
            note("Manage usage opened Safari: \(safari.wait(for: .runningForeground, timeout: 15))")
            sleep(4)
            shot("Manage usage")
            // Safari can take a while to show the page on a fresh phone.
            sleep(10)
            shot("Manage usage, 14 s later")
            print(safari.debugDescription)
            app.activate()
            XCTAssertTrue(app.staticTexts["Who reads"].waitForExistence(timeout: 15), "Settings wasn't there on coming back")
            sleep(1)
            shot("back in Settings")
        } else {
            XCTFail("Settings has no Manage usage")
        }

        // He signs out.
        tapButton("Sign out of ChatGPT")
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "Sign out")).firstMatch
        if confirm.waitForExistence(timeout: 10) {
            sleep(1)
            shot("sign-out question")
            let question = app.alerts["Sign out of ChatGPT?"]
            note("The sign-out question is an alert: \(question.exists); its Cancel: \(question.buttons["Cancel"].exists); Sign out at \(confirm.frame)")
            confirm.tap()
            note("Signed out")
        } else {
            shot("no sign-out question")
            XCTFail("No Sign out to confirm")
            print(app.debugDescription)
        }
        let unconfirmed = app.alerts["Signed out on this iPhone"]
        if unconfirmed.waitForExistence(timeout: 3) {
            shot("sign-out not confirmed")
            unconfirmed.buttons["OK"].tap()
        }
        XCTAssertTrue(app.staticTexts["Use your ChatGPT plan"].waitForExistence(timeout: 15), "Settings doesn't show him signed out")
        sleep(1)
        shot("signed out")

        // The notes Spine saved stay, as the question promised.
        tapButton("Done")
        let row = essayRow
        if row.waitForExistence(timeout: 10) {
            row.tap()
            if lens("Supercut").waitForExistence(timeout: 15) {
                sleep(2)
                shot("the essay, signed out")
                note("Signed out: \(glance())")
                let supercut = lens("Supercut").value as? String
                XCTAssertTrue(supercut?.contains("minutes") == true, "The saved notes went with the sign-out: \(String(describing: supercut))")
            } else {
                shot("the essay didn't open signed out")
                XCTFail("The essay didn't open signed out")
            }
            closeArticle()
        } else {
            XCTFail("The essay isn't in the library")
        }

        // He signs in again, from Settings.
        tapButton("Settings")
        XCTAssertTrue(app.staticTexts["Use your ChatGPT plan"].waitForExistence(timeout: 10), "Settings doesn't offer to sign in")
        signInFromSettings()
        sleep(1)
        shot("signed in again")
        // OpenAI's notice is once only.
        XCTAssertFalse(app.buttons["Got it"].waitForExistence(timeout: 4), "OpenAI's notice showed a second time")
        tapButton("Done")
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10), "Didn't get back to the library")
        shot("library at the end")

        // Leave the simulator as the tests after this one expect: nothing saved, signed out.
        app.terminate()
        launch(standIn: .normal, reset: true)
        app.terminate()
    }

    // MARK: Helpers

    /// The essay's row in the library, by its title or its site: a row that
    /// couldn't find its article has no title.
    @MainActor
    var essayRow: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@ OR label BEGINSWITH %@", Self.title, Self.site)).firstMatch
    }

    /// A look every 3 seconds for about 20 seconds, trying each lens still to
    /// try as soon as the lenses are there.
    @MainActor
    func watch(since start: Date, _ moment: String, trying toTry: inout [String]) {
        for tick in 0..<8 {
            pause(until: start.addingTimeInterval(Double(tick * 3)))
            shot("\(seconds(since: start)) s \(moment)")
            guard tick > 0, let name = toTry.first else { continue }
            let segment = lens(name)
            if segment.exists {
                segment.tap()
                toTry.removeFirst()
                note("Chose \(name) \(seconds(since: start)) s \(moment)")
            } else {
                note("No lenses yet \(seconds(since: start)) s \(moment)")
            }
        }
    }

    /// Waits until either element is there, looking once a second.
    @MainActor
    func waitForEither(_ one: XCUIElement, _ other: XCUIElement, timeout: TimeInterval) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end, !one.exists, !other.exists { sleep(1) }
    }

    /// The Spine the first test left running, as he left it. Launched again,
    /// with the same stand-in, only if it isn't running.
    @MainActor
    func resumeSpine() {
        let running = XCUIApplication()
        if running.state == .notRunning {
            note("Spine wasn't running: launching it again")
            launch(["-SpineOnboarded", "YES"], standIn: .normal, reset: false)
            return
        }
        app = running
        app.activate()
        note("Picked up the running Spine")
        if app.buttons["Settings"].waitForExistence(timeout: 5) { return }
        // The first test stopped somewhere else.
        print(app.debugDescription)
        closeNotesIfOpen()
        if app.buttons["Done"].exists { app.buttons["Done"].tap() }
        if app.buttons["BackButton"].exists { closeArticle() }
    }

    /// Continue with ChatGPT in Settings, through iOS's question, until
    /// Settings shows him signed in.
    @MainActor
    func signInFromSettings() {
        tapButton("Continue with ChatGPT")
        note("Signing in from Settings")
        // Let iOS's question finish appearing before the helper photographs it.
        if springboard.alerts.firstMatch.waitForExistence(timeout: 20) { sleep(1) }
        allowSignInSheet(timeout: 20)
        usleep(500_000)
        shot("signing in from Settings")
        if !app.buttons["Sign out of ChatGPT"].waitForExistence(timeout: 30) {
            shot("not signed in")
            XCTFail("Signing in from Settings didn't sign him in")
            reportAlert()
        }
    }

    /// An alert in the app, with what it says, then out of the way.
    @MainActor
    func reportAlert() {
        let alert = app.alerts.firstMatch
        guard alert.exists else { return }
        shot("an alert")
        note("Alert: \(alert.label): \(alert.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | "))")
        alert.buttons.firstMatch.tap()
    }

    /// A lens in the reader's lens bar.
    @MainActor
    func lens(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
    }

    /// Closes the reading notes, if they're open, by tapping the page above
    /// them. Their Reading ideas heading tells them from the article's footer,
    /// which says "Reading ideas from".
    @MainActor
    func closeNotesIfOpen() {
        let heading = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Reading ideas")).firstMatch
        guard heading.exists else { return }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        if !heading.waitForNonExistence(timeout: 3) {
            note("The notes stayed open after a tap above them: swiping them down")
            heading.swipeDown()
            _ = heading.waitForNonExistence(timeout: 3)
        }
    }

    /// Back to the library with the back button. The buttons step aside while
    /// reading down; a tap on the page brings them back.
    @MainActor
    func closeArticle() {
        let back = app.buttons["BackButton"]
        if !back.waitForExistence(timeout: 5) {
            note("No back button: tapping the page to bring the buttons back")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        if back.waitForExistence(timeout: 5) {
            back.tap()
        } else {
            XCTFail("No way back to the library")
            print(app.navigationBars.firstMatch.debugDescription)
        }
        sleep(1)
    }

    /// What the reader shows just now: each lens's time and the status line,
    /// from one snapshot of the screen.
    @MainActor
    func glance() -> String {
        guard let root = try? app.snapshot() else { return "no snapshot" }
        var lenses: [String: String] = [:]
        var status: [String] = []
        let lines = Self.readingLines + ["Ready", "Let ChatGPT read", "Usage limit reached", "Read with ChatGPT", "A short piece", "ChatGPT couldn", "Sign in"]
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

    func pause(until moment: Date) {
        let rest = moment.timeIntervalSinceNow
        if rest > 0 { usleep(UInt32(rest * 1_000_000)) }
    }

    func seconds(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start).rounded())
    }

    /// A line in ui-tests.log, easy to find, with the time to match the stand-in's log.
    func note(_ text: String) {
        print("JOURNEY \(ISO8601DateFormatter().string(from: Date())): \(text)")
    }
}
