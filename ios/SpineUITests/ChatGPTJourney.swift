import XCTest

/// Ben has ChatGPT Plus and wants to read an essay he saw on Hacker News. He
/// installs Spine, signs in with ChatGPT from the first screens, types the
/// essay's address into the add-link sheet and watches ChatGPT read it,
/// trying the lenses as it goes. He closes the essay and opens it again. Then,
/// with Spine still open, he looks for his usage in Settings, signs out and
/// signs in again. That evening, on a train with a bad signal, he adds
/// another essay, and its page never loads. He tries again, twice. Later that
/// week he has used his plan a lot, and ChatGPT turns a read away.
///
/// The first three tests are one afternoon and evening, in order. Each picks
/// up the Spine the one before left running, rather than launching it again:
/// on CI, which builds without signing, Spine launched again had lost the
/// sign-in. The fourth starts Spine again, with his library, reading through
/// the stand-in that answers every read with ChatGPT's usage limit.
///
/// Lines in ui-tests.log with "CHECK" say whether what testers found on
/// 8 December is still there (GONE or STILL THERE), and whether what the
/// fixes since promise holds (HOLDS or FAILS): a page that didn't load called
/// "No article here", the sign-out question over his account, "1 minutes",
/// "Ask ChatGPT to read again" cut in half, Settings saying twice what goes
/// to ChatGPT, a failed row naming its site twice, Try again with no sign of
/// trying, and the usage-limit card and notes in different words.
///
/// The last round's testers and skeptics also found, and these lines say
/// whether each is still there, with "(known)" where the team knows it: the
/// usage-limit card promising a read on opening again a piece that has notes
/// (he now opens it again to see), the plan card cut by the sheet's foot at
/// the usage limit, Manage usage twice there, the notes there no longer
/// saying his notes are in use, about 50 seconds for a page that never
/// answers, Safari's blank usage page, the failed link leading To read, and
/// Settings, signed out, saying twice that nothing goes before he signs in.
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
        // A new install reads in Spine's own theme, size and lens. The reset
        // empties the library and the sign-in but keeps the reading settings,
        // and ChapterThenLensJourney, which runs just before, leaves Night,
        // the text two sizes larger and its last lens behind.
        launchAsNewInstall(["-SpineTheme", "auto", "-SpineSize", "19", "-SpineLens", "skim"], standIn: .normal)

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
        note("The library says “\(librarySays())”")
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
        var openedAfter = watch(since: added, "after adding", trying: &toTry)
        note("After watching: \(glance())")
        var triedAgain = false

        // No essay yet: he gives Spine longer, and if it gives up, he takes
        // its offer to try again.
        if !lens("Supercut").exists {
            let gaveUp = failureHeading
            waitForEither(lens("Supercut"), gaveUp, timeout: 45)
            if lens("Supercut").exists { openedAfter = seconds(since: added) }
            shot("\(seconds(since: added)) s after adding")
            note("Still waiting \(seconds(since: added)) s after adding: \(glance()), the reader gave up: \(gaveUp.exists ? "“\(gaveUp.label)”" : "no")")
            if gaveUp.exists {
                XCTFail("Spine couldn't open the essay's address, \(seconds(since: added)) s after adding: “\(gaveUp.label)”")
                note("The reader says: \(app.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | "))")
                describeFailure("the essay, \(seconds(since: added)) s after adding")
                checkButtonsHaveNames("the reader with no article")
                tapButton("Try again")
                triedAgain = true
                let retried = Date()
                note("Tapped Try again")
                sleep(3)
                shot("3 s after trying again")
                waitForEither(lens("Supercut"), gaveUp, timeout: 60)
                if lens("Supercut").exists { openedAfter = seconds(since: added) }
                note("\(seconds(since: retried)) s after trying again: \(glance()), the reader gave up: \(gaveUp.exists ? "“\(gaveUp.label)”" : "no")")
                if lens("Supercut").exists {
                    watch(since: Date(), "after it opened", trying: &toTry)
                } else {
                    shot("\(seconds(since: retried)) s after trying again")
                }
            }
        }
        // In the last round's first run the runner's network stalled, and the
        // essay opened only after Try again.
        let opened = lens("Supercut").exists
        let when = opened ? "its lenses were there \(openedAfter.map { "\($0) s" } ?? "an unknown time") after adding" : "no essay \(seconds(since: added)) s after adding"
        note("CHECK the essay from paulgraham.com opens: \(when)\(triedAgain ? ", after Spine gave up once and he tried again" : ""): \(!opened ? "FAILS" : triedAgain ? "HOLDS only after Try again" : "HOLDS")")
        guard opened else {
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
        note("The library says “\(librarySays())”")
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
        checkReadAgainWhole("when the notes open on his essay")
        let usage = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Manage usage")).firstMatch
        note("Manage usage in the reading notes: \(usage.exists)")
        closeNotesIfOpen()
        shot("reading notes closed")
        closeArticle()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10), "Didn't get back to the library")
        shot("library after reading")
        note("The library says “\(librarySays())”")
    }

    @MainActor
    func testB_FindsManageUsageSignsOutAndInAgain() throws {
        // A little later, in the Spine he left open.
        resumeSpine()
        let settingsButton = app.buttons["Settings"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 20), "The library has no Settings")
        shot("library, a little later")
        note("The library says “\(librarySays())”")
        settingsButton.tap()

        // Where's his usage?
        XCTAssertTrue(app.staticTexts["Who reads"].waitForExistence(timeout: 15), "Settings didn't open")
        sleep(1)
        shot("Settings")
        print(app.debugDescription)
        checkSettingsSaysOnce("signed in")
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
            let tapped = Date()
            let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
            let inFront = safari.wait(for: .runningForeground, timeout: 15)
            note("Manage usage opened Safari: \(inFront)")
            sleep(4)
            shot("Manage usage")
            // Safari can take a while to show the page on a fresh phone.
            sleep(10)
            shot("Manage usage, 14 s later")
            // On CI the page never appeared in the last round (known). In
            // this round's first run ChatGPT's log-in page came about 25 s
            // after the tap: Safari on CI isn't signed in to ChatGPT.
            checkSafariPage(safari, tapped: tapped, inFront: inFront)
            // He gives it a little longer.
            pause(until: tapped.addingTimeInterval(35))
            shot("Manage usage, 35 s after the tap")
            checkSafariPage(safari, tapped: tapped, inFront: inFront)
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
        checkSettingsSaysOnce("signed out")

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
        checkSettingsSaysOnce("signed in again")
        // OpenAI's notice is once only.
        XCTAssertFalse(app.buttons["Got it"].waitForExistence(timeout: 4), "OpenAI's notice showed a second time")
        tapButton("Done")
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10), "Didn't get back to the library")
        shot("library at the end")
        note("The library says “\(librarySays())”")
        // He leaves Spine open: the evening's test picks it up.
    }

    /// That evening, on a train with a bad signal, he adds another essay. Its
    /// site never answers: the address is a server this test runs, which takes
    /// the connection and never replies, as a stalled site does. On 8 December
    /// Spine showed “Finding the article…” for about 50 seconds, then said
    /// “No article here”. It should say it couldn't open the page, with Try
    /// again first. He tries again while the site still says nothing, then
    /// once more when it turns him away at once, as with no signal at all:
    /// Try again should show “Finding the article…” for about 2 seconds, then
    /// the failure again.
    @MainActor
    func testC_AddsAnEssayWhosePageNeverLoads() throws {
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
        note("The library says “\(librarySays())”")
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
        note("CHECK how long a page that never loads takes: \(after) s of “Finding the article…” before Spine said anything: \(after >= 40 ? "STILL THERE (known, Luc's call: about 50 s)" : "GONE, under 40 s")")
        XCTAssertEqual(seen.heading, Self.couldntOpen, "A page that never loaded is called “\(seen.heading)”")
        XCTAssertTrue(seen.tryAgainFirst, "Try again isn't the first way out of a page that never loaded")
        checkButtonsHaveNames("the reader, the page that never loaded")

        // He tries again. The signal is no better: the site still says nothing.
        let slow = tryAgainAndWatch("with the site still silent", limit: 100, shotsEvery: 10)
        let slowSeen = describeFailure("the page that never loads, tried again")
        note("CHECK Try again on the page that never loads, the site still silent: “Finding the article…” last seen \(Self.format(slow.lastFinding)) s after the tap, then “\(slowSeen.heading)” at \(Self.format(slow.failedAgain)) s, with Try again first: \(slowSeen.tryAgainFirst): \(slow.failedAgain == nil ? "FAILS, Spine said nothing" : slowSeen.heading == Self.couldntOpen && slowSeen.tryAgainFirst ? "HOLDS, the same failure again" : "FAILS")")
        XCTAssertNotNil(slow.failedAgain, "Spine said nothing 100 s after Try again on a page that never answers")

        // Then the signal goes altogether: the site turns him away at once.
        silent.stop()
        note("The server that never answered has stopped: the site now turns Spine away at once")
        let fast = tryAgainAndWatch("with the site turning him away", limit: 30)
        let fastSeen = describeFailure("the page, tried again with the site turning him away")
        let aboutTwo = fast.lastFinding != nil && (fast.failedAgain.map { $0 >= 1 && $0 <= 5 } ?? false)
        let fastHolds = aboutTwo && fastSeen.heading == Self.couldntOpen
        note("CHECK Try again shows “Finding the article…” for about 2 s, then the failure again: “Finding the article…” last seen \(Self.format(fast.lastFinding)) s after the tap, then “\(fastSeen.heading)” at \(Self.format(fast.failedAgain)) s, with Try again first: \(fastSeen.tryAgainFirst): \(fastHolds ? "HOLDS" : fast.lastFinding == nil ? "FAILS, no sign of trying" : "FAILS")")
        XCTAssertNotNil(fast.lastFinding, "Try again showed no sign of trying on a page that fails at once")
        XCTAssertTrue(fastHolds, "Try again on a page that fails at once didn't show “Finding the article…” for about 2 s, then the failure")

        // What ChatGPT can do here, in the reading notes. On 8 December they
        // said there was no article here “yet”.
        tapButton("Reading notes")
        let why = app.staticTexts["Spine couldn’t open this page, so there’s nothing for ChatGPT to read."]
        let explained = why.waitForExistence(timeout: 10)
        sleep(1)
        shot("reading notes on the page that never loaded")
        let notesSay = app.staticTexts.allElementsBoundByIndex.map(\.label).filter { !$0.isEmpty }.prefix(4).joined(separator: " | ")
        note("CHECK the reading notes on the page that never loaded say Spine couldn't open it: they say “\(notesSay)”: \(explained ? "HOLDS" : "FAILS")")
        XCTAssertTrue(explained, "The reading notes on the page that never loaded don't say Spine couldn't open it")
        let behind = failureHeading
        note("CHECK the notes sheet at its first height is see-through (known, Luc's call): the page's heading “\(behind.exists ? behind.label : "none")” lies under the sheet at \(behind.exists ? "\(behind.frame)" : "nowhere"). Whether it shows through can't be measured here: see the screenshot “reading notes on the page that never loaded”")
        closeNotesIfOpen()

        // Back in the library, the row says what happened, and names the site once.
        closeArticle()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "127.0.0.1")).firstMatch
        if row.waitForExistence(timeout: 10) {
            sleep(1)
            shot("library, the page that never loaded")
            let blames = row.label.contains("find an article")
            note("CHECK the library row for the page that never loaded: “\(row.label)”: \(blames ? "STILL THERE, it blames the page" : "GONE")")
            XCTAssertFalse(blames, "The library row says the page that never loaded has no article")
            let times = row.label.components(separatedBy: "127.0.0.1").count - 1
            let alone = app.staticTexts.matching(NSPredicate(format: "label == %@", "127.0.0.1")).count
            note("CHECK the failed library row names the site once: VoiceOver hears “\(row.label)”, with the site \(times) time(s); texts on screen that say only the site: \(alone): \(times == 1 ? "HOLDS" : "FAILS")")
            XCTAssertEqual(times, 1, "The failed row names the site \(times) times: \(row.label)")
            // Where the failed link stands, and what the line under the
            // title counts. Luc chose to keep failed links under To read.
            let section = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@ OR label ==[c] %@", "To read", "Up next")).firstMatch
            let others = [Self.title, "Self-Reliance"].map { app.buttons.matching(NSPredicate(format: "label CONTAINS %@", $0)).firstMatch }.filter(\.exists)
            let leads = others.allSatisfy { $0.frame.minY > row.frame.minY }
            let place = others.map { "“\($0.label.prefix(30))…” at y \(Int($0.frame.minY))" }.joined(separator: ", ")
            let says = librarySays()
            // “2 pieces to read”: the failed link isn't counted when the number is the other rows'.
            let leftOut = Int(String(says.prefix { $0.isNumber })) == others.count
            note("CHECK where the failed link stands (known, Luc's call: under To read): the line under the title says “\(says)”; the section “\(section.exists ? section.label : "none")”; the failed row at y \(Int(row.frame.minY)), the other rows: \(place): \(leads ? "STILL THERE (known), the failed link leads the list" : "GONE, it doesn't lead the list")\(leftOut ? ", and the line counts only the \(others.count) other rows" : "")")
        } else {
            shot("library, no row for the page that never loaded")
            XCTFail("The page that never loaded isn't in the library")
        }
    }

    /// Later that week he has used his plan a lot. He opens the essay and
    /// asks ChatGPT to read it again, and ChatGPT turns the read away at a
    /// usage limit. Spine starts again to read through the stand-in that
    /// answers every read so (8766), with his library kept. The card above
    /// the lenses and the reading notes should say which limit, in the same
    /// words, and keep the notes he had. Then he opens the essay again, as
    /// the card tells him to.
    @MainActor
    func testD_ReachesAUsageLimitLaterThatWeek() throws {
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
        XCUIApplication().terminate()
        launch(["-SpineOnboarded", "YES"], standIn: .limit, reset: false)
        note("Started Spine again, reading through the stand-in at the usage limit (8766), with his library kept")
        let settingsButton = app.buttons["Settings"]
        guard settingsButton.waitForExistence(timeout: 20) else {
            shot("no library later that week")
            XCTFail("The library has no Settings")
            return
        }
        sleep(1)
        shot("library, later that week")
        note("The library says “\(librarySays())”")

        // Started again on CI, Spine may have lost his sign-in: he signs in again.
        settingsButton.tap()
        XCTAssertTrue(app.staticTexts["Who reads"].waitForExistence(timeout: 15), "Settings didn't open")
        sleep(1)
        if app.buttons["Sign out of ChatGPT"].exists {
            note("Still signed in after Spine started again")
        } else {
            note("Spine started again without his sign-in, as it does on CI, which builds without signing: he signs in again")
            shot("Settings, signed out after starting again")
            signInFromSettings()
            let gotIt = app.buttons["Got it"]
            if gotIt.waitForExistence(timeout: 4) {
                note("OpenAI's notice showed again")
                shot("OpenAI's notice again")
                gotIt.tap()
            }
        }
        sleep(1)
        shot("Settings, later that week")
        tapButton("Done")

        // He opens the essay, then the reading notes, and asks ChatGPT to read it again.
        let row = essayRow
        guard row.waitForExistence(timeout: 10) else {
            shot("library, no essay")
            XCTFail("The essay isn't in the library")
            return
        }
        row.tap()
        guard lens("Supercut").waitForExistence(timeout: 15) else {
            shot("the essay didn't open later that week")
            XCTFail("The essay didn't open later that week")
            return
        }
        sleep(2)
        shot("the essay, later that week")
        note("The essay, later that week: \(glance())")
        tapButton("Reading notes")
        XCTAssertTrue(app.staticTexts["Notes saved from before"].waitForExistence(timeout: 10), "The reading notes don't say the notes were saved from before")
        sleep(1)
        shot("reading notes, later that week")
        checkReadAgainWhole("later that week")
        let again = readAgain
        guard again.exists else {
            closeNotesIfOpen()
            closeArticle()
            return
        }
        again.tap()
        let asked = Date()
        note("Asked ChatGPT to read the essay again")

        // ChatGPT turns the read away.
        let reached = app.staticTexts["Usage limit reached"]
        guard reached.waitForExistence(timeout: 30) else {
            shot("no usage-limit card")
            note("No usage-limit card \(seconds(since: asked)) s after asking: \(glance())")
            XCTFail("Spine never said he had reached a usage limit")
            closeArticle()
            return
        }
        sleep(1)
        shot("usage-limit card")
        note("The usage-limit card, \(seconds(since: asked)) s after asking: \(glance())")
        let cardSays = limitWords()
        let manage = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Manage usage")).firstMatch
        let ok = exactButton("OK")
        note("The usage-limit card says: \(cardSays.map { "“\($0)”" }.joined(separator: " | ")). Manage usage at \(manage.exists ? "\(manage.frame)" : "nowhere"), OK at \(ok.exists ? "\(ok.frame)" : "nowhere")")
        XCTAssertTrue(manage.exists, "The usage-limit card has no Manage usage")
        XCTAssertTrue(ok.exists, "The usage-limit card has no OK")
        checkButtonsHaveNames("the usage-limit card")
        // The notes he had stay: the lenses keep their times.
        checkMinutes("at the usage limit")
        // What the card says to a piece that has notes, which the last round
        // found written for a piece with none.
        let promise = cardSays.contains { $0.contains("Open this piece again later and Spine will read it") }
        note("CHECK the usage-limit card, on a piece that has saved notes, promises to read it on opening it again: \(promise ? "STILL THERE (known), it says “Open this piece again later and Spine will read it”" : "GONE, it promises no read on opening")")
        let onlyRead = cardSays.contains { $0.contains("Read still works") }
        let lensTimes = ["Skim", "Supercut", "Outline"].map { "\($0) “\((lens($0).value as? String) ?? "missing")”" }
        let lensesWork = ["Skim", "Supercut", "Outline"].allSatisfy { (lens($0).value as? String)?.contains("minute") == true }
        note("CHECK the usage-limit card says only Read still works, while his saved notes keep Skim, Supercut and Outline: it says “Read still works”: \(onlyRead); \(lensTimes.joined(separator: ", ")): \(onlyRead && lensesWork ? "STILL THERE, the card leaves out the lenses that still work" : "GONE")")

        // He says OK, then looks in the reading notes.
        if ok.exists {
            ok.tap()
            sleep(1)
            shot("after OK on the usage-limit card")
        }
        tapButton("Reading notes")
        XCTAssertTrue(reached.waitForExistence(timeout: 10), "The reading notes don't say he reached a usage limit")
        sleep(1)
        shot("reading notes at the usage limit")
        let notesSay = limitWords()
        let named = cardSays.first?.contains("ChatGPT usage limit") == true
        let same = !cardSays.isEmpty && cardSays == notesSay
        note("CHECK the usage-limit card and the reading notes say which limit, in the same words: the card says \(cardSays.map { "“\($0)”" }.joined(separator: " | ")), the notes say \(notesSay.map { "“\($0)”" }.joined(separator: " | ")): \(same && named ? "HOLDS" : !same ? "FAILS, they differ" : "FAILS, neither says which limit")")
        XCTAssertEqual(cardSays, notesSay, "The usage-limit card and the reading notes say different things")
        XCTAssertTrue(named, "The usage-limit card doesn't say which limit")
        checkPlanCardWhole("at the usage limit")
        checkManageUsageOnce("at the usage limit")
        let savedNamed = app.staticTexts["Notes saved from before"].exists
        note("CHECK the reading notes at the usage limit still say his notes are in use: “Notes saved from before” shown: \(savedNamed), “Usage limit reached” in its place: \(reached.exists): \(savedNamed ? "GONE" : "STILL THERE, nothing in the notes says his saved notes still work")")
        closeNotesIfOpen()
        closeArticle()
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10), "Didn't get back to the library")
        shot("library at the end of the week")
        note("The library says “\(librarySays())”")

        // A little later he opens the essay again, as the card told him to.
        // The stand-in still answers every read with the limit, so a read
        // would bring the card back; no read leaves the notes saved from before.
        let rowAgain = essayRow
        guard rowAgain.waitForExistence(timeout: 10) else {
            shot("library, no essay to open again")
            XCTFail("The essay isn't in the library after the usage limit")
            return
        }
        rowAgain.tap()
        let reopened = Date()
        note("Opening the essay again after the usage-limit card")
        XCTAssertTrue(lens("Supercut").waitForExistence(timeout: 15), "The essay didn't open again after the usage limit")
        let tried = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["Usage limit reached"] + Self.readingLines)).firstMatch
        let cardBack = tried.waitForExistence(timeout: 8)
        shot("the essay opened again after the usage limit")
        note("The essay opened again after the usage limit, \(seconds(since: reopened)) s after tapping: \(glance())")
        checkMinutes("on opening it again after the usage limit")
        tapButton("Reading notes")
        let headings = ["Notes saved from before", "Notes ready", "Usage limit reached", "ChatGPT is reading", "Writing bridges", "ChatGPT couldn’t read this"]
        let heading = app.staticTexts.matching(NSPredicate(format: "label IN %@", headings)).firstMatch
        _ = heading.waitForExistence(timeout: 10)
        sleep(1)
        shot("reading notes on opening the essay again after the usage limit")
        let says = heading.exists ? heading.label : "none of the usual headings"
        let read = cardBack || ["Usage limit reached", "ChatGPT is reading", "Writing bridges"].contains(says)
        note("CHECK opening the essay again after the usage-limit card reads it, as the card promised: a read or the limit card within 8 s: \(cardBack); the reading notes say “\(says)”: \(read ? "HOLDS, Spine asked ChatGPT again" : says == "Notes saved from before" ? "FAILS (known), Spine showed the notes saved from before and asked ChatGPT nothing" : "CAN'T TELL")")
        closeNotesIfOpen()
        closeArticle()
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10), "Didn't get back to the library")
        shot("library after opening the essay again")
    }

    // MARK: Helpers

    /// The reading notes' offer to read the piece again.
    @MainActor
    var readAgain: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Ask ChatGPT to read")).firstMatch
    }

    /// The reading notes show their offer to read again whole at their first
    /// height. On 8 December (recheck run 1, A3BCFA79) the sheet's foot cut
    /// “Ask ChatGPT to read again” in half.
    @MainActor
    func checkReadAgainWhole(_ moment: String) {
        let again = readAgain
        guard again.waitForExistence(timeout: 5) else {
            note("CHECK the reading notes show “Ask ChatGPT to read again” whole at their first height, \(moment): they don't offer it at all: FAILS")
            XCTFail("The reading notes don't offer to read again, \(moment)")
            return
        }
        // The sheet floats 8 points above the foot of the screen.
        let foot = app.windows.firstMatch.frame.maxY - 8
        let frame = again.frame
        let whole = frame.minY >= 0 && frame.maxY <= foot
        note("CHECK the reading notes show “\(again.label)” whole at their first height, \(moment): the button at \(frame), the sheet's foot at \(foot), hittable: \(again.isHittable): \(whole ? "HOLDS" : "FAILS, the sheet's foot cuts it")")
        XCTAssertTrue(whole, "“\(again.label)” runs past the sheet's foot, \(moment): \(frame), foot \(foot)")
    }

    /// What Settings says goes to ChatGPT. On 8 December (recheck run 1,
    /// FA7F30CB) it said it under Who reads and again under Reading. It
    /// should say it once: signed in under Reading, signed out above
    /// Continue with ChatGPT.
    @MainActor
    func checkSettingsSaysOnce(_ moment: String) {
        let signedIn = app.buttons["Sign out of ChatGPT"].exists
        let lines = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@ OR label CONTAINS[c] %@", "sends", "goes to ChatGPT", "Keychain"))
            .allElementsBoundByIndex.map(\.label)
        let sends = lines.filter { $0.localizedCaseInsensitiveContains("sends") }
        var holds = sends.count == 1
        var place = ""
        if !signedIn, let line = sends.first {
            let text = app.staticTexts[line]
            let button = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Continue with ChatGPT")).firstMatch
            let above = text.exists && button.exists && text.frame.maxY <= button.frame.minY
            holds = holds && above
            place = ", above Continue with ChatGPT: \(above)"
        }
        note("CHECK Settings, \(moment), says once what goes to ChatGPT: \(sends.count) line(s) say what Spine sends\(place). Its lines about ChatGPT: \(lines.map { "“\($0)”" }.joined(separator: " | ")): \(holds ? "HOLDS" : "FAILS")")
        XCTAssertEqual(sends.count, 1, "Settings, \(moment), says what goes to ChatGPT \(sends.count) times: \(sends)")
        // The last round's skeptic: signed out, the condition came twice in
        // other words, “Once you sign in…” and “Nothing goes… until you sign in.”
        if !signedIn {
            let until = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@", "once you sign in", "until you sign in"))
                .allElementsBoundByIndex.map(\.label)
            note("CHECK Settings, \(moment), says once that nothing goes to ChatGPT before he signs in: \(until.count) line(s): \(until.map { "“\($0)”" }.joined(separator: " | ")): \(until.count == 1 ? "HOLDS" : until.count > 1 ? "STILL THERE, said \(until.count) times" : "CAN'T TELL, no such line")")
        }
    }

    /// The line under the library's title, from the header VoiceOver reads
    /// as “Spine, 2 pieces to read”.
    @MainActor
    func librarySays() -> String {
        let header = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Spine, ")).firstMatch
        return header.exists ? String(header.label.dropFirst("Spine, ".count)) : "no line under the title"
    }

    /// The reading notes open with the plan card whole. At the usage limit
    /// in the last round (487A62E3) the sheet's foot cut its Model row in
    /// half, at the notes' first height (known).
    @MainActor
    func checkPlanCardWhole(_ moment: String) {
        // The sheet floats 8 points above the foot of the screen.
        let foot = app.windows.firstMatch.frame.maxY - 8
        let model = app.staticTexts["Model"]
        let using = app.staticTexts["Using ChatGPT plan"]
        let last = model.exists ? model : using
        guard last.exists else {
            note("CHECK the reading notes open with the plan card whole, \(moment): no plan card: CAN'T TELL")
            return
        }
        // The card has 16 points of room under its last row.
        let bottom = last.frame.maxY + 16
        let whole = bottom <= foot
        note("CHECK the reading notes open with the plan card whole, \(moment): its last row “\(last.label)” at \(last.frame), the card ends at \(bottom), the sheet's foot at \(foot): \(whole ? "HOLDS" : last.frame.minY < foot ? "STILL THERE (known), the sheet's foot cuts the card" : "STILL THERE (known), the card is below the sheet's foot")")
    }

    /// The reading notes offer Manage usage once. At the usage limit in the
    /// last round there were two on screen: the big button under the message
    /// and the plan card's link (the skeptic's find).
    @MainActor
    func checkManageUsageOnce(_ moment: String) {
        let foot = app.windows.firstMatch.frame.maxY - 8
        let all = app.buttons.matching(NSPredicate(format: "label == %@", "Manage usage")).allElementsBoundByIndex
            + app.links.matching(NSPredicate(format: "label == %@", "Manage usage")).allElementsBoundByIndex
        let seen = all.filter { $0.exists && $0.frame.minY >= 0 && $0.frame.minY < foot }
        note("CHECK the reading notes offer Manage usage once, \(moment): \(seen.count) on screen, at \(seen.map { "\($0.frame)" }.joined(separator: " and ")): \(seen.count <= 1 ? "HOLDS" : "STILL THERE, offered \(seen.count) times")")
    }

    /// What Safari shows after Manage usage: its address, whether Safari says
    /// the page has loaded, and the first words on the page. Queries, not one
    /// snapshot: in the first run a snapshot of Safari came back without its
    /// address bar or page.
    @MainActor
    func checkSafariPage(_ safari: XCUIApplication, tapped: Date, inFront: Bool) {
        let field = safari.textFields["TabBarItemTitle"]
        let address = field.exists ? ((field.value as? String) ?? field.label).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{200E}"))) : "nowhere"
        let document = safari.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH %@", "TabDocument?")).firstMatch
        let loaded = document.exists ? (document.identifier.contains("IsPageLoaded=true") ? "yes" : "no") : "can't tell"
        let texts = safari.webViews.firstMatch.staticTexts
        let count = texts.count
        let words = (0..<min(count, 5)).map { texts.element(boundBy: $0).label }.filter { !$0.isEmpty }
        let after = seconds(since: tapped)
        let appeared = !words.isEmpty
        let login = words.contains { $0.localizedCaseInsensitiveContains("log in") }
        note("CHECK Manage usage shows ChatGPT's page in Safari, \(after) s after the tap: Safari in front: \(inFront), at “\(address)”, Safari says the page has loaded: \(loaded), \(count) text(s) on the page\(words.isEmpty ? "" : ": " + words.map { "“\($0)”" }.joined(separator: " | ")): \(appeared ? "HOLDS, \(login ? "ChatGPT's log-in page" : "a page") appeared" : "STILL THERE (known), the page is blank")")
    }

    /// What Spine says about the usage limit, beyond the heading, each once.
    @MainActor
    func limitWords() -> [String] {
        var words: [String] = []
        for label in app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "usage limit")).allElementsBoundByIndex.map(\.label)
        where label != "Usage limit reached" && !words.contains(label) {
            words.append(label)
        }
        return words
    }

    /// What the reader did after Try again: when “Finding the article…” was
    /// last seen, and when it had given up again, in seconds after the tap.
    struct Retry {
        var lastFinding: Double?
        var failedAgain: Double?
    }

    /// Taps Try again on a page the reader gave up on and watches, a look
    /// about every quarter second, until the reader gives up again or `limit`
    /// seconds pass. A screenshot at once, then every `shotsEvery` seconds,
    /// and once it gives up again.
    @MainActor
    func tryAgainAndWatch(_ moment: String, limit: TimeInterval, shotsEvery: TimeInterval? = nil) -> Retry {
        var retry = Retry()
        let button = exactButton("Try again")
        guard button.waitForExistence(timeout: 5) else {
            shot("no Try again \(moment)")
            XCTFail("No Try again \(moment)")
            return retry
        }
        let finding = app.staticTexts["Finding the article…"]
        let gaveUp = failureHeading
        let start = Date()
        button.tap()
        let tapped = Date().timeIntervalSince(start)
        func now() -> Double { Date().timeIntervalSince(start) }
        if finding.exists { retry.lastFinding = now() }
        shot("Try again \(moment), at once")
        note("Tapped Try again \(moment), the tap took \(Self.format(tapped)) s: \(glance())")
        var nextShot = shotsEvery ?? .infinity
        while now() < limit {
            if finding.exists {
                retry.lastFinding = now()
            } else if gaveUp.exists, retry.lastFinding != nil || now() > 3 {
                retry.failedAgain = now()
                break
            }
            if now() >= nextShot {
                shot("\(Int(now())) s after Try again \(moment)")
                note("\(Int(now())) s after Try again \(moment): \(glance())")
                nextShot += shotsEvery ?? .infinity
            }
            usleep(150_000)
        }
        sleep(1)
        shot("after Try again \(moment)")
        note("After Try again \(moment): “Finding the article…” last seen \(Self.format(retry.lastFinding)) s after the tap, the reader gave up again at \(Self.format(retry.failedAgain)) s: \(glance())")
        return retry
    }

    static func format(_ seconds: Double?) -> String {
        seconds.map { String(format: "%.1f", $0) } ?? "never"
    }

    /// The essay's row in the library, by its title or its site: a row that
    /// couldn't find its article has no title.
    @MainActor
    var essayRow: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@ OR label BEGINSWITH %@", Self.title, Self.site)).firstMatch
    }

    /// A look every 3 seconds for about 20 seconds, trying each lens still to
    /// try as soon as the lenses are there. Returns how many seconds after
    /// `start` the lenses were first seen, if they were.
    @MainActor
    @discardableResult
    func watch(since start: Date, _ moment: String, trying toTry: inout [String]) -> Int? {
        var lensesSeen: Int?
        for tick in 0..<8 {
            pause(until: start.addingTimeInterval(Double(tick * 3)))
            shot("\(seconds(since: start)) s \(moment)")
            if lensesSeen == nil, lens("Supercut").exists { lensesSeen = seconds(since: start) }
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
        return lensesSeen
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
        shot("lens times \(moment)")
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
        let verdict = !plural.isEmpty ? "FAILS, “1 minutes” is STILL THERE in \(plural.joined(separator: ", "))"
            : single.isEmpty ? "CAN'T TELL, no lens at 1 minute"
            : "HOLDS, \(single.joined(separator: ", ")) says “1 minute”: “1 minutes” is GONE"
        note("CHECK lens times say “1 minute”, \(moment): \(said.joined(separator: ", ")): \(verdict)")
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
    private var stopped = false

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

    /// Closes the socket, once: after that, Spine is turned away at once.
    /// Closing it twice could close a descriptor the system has reused.
    func stop() {
        guard !stopped else { return }
        stopped = true
        close(descriptor)
    }
}
