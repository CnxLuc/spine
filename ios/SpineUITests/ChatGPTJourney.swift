import XCTest

/// Ben has ChatGPT Plus and wants to read an essay he saw on Hacker News. He
/// installs Spine, signs in with ChatGPT from the first screens, types the
/// essay's address into the add-link sheet and watches ChatGPT read it,
/// trying the lenses as it goes. He closes the essay and opens it again. Then,
/// with Spine still open, he looks for his usage in Settings, signs out and
/// signs in again. That evening, on a train with a bad signal, he adds
/// another essay, and its page never loads.
///
/// The three tests are one afternoon and evening, in order. Each picks up the
/// Spine the one before left running, rather than launching it again: on CI,
/// which builds without signing, Spine launched again had lost the sign-in.
///
/// Lines in ui-tests.log with "CHECK" say whether a problem testers found on
/// 8 December is still there: a page that didn't load called "No article
/// here", the sign-out question over his account, and "1 minutes".
final class ChatGPTJourney: Journey {
    static let essay = "http://www.paulgraham.com/superlinear.html"
    static let title = "Superlinear Returns"
    static let site = "paulgraham.com"
    static let lensNames = ["Read", "Skim", "Supercut", "Outline"]
    static let readingLines = ["ChatGPT is reading", "Writing section notes", "Writing bridges for the folds"]
    /// The reader's headings when it gives up on a page: the page loaded with
    /// nothing to read in it, or the page didn't load at all.
    static let noArticle = "No article here"
    static let couldntOpen = "Couldn\u{2019}t open this page"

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
            let gaveUp = failureHeading
            waitForEither(lens("Supercut"), gaveUp, timeout: 45)
            shot("\(seconds(since: added)) s after adding")
            note("Still waiting \(seconds(since: added)) s after adding: \(glance()), the reader gave up: \(gaveUp.exists ? "“\(gaveUp.label)”" : "no")")
            if gaveUp.exists {
                XCTFail("Spine couldn't open the essay's address, \(seconds(since: added)) s after adding: “\(gaveUp.label)”")
                note("The reader says: \(app.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | "))")
                describeFailure("the essay, \(seconds(since: added)) s after adding")
                checkButtonsHaveNames("the reader with no article")
                tapButton("Try again")
                let retried = Date()
                note("Tapped Try again")
                sleep(3)
                shot("3 s after trying again")
                waitForEither(lens("Supercut"), gaveUp, timeout: 60)
                note("\(seconds(since: retried)) s after trying again: \(glance()), the reader gave up: \(gaveUp.exists ? "“\(gaveUp.label)”" : "no")")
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
        checkMinutes("once ChatGPT had read it")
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
        // “1 minute” or “8 minutes”.
        XCTAssertTrue(supercut?.contains("minute") == true, "Supercut has no time on opening again: \(String(describing: supercut))")
        shot("a few seconds after opening again")
        checkMinutes("on opening it again")

        // The reading notes say where the notes came from, and who wrote them.
        tapButton("Reading notes")
        let saved = app.staticTexts["Notes saved from before"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10), "The reading notes don't say the notes were saved from before")
        sleep(1)
        shot("reading notes")
        checkCredit()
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

        // He signs out. Where his email is, to see whether the question hides it.
        let email = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "@")).firstMatch
        let account = email.exists ? email.frame : CGRect.null
        tapButton("Sign out of ChatGPT")
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "Sign out")).firstMatch
        if confirm.waitForExistence(timeout: 10) {
            sleep(1)
            shot("sign-out question")
            let question = app.alerts["Sign out of ChatGPT?"]
            note("The sign-out question is an alert: \(question.exists); its Cancel: \(question.buttons["Cancel"].exists); Sign out at \(confirm.frame)")
            checkSignOutQuestion(question, account: account)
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
                // “1 minute” or “8 minutes”.
                XCTAssertTrue(supercut?.contains("minute") == true, "The saved notes went with the sign-out: \(String(describing: supercut))")
                checkMinutes("with him signed out")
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
        // He leaves Spine open: the evening's test picks it up.
    }

    /// That evening, on a train with a bad signal, he adds another essay. Its
    /// site never answers: the address is a server this test runs, which takes
    /// the connection and never replies, as a stalled site does. On 8 December
    /// Spine showed “Finding the article…” for about 50 seconds, then said
    /// “No article here”. It should say it couldn't open the page, with Try
    /// again first.
    @MainActor
    func testC_AddsAnEssayWhosePageNeverLoads() throws {
        // Leave the simulator as the tests after this one expect: nothing
        // saved, signed out. Whatever happens here.
        addTeardownBlock { @MainActor in
            let spine = XCUIApplication()
            spine.terminate()
            let server = "http://127.0.0.1:\(StandIn.normal.rawValue)"
            spine.launchArguments = ["-SpineReset", "YES", "-SpineOpenAIIssuer", server, "-SpineOpenAIAPI", "\(server)/v1"]
            spine.launch()
            spine.terminate()
        }
        guard let silent = SilentServer() else {
            XCTFail("Couldn't start the server that never answers")
            return
        }
        defer { silent.stop() }
        note("A server that never answers is listening on 127.0.0.1:\(silent.port)")

        resumeSpine()
        let add = app.buttons["Add a link"]
        guard add.waitForExistence(timeout: 20) else {
            shot("no library that evening")
            XCTFail("The library has no Add a link")
            return
        }
        sleep(1)
        shot("library, that evening")
        add.tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "The add-link sheet has no field")
        field.tap()
        let address = "http://127.0.0.1:\(silent.port)/essays/the-next-one.html"
        field.typeText(address)
        shot("address of a page that never loads")
        let addButton = app.buttons.matching(NSPredicate(format: "label == %@", "Add")).firstMatch
        XCTAssertTrue(addButton.waitForExistence(timeout: 5), "The add-link sheet has no Add")
        addButton.tap()
        let added = Date()
        note("Added \(address), a page that never answers")

        // He waits, with a look at 3 seconds and then every 10, for up to 100.
        let gaveUp = failureHeading
        var after: Int?
        for moment in [3, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100] {
            let rest = added.addingTimeInterval(Double(moment)).timeIntervalSinceNow
            if gaveUp.waitForExistence(timeout: max(rest, 0.1)) {
                after = seconds(since: added)
                break
            }
            shot("\(moment) s after adding the page that never loads")
            note("\(seconds(since: added)) s after adding the page that never loads: \(glance())")
        }
        guard let after else {
            note("CHECK a page that never loads: \(seconds(since: added)) s after adding, Spine still hadn't said what happened: STILL THERE")
            XCTFail("Spine said nothing 100 s after adding a page that never answers")
            closeArticle()
            shot("library, the page still loading")
            return
        }
        sleep(1)
        shot("Spine gives up on the page")
        let seen = describeFailure("the page that never loads")
        let gone = seen.heading == Self.couldntOpen && seen.tryAgainFirst
        note("CHECK a page that never loads: after \(after) s the reader says “\(seen.heading)”, with Try again first: \(seen.tryAgainFirst): \(gone ? "GONE" : "STILL THERE")")
        note("CHECK how long a page that never loads takes: \(after) s of “Finding the article…” before Spine said anything")
        XCTAssertEqual(seen.heading, Self.couldntOpen, "A page that never loaded is called “\(seen.heading)”")
        XCTAssertTrue(seen.tryAgainFirst, "Try again isn't the first way out of a page that never loaded")
        checkButtonsHaveNames("the reader, the page that never loaded")

        // Back in the library, the row says what happened.
        closeArticle()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "127.0.0.1")).firstMatch
        if row.waitForExistence(timeout: 10) {
            sleep(1)
            shot("library, the page that never loaded")
            let blames = row.label.contains("find an article")
            note("CHECK the library row for the page that never loaded: “\(row.label)”: \(blames ? "STILL THERE, it blames the page" : "GONE")")
            XCTAssertFalse(blames, "The library row says the page that never loaded has no article")
        } else {
            shot("library, no row for the page that never loaded")
            XCTFail("The page that never loaded isn't in the library")
        }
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

    /// A button by its whole name.
    @MainActor
    func exactButton(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
    }

    /// The reader's heading once it has given up on a page, whichever it is.
    @MainActor
    var failureHeading: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label IN %@", [Self.noArticle, Self.couldntOpen])).firstMatch
    }

    /// What the reader says once it has given up on a page: its heading, its
    /// words, and which way out comes first.
    @MainActor
    @discardableResult
    func describeFailure(_ moment: String) -> (heading: String, tryAgainFirst: Bool) {
        let heading = failureHeading.exists ? failureHeading.label : "none"
        let words = app.staticTexts.allElementsBoundByIndex.map { $0.label }.filter { !$0.isEmpty }
        let tryAgain = exactButton("Try again")
        let safari = exactButton("Open in Safari")
        var first = "neither Try again nor Open in Safari"
        if tryAgain.exists, safari.exists {
            let one = tryAgain.frame, other = safari.frame
            // Side by side, or one above the other at large text sizes.
            let tryAgainFirst = abs(one.minY - other.minY) < 10 ? one.minX < other.minX : one.minY < other.minY
            first = tryAgainFirst ? "Try again" : "Open in Safari"
            note("The reader's buttons for \(moment): Try again at \(one), Open in Safari at \(other)")
        } else if tryAgain.exists {
            first = "Try again, with no Open in Safari"
        } else if safari.exists {
            first = "Open in Safari, with no Try again"
        }
        note("The reader gave up on \(moment): heading “\(heading)”, first button \(first). It says: \(words.joined(separator: " | "))")
        return (heading, first == "Try again")
    }

    /// The time each lens gives VoiceOver. On 8 December the Outline lens
    /// said “1 minutes”.
    @MainActor
    func checkMinutes(_ moment: String) {
        var said: [String] = []
        var plural: [String] = []
        var single: [String] = []
        for name in Self.lensNames {
            let button = lens(name)
            let value = button.exists ? (button.value as? String ?? "no value") : "missing"
            said.append("\(name) “\(value)”")
            if value == "1 minutes" { plural.append(name) }
            if value == "1 minute" { single.append(name) }
        }
        let verdict = !plural.isEmpty ? "STILL THERE, in \(plural.joined(separator: ", "))"
            : single.isEmpty ? "no lens at 1 minute, so this can't tell"
            : "GONE, \(single.joined(separator: ", ")) says “1 minute”"
        note("CHECK lens times \(moment): \(said.joined(separator: ", ")). “1 minutes”: \(verdict)")
        XCTAssertTrue(plural.isEmpty, "VoiceOver hears “1 minutes” for \(plural.joined(separator: ", ")) \(moment)")
    }

    /// The reading notes say who wrote them: ChatGPT, for his essay.
    @MainActor
    func checkCredit() {
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "Read by", "Read on")).firstMatch
        let credit = line.exists ? line.label : "none"
        let named = credit.hasPrefix("Read by ChatGPT")
        note("CHECK the reading notes say who wrote them: “\(credit)”: \(named ? "yes, ChatGPT" : "NO")")
        XCTAssertTrue(named, "The reading notes don't say ChatGPT read the essay: “\(credit)”")
    }

    /// On 8 December the sign-out question was a bubble that pointed at the
    /// wrong row, lay over his name and email, and had no Cancel.
    @MainActor
    func checkSignOutQuestion(_ question: XCUIElement, account: CGRect) {
        guard question.exists else {
            note("CHECK sign-out question: not an alert: STILL THERE")
            XCTFail("The sign-out question isn't an alert")
            return
        }
        let cancel = question.buttons["Cancel"].exists
        let frame = question.frame
        let covers = !account.isNull && frame.intersects(account)
        let over = account.isNull ? "can't tell, no email seen before" : "\(covers)"
        let says = question.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
        let gone = cancel && !covers && !account.isNull
        note("CHECK sign-out question: an alert at \(frame), with Cancel: \(cancel), over his email at \(account): \(over). It says: \(says). \(gone ? "GONE" : "STILL THERE")")
        XCTAssertTrue(cancel, "The sign-out question has no Cancel")
        XCTAssertFalse(covers, "The sign-out question lies over his email")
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
            + ["Finding the article", "Opening", Self.noArticle, Self.couldntOpen, "Spine couldn"]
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

/// A site that never answers: a socket that takes connections and never
/// replies, as a stalled server does. The simulator shares the Mac's network,
/// so Spine reaches it at 127.0.0.1, on a port the system picks.
final class SilentServer {
    let port: UInt16
    private let descriptor: Int32

    init?() {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        // Listens without ever accepting: the system still completes each
        // connection and holds what Spine sends, and nothing comes back.
        let ready = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(descriptor, generic, length) == 0
                    && listen(descriptor, 64) == 0
                    && getsockname(descriptor, generic, &length) == 0
            }
        }
        guard ready else {
            close(descriptor)
            return nil
        }
        self.descriptor = descriptor
        port = UInt16(bigEndian: address.sin_port)
    }

    func stop() {
        close(descriptor)
    }
}
