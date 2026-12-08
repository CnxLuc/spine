import XCTest

/// Cleo, for whom everything goes slightly wrong. She needs Spine to tell her
/// clearly what happened and what to do. Each case starts from a fresh install:
///
///   a. her ChatGPT plan has reached its usage limit (stand-in 8766)
///   b. her sign-ins run out after 20 seconds and have to renew (8767)
///   c. her plan can't be used in other apps, as ChatGPT Free can't (8768)
///   d. she puts things in Add that aren't articles, one after another
///
/// Each problem the first test swarm found on 8 December gets a line in the
/// log, "TROUBLE CHECK <number>", saying GONE, STILL THERE or CANNOT TELL.
/// The numbers are the swarm's: 0 a page Spine can't reach, 1 the plan card,
/// 2 "Using ChatGPT plan", 3 the usage limit's words, 4 "hello" in Add,
/// 5 Try again first, 6 the count of pieces, 7 YouTube, 8 the notes on a
/// page with no article.
final class TroubleJourney: Journey {
    /// Essays long enough for ChatGPT to read: Spine skips pieces under 500 words.
    private static let essay = "https://paulgraham.com/hwh.html"
    private static let secondEssay = "https://paulgraham.com/useful.html"

    /// The case the screenshots belong to: a, b, c or d.
    private var scene = ""
    /// What Spine found for each link added in case d, in order.
    private var outcomes: [String] = []

    // MARK: a. Usage limit

    /// The reader should say the limit is reached, with Manage usage first.
    @MainActor
    func testA_UsageLimit() throws {
        scene = "a"
        launchAsNewInstall(standIn: .limit)
        guard signInDuringOnboarding() else { return }
        addLink(Self.essay, name: "an essay")
        let outcome = waitForReadTryingAgain("the essay")
        look("the reader once ChatGPT has tried (\(outcome))")
        printChrome("usage limit, after the read")
        print("TROUBLE a the first read ended at \(Self.clock()) UTC")
        guard outcome == "limit" else {
            XCTFail("Expected the usage limit card, saw \(outcome)")
            return
        }
        // The card's words, to set beside the notes'.
        let card = words().first { $0.contains("usage limit") } ?? ""
        let manage = labelled("Manage usage")
        let ok = app.buttons["OK"]
        XCTAssertTrue(manage.exists, "The usage limit card has no Manage usage")
        XCTAssertTrue(ok.exists, "The usage limit card has no OK")
        if manage.exists, ok.exists {
            print("TROUBLE Manage usage at \(manage.frame), OK at \(ok.frame)")
            XCTAssertLessThan(manage.frame.minX, ok.frame.minX, "Manage usage isn't the first action on the card")
        }

        // The reading notes, where the README says to manage usage.
        let notes = openReadingNotes("the reading notes at the limit")
        let notesSay = notes.first { $0.contains("usage limit") } ?? ""
        check(3, "the usage limit says when Spine reads, in the notes' words",
              gone: card.contains("Open this piece again") && card == notesSay,
              "The card says “\(card)”. The reading notes say “\(notesSay)”.")

        // The card's first action.
        if manage.exists {
            manage.tap()
            sleep(6)
            look("Manage usage opens")
            app.activate()
            sleep(2)
            look("back in Spine")
        }

        // She says OK, then tries Skim, which needs ChatGPT's notes.
        if ok.waitForExistence(timeout: 5) {
            ok.tap()
            sleep(1)
            look("after OK")
        }
        let skim = app.buttons["Skim"]
        if skim.exists {
            skim.tap()
            sleep(2)
            look("she taps Skim")
            printChrome("Skim after the limit")
            closeSheet()
        }
        goBack()
        look("the library after the limit")

        // The card said Spine can read this later: she opens the essay again.
        tapButton("How to Work Hard")
        print("TROUBLE a she opens the essay again at \(Self.clock()) UTC. stand-in-8766.log should show a second read then")
        let again = waitForRead()
        look("the essay opened again (\(again))")
        printChrome("usage limit, the essay opened again")
    }

    // MARK: b. Sign-ins that run out

    /// Renewing a sign-in that has run out should be invisible.
    @MainActor
    func testB_ShortSignIns() throws {
        scene = "b"
        launchAsNewInstall(standIn: .shortLived)
        guard signInDuringOnboarding() else { return }
        addLink(Self.essay, name: "a first essay")
        let first = waitForReadTryingAgain("the first essay")
        let firstEnded = Date()
        look("the first essay, read (\(first))")
        printChrome("short sign-ins, first read")
        XCTAssertTrue(["read", "ready"].contains(first), "The first read ended with \(first)")
        goBack()
        look("the library after the first essay")

        // Half a minute after the first read, its sign-in has run out.
        let rest = 30 - Date().timeIntervalSince(firstEnded)
        if rest > 0 { sleep(UInt32(rest.rounded(.up))) }
        print("TROUBLE adding the second essay \(Int(Date().timeIntervalSince(firstEnded))) s after the first read ended")
        addLink(Self.secondEssay, name: "a second essay, half a minute later")
        var second = waitForRead()
        look("the second essay, read (\(second))")
        printChrome("short sign-ins, second read")

        // If Spine says there's no article, she does what it offers: Try again.
        if second == "no article" || second == "couldn't open" {
            print("TROUBLE b the second essay didn't open: \(failureScreen().summary)")
            tapButton("Try again")
            let notice = app.staticTexts[second == "no article" ? "No article here" : "Couldn’t open this page"]
            var waited = 0
            while notice.exists, waited < 5 { sleep(1); waited += 1 }
            look("trying the second essay again")
            second = waitForRead(timeout: 120)
            look("the second essay after trying again (\(second))")
            printChrome("short sign-ins, second essay after trying again")
        }
        XCTAssertTrue(["read", "ready"].contains(second), "The second read ended with \(second)")
        goBack()
        look("the library after both essays")
        tapButton("Settings")
        sleep(2)
        look("Settings after both reads")
        printChrome("Settings after both reads")
    }

    // MARK: c. A plan that can't be used in other apps

    /// The message should say Spine needs ChatGPT Plus or Pro.
    @MainActor
    func testC_PlanThatCantBeUsed() throws {
        scene = "c"
        launchAsNewInstall(standIn: .ineligible)
        guard signInDuringOnboarding() else { return }
        addLink(Self.essay, name: "an essay")
        let outcome = waitForReadTryingAgain("the essay")
        let refused = Self.clock()
        look("the reader once ChatGPT has tried (\(outcome))")
        let texts = chrome().filter { $0.type == .staticText }.map(\.label)
        let message = texts.filter { $0.hasPrefix("Spine needs ChatGPT Plus or Pro") || $0.contains("apps like Spine") }.joined(separator: " ")
        print("TROUBLE the plan message: “\(message)”")
        XCTAssertEqual(outcome, "plan", "Expected the message about her plan")
        XCTAssertTrue(message.contains("Plus") && message.contains("Pro"), "The message doesn't name Plus and Pro: \(message)")
        printChrome("ineligible plan, after the read")
        let nextStep = message.contains("sign in with Plus or Pro") || message.contains("Settings")

        let notes = openReadingNotes("the reading notes with a plan that can't be used")

        // She puts the message away.
        let ok = app.buttons["OK"]
        let hadOK = ok.exists
        XCTAssertTrue(ok.exists, "The plan message has no OK")
        if ok.exists {
            ok.tap()
            sleep(1)
            look("after OK")
            printChrome("ineligible plan, after OK")
        }
        let goneAfterOK = !planCardShows()

        // Can she put the message away? She reads on, then comes back up.
        var goneAtTop: Bool?
        let page = app.webViews.firstMatch
        if page.exists {
            page.swipeUp()
            sleep(1)
            look("reading on")
            backToTop(page)
            sleep(1)
            look("back at the top")
            printChrome("ineligible plan, back at the top")
            let inReader = chrome().contains { $0.label == "Reading notes" }
            goneAtTop = inReader ? !planCardShows() : nil
            if !inReader { print("TROUBLE c the swipes left the reader, so the top of the essay wasn't seen") }
        }

        // What Settings says about her plan, then the essay once more.
        goBack()
        tapButton("Settings")
        sleep(2)
        look("Settings with a plan that can't be used")
        printChrome("Settings with a plan that can't be used")
        let settings = words()
        let settingsUsing = settings.contains("Using ChatGPT plan")
        let settingsSay = settings.filter { $0.hasPrefix("Spine needs ChatGPT Plus or Pro") || $0.contains("can’t be used") }.joined(separator: " ")
        let notesUsing = notes.contains("Using ChatGPT plan")
        check(2, "Settings and the notes say the plan can’t be used",
              gone: !settingsUsing && !notesUsing && !settingsSay.isEmpty,
              "Settings \(settingsUsing ? "shows" : "doesn’t show") “Using ChatGPT plan” and says “\(settingsSay)”. The reading notes \(notesUsing ? "show" : "don’t show") “Using ChatGPT plan” and say “\(notes.prefix(2).joined(separator: " / "))”.")
        tapButton("Done")
        sleep(1)
        tapButton("How to Work Hard")
        let reopened = Self.clock()
        let again = waitForRead()
        look("the essay opened again (\(again))")
        printChrome("ineligible plan, the essay opened again")
        let cardAgain = planCardShows()
        let quiet = words().filter { $0.hasPrefix("Spine needs ChatGPT Plus or Pro") }.joined(separator: " ")

        check(1, "the plan card has a next step and can be put away",
              gone: nextStep && hadOK && goneAfterOK && goneAtTop != false && !cardAgain,
              "Next step in the card: \(nextStep ? "yes" : "no"). OK: \(hadOK ? "yes" : "no"). The card after OK: \(goneAfterOK ? "gone" : "still there"). Back at the top: \(goneAtTop.map { $0 ? "gone" : "back" } ?? "not seen"). Opening the essay again: \(cardAgain ? "the card again" : "no card, a quiet line “\(quiet)”").")
        print("TROUBLE CHECK 1 asks OpenAI again? ChatGPT refused the plan at about \(refused) UTC and she opened the essay again at \(reopened) UTC. stand-in-8768.log should show one responses line, before \(refused), and none after.")
    }

    // MARK: d. Things in Add that aren't articles

    @MainActor
    func testD_ThingsThatArentArticles() throws {
        scene = "d"
        outcomes = []
        launchAsNewInstall(["-SpineOnboarded", "YES"])
        XCTAssertTrue(app.buttons["Add a link"].waitForExistence(timeout: 20), "The library has no Add a link button")
        look("the library")
        checkButtonsHaveNames("the library")

        // A word, not a link: she taps Add, then Go on the keyboard.
        openAddSheet()
        type("hello")
        let add = addButton()
        let enabled = add.isEnabled
        print("TROUBLE Add is \(enabled ? "enabled" : "disabled") with hello")
        look("Add with hello")
        add.tap()
        sleep(1)
        look("after Add with hello")
        let afterAdd = notALinkHint()
        let field = app.textFields.firstMatch
        field.tap()
        field.typeText("\n")
        sleep(1)
        look("after Add and Go with hello")
        printChrome("Add with hello")
        let afterGo = notALinkHint()
        check(4, "“hello” in Add gets an explanation",
              gone: afterAdd != nil && afterGo != nil,
              "Add is \(enabled ? "enabled" : "disabled"). After Add: \(afterAdd.map { "“\($0)”" } ?? "no message"). After Go: \(afterGo.map { "“\($0)”" } ?? "no message").")

        // A site's name, without https.
        let clear = app.buttons["Clear"]
        if clear.exists { clear.tap() }
        type("example.com")
        look("Add with example.com")
        addButton().tap()
        outcome(of: "example.com")

        // paulgraham.com sends a missing page to its home page: a page with
        // no article. She looks at the reading notes there too.
        quickAdd("https://paulgraham.com/this-page-does-not-exist.html")
        let missing = outcome(of: "a page that isn't there", leave: false)
        let missingScreen = failureScreen()
        check(5, "a page with no article says so, with Open in Safari first",
              gone: missing == "timeout" ? nil : missingScreen.title == "No article here" && missingScreen.first == "Open in Safari",
              "Spine found: \(missing). The screen: \(missingScreen.summary).")
        let missingNotes = openReadingNotes("the reading notes on a page with no article")
        checkNotes(missingNotes, on: "a page with no article")
        goBack()

        // The PDF: she takes the screen's own advice and opens it in Safari.
        quickAdd("https://arxiv.org/pdf/1706.03762")
        let pdf = outcome(of: "a PDF", leave: false)
        let pdfScreen = failureScreen()
        check(5, "a PDF offers Open in Safari first",
              gone: pdf == "timeout" ? nil : pdfScreen.first == "Open in Safari",
              "Spine found: \(pdf). The screen: \(pdfScreen.summary).")
        tapButton("Open in Safari")
        sleep(5)
        look("the PDF in Safari")
        closeSafari()
        look("back from Safari")
        goBack()

        quickAdd("https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        let video = outcome(of: "a YouTube video", leave: false)
        let readLens = chrome().first { $0.type == .button && $0.label == "Read" }?.value ?? ""
        check(7, "a YouTube link isn't taken for an article",
              gone: video == "timeout" ? nil : video != "opened",
              video == "opened" ? "Spine opened the video as an article. Read = \(readLens)." : "Spine found: \(video). The screen: \(failureScreen().summary).")
        goBack()

        // Nothing answers there: she tries again, then looks at the notes.
        quickAdd("http://127.0.0.1:9/nothing")
        let nothing = outcome(of: "an address that never answers", leave: false)
        let before = failureScreen()
        tapButton("Try again")
        sleep(1)
        look("trying again")
        let retried = waitForArticle()
        sleep(1)
        look("after trying again (\(retried))")
        let after = failureScreen()
        func unreachable(_ screen: FailureScreen) -> Bool {
            screen.title == "Couldn’t open this page" && screen.first == "Try again" && screen.message.contains("connection")
        }
        check(0, "a page Spine can’t reach says so, with Try again first",
              gone: nothing == "timeout" ? nil : unreachable(before) && (retried == "timeout" || unreachable(after)),
              "Spine found: \(nothing). The screen: \(before.summary). After Try again (\(retried)): \(after.summary).")
        let notes = openReadingNotes("the reading notes with no article")
        checkNotes(notes, on: "a page Spine couldn’t reach")
        goBack()

        look("the library after everything she tried")
        printChrome("the library after everything she tried")
        let line = libraryLine()
        let count = line.hasPrefix("Nothing") ? 0 : Int(line.prefix { $0.isNumber })
        let opened = outcomes.filter { $0 == "opened" }.count
        let failed = outcomes.filter { $0 == "no article" || $0 == "couldn't open" }.count
        // A new install adds the sample essay, which she can read too.
        let readable = opened + 1
        check(6, "failed links don’t count as pieces to read",
              gone: outcomes.contains("timeout") ? nil : count.map { $0 <= readable },
              "The library says “\(line)”. Of the \(outcomes.count) links she added, Spine opened \(opened) and couldn’t open \(failed). With the sample essay, \(readable) can be read.")
        app.swipeUp()
        sleep(1)
        look("the rest of the library")
    }

    // MARK: Steps

    /// A screenshot named for the case it belongs to.
    @MainActor
    private func look(_ name: String) {
        shot("\(scene) - \(name)")
    }

    /// The first-run screens, signing in to ChatGPT on the way.
    @MainActor
    private func signInDuringOnboarding() -> Bool {
        let next = app.buttons["Continue"]
        guard next.waitForExistence(timeout: 30) else {
            return gaveUp("The first-run screens didn't show")
        }
        look("first screen")
        next.tap()
        let signIn = app.buttons["Continue with ChatGPT"]
        guard signIn.waitForExistence(timeout: 10) else {
            return gaveUp("No Continue with ChatGPT on the second screen")
        }
        look("ChatGPT screen")
        signIn.tap()
        allowSignInSheet(timeout: 15)
        // In case iOS asks inside the app rather than from SpringBoard.
        let inApp = app.alerts.buttons["Continue"]
        if inApp.exists {
            look("iOS asks to sign in, inside Spine")
            inApp.tap()
        }
        sleep(1)
        look("signing in")
        let gotIt = app.buttons["Got it"]
        guard gotIt.waitForExistence(timeout: 60) else {
            if app.alerts.firstMatch.exists {
                look("an alert instead of the plan notice")
                print("TROUBLE alert when signing in:\n\(app.alerts.firstMatch.debugDescription)")
            }
            print("TROUBLE SpringBoard when signing in stalled:\n\(springboard.debugDescription)")
            return gaveUp("Signing in didn't end with the plan notice")
        }
        look("plan notice")
        gotIt.tap()
        let start = app.buttons["Start reading"]
        guard start.waitForExistence(timeout: 10) else {
            return gaveUp("No Start reading after signing in")
        }
        look("last first-run screen")
        start.tap()
        guard app.buttons["Add a link"].waitForExistence(timeout: 15) else {
            return gaveUp("The library didn't show after the first-run screens")
        }
        sleep(1)
        look("library, signed in")
        return true
    }

    @MainActor
    private func gaveUp(_ why: String) -> Bool {
        look("stuck - \(why)")
        printChrome(why)
        XCTFail(why)
        return false
    }

    @MainActor
    private func openAddSheet() {
        let plus = app.buttons["Add a link"]
        XCTAssertTrue(plus.waitForExistence(timeout: 10), "No Add a link button")
        plus.tap()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 15), "The Add sheet has no field")
        sleep(1)
        // A fresh simulator's keyboard shows its slide-to-type tip first.
        let tip = app.buttons["Continue"]
        if tip.exists { tip.tap() }
    }

    @MainActor
    private func type(_ text: String) {
        let field = app.textFields.firstMatch
        field.tap()
        field.typeText(text)
    }

    @MainActor
    private func addButton() -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", "Add")).firstMatch
    }

    /// Adds a link the way a person does: the + button, the link, then Add.
    @MainActor
    private func addLink(_ link: String, name: String) {
        openAddSheet()
        type(link)
        look("adding \(name)")
        addButton().tap()
    }

    /// Puts a link in Add and adds it, without stopping to look.
    @MainActor
    private func quickAdd(_ link: String) {
        openAddSheet()
        type(link)
        addButton().tap()
    }

    /// What the reader shows once Spine has looked for the article.
    @MainActor
    @discardableResult
    private func outcome(of name: String, leave: Bool = true) -> String {
        let found = waitForArticle()
        outcomes.append(found)
        sleep(1)
        look("\(name) - \(found)")
        printChrome(name)
        if leave { goBack() }
        return found
    }

    /// Closes the Safari sheet Spine opened over the reader.
    @MainActor
    private func closeSafari() {
        for label in ["Close", "Done"] {
            let button = app.buttons[label]
            if button.waitForExistence(timeout: 3) {
                button.tap()
                sleep(2)
                return
            }
        }
        print("TROUBLE no way out of Safari found:\n\(app.debugDescription)")
        app.swipeDown()
        sleep(2)
    }

    @MainActor
    private func goBack() {
        let back = app.navigationBars.buttons["BackButton"]
        if back.waitForExistence(timeout: 5) {
            back.tap()
        } else if app.buttons["Back"].exists {
            app.buttons["Back"].tap()
        } else if app.buttons["Add a link"].exists {
            // A swipe already took her back to the library.
            printChrome("already in the library")
        } else {
            printChrome("no back button")
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        XCTAssertTrue(app.buttons["Add a link"].waitForExistence(timeout: 10), "Back didn't reach the library")
        sleep(1)
    }

    /// Opens the reading notes, looks, and puts them away. Returns the words
    /// on the sheet, its title first.
    @MainActor
    @discardableResult
    private func openReadingNotes(_ name: String) -> [String] {
        let notes = app.buttons["Reading notes"]
        guard notes.waitForExistence(timeout: 5) else {
            printChrome("no Reading notes button")
            return []
        }
        notes.tap()
        sleep(2)
        look(name)
        let seen = words()
        printChrome(name)
        closeSheet()
        return seen
    }

    /// A tap on the dimmed page above a sheet puts it away; a swipe down if not.
    @MainActor
    private func closeSheet() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        sleep(1)
        let ideas = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Reading ideas")).firstMatch
        if ideas.exists {
            print("TROUBLE the sheet stayed after a tap above it; swiping it down")
            ideas.swipeDown()
            sleep(1)
        }
    }

    @MainActor
    private func labelled(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// Scrolls back up until the title shows, one swipe at a time. A swipe
    /// down at the very top can close the reader, as its zoom transition lets
    /// a person do: two earlier runs ended up in the library that way. The
    /// bars hide only below the top, and the time left shows only past the
    /// title, so she swipes while either says she's below it.
    @MainActor
    private func backToTop(_ page: XCUIElement) {
        var swipes = 0
        while swipes < 4 {
            let seen = chrome()
            let barsShow = seen.contains { $0.identifier == "BackButton" }
            let pastTitle = seen.contains { $0.type == .button && ($0.label.hasSuffix("left. Contents") || $0.label == "Finished. Contents") }
            if barsShow && !pastTitle { break }
            page.swipeDown()
            sleep(1)
            swipes += 1
        }
        print("TROUBLE \(scene) back at the title after \(swipes) swipes down")
    }

    // MARK: Checks

    /// One plain line in the log for a problem the first swarm found.
    private func check(_ number: Int, _ problem: String, gone: Bool?, _ detail: String) {
        let verdict = gone.map { $0 ? "GONE" : "STILL THERE" } ?? "CANNOT TELL"
        print("TROUBLE CHECK \(number) \(problem): \(verdict). \(detail)")
    }

    /// The reading notes on a page Spine has no article for shouldn't say
    /// ChatGPT hasn't read it yet.
    private func checkNotes(_ notes: [String], on page: String) {
        let hasntRead = notes.contains { $0.contains("hasn’t read") }
        let noArticle = notes.contains { $0.localizedCaseInsensitiveContains("no article") }
        check(8, "the reading notes on \(page)",
              gone: notes.isEmpty ? nil : !hasntRead && noArticle,
              "The notes say “\(notes.prefix(2).joined(separator: " / "))”.")
    }

    /// Whether the plan card is up: its advice or its OK.
    @MainActor
    private func planCardShows() -> Bool {
        chrome().contains {
            ($0.type == .staticText && $0.label.contains("To read with ChatGPT")) || ($0.type == .button && $0.label == "OK")
        }
    }

    /// The line under the Add field once Spine found no link in it.
    @MainActor
    private func notALinkHint() -> String? {
        words().first { $0.contains("isn’t a link") || $0.contains("web address") }
    }

    /// The line under the library's title, such as “3 pieces to read”.
    @MainActor
    private func libraryLine() -> String {
        words().first { ($0.contains("to read") || $0.hasPrefix("Nothing")) && !$0.hasPrefix("Spine") } ?? ""
    }

    /// The screen Spine shows when it has no article: its title, its message,
    /// and the action on the left, which is the main one.
    private struct FailureScreen {
        var title = ""
        var message = ""
        var first = ""
        var summary: String {
            title.isEmpty ? "no failure screen" : "“\(title)”, “\(message)”, first action \(first.isEmpty ? "none" : first)"
        }
    }

    @MainActor
    private func failureScreen() -> FailureScreen {
        let seen = chrome()
        var screen = FailureScreen()
        let texts = seen.filter { $0.type == .staticText }.map(\.label)
        if let index = texts.firstIndex(where: { $0 == "No article here" || $0 == "Couldn’t open this page" }) {
            screen.title = texts[index]
            if texts.indices.contains(index + 1) { screen.message = texts[index + 1] }
        }
        let actions = seen.filter { $0.type == .button && ($0.label == "Try again" || $0.label == "Open in Safari") }
        screen.first = actions.min { $0.frame.minX < $1.frame.minX }?.label ?? ""
        return screen
    }

    /// The time in UTC, as the stand-ins' logs write it.
    private static func clock() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date())
    }

    // MARK: Looking at the screen

    private struct Seen {
        let type: XCUIElement.ElementType
        let label: String
        let value: String
        let identifier: String
        let enabled: Bool
        let frame: CGRect
    }

    /// Everything on screen but the article's page, from one look at the app.
    /// Queries in the reader are slow, since the page holds every sentence.
    @MainActor
    private func chrome() -> [Seen] {
        guard let root = try? app.snapshot() else { return [] }
        var seen: [Seen] = []
        func walk(_ node: XCUIElementSnapshot) {
            seen.append(Seen(
                type: node.elementType,
                label: node.label,
                value: (node.value as? String) ?? "",
                identifier: node.identifier,
                enabled: node.isEnabled,
                frame: node.frame
            ))
            guard node.elementType != .webView else { return }
            for child in node.children { walk(child) }
        }
        walk(root)
        return seen
    }

    /// The words on screen outside the page.
    @MainActor
    private func words() -> [String] {
        chrome().filter { $0.type == .staticText }.map(\.label)
    }

    /// Waits for ChatGPT's read to end, and says how it ended.
    @MainActor
    private func waitForRead(timeout: TimeInterval = 90) -> String {
        let working = ["ChatGPT is reading", "Writing section notes", "Writing bridges for the folds", "Finding the article…", "Opening…"]
        let start = Date()
        func ended(_ outcome: String) -> String {
            print("TROUBLE the read ended with \(outcome) after \(Int(Date().timeIntervalSince(start))) s")
            return outcome
        }
        // Read, with nothing working, on two looks in a row: the status line
        // can be between two states on one look.
        var quietBefore = false
        while Date().timeIntervalSince(start) < timeout {
            let seen = chrome()
            let texts = seen.filter { $0.type == .staticText }.map(\.label)
            let buttons = seen.filter { $0.type == .button }.map(\.label)
            if texts.contains("Usage limit reached") { return ended("limit") }
            if texts.contains(where: { $0.hasPrefix("Spine needs ChatGPT Plus or Pro") || $0.contains("apps like Spine") }) { return ended("plan") }
            if texts.contains("No article here") { return ended("no article") }
            if texts.contains("Couldn’t open this page") { return ended("couldn't open") }
            if buttons.contains("Continue with ChatGPT") || buttons.contains(where: { $0.hasPrefix("Sign in") }) { return ended("sign-in") }
            if buttons.contains("Read with ChatGPT") { return ended("consent") }
            if buttons.contains("Try again") { return ended("error") }
            if texts.contains("A short piece") { return ended("short") }
            if texts.contains(where: { $0.hasPrefix("Ready") }) { return ended("ready") }
            let busy = texts.contains { working.contains($0) }
            // VoiceOver's value for the lens: “1 minute” or “12 minutes”.
            let skim = seen.first { $0.label == "Skim" }?.value ?? ""
            if skim.contains("minute"), !busy {
                if quietBefore { return ended("read") }
                quietBefore = true
            } else {
                quietBefore = false
            }
            sleep(1)
        }
        return ended("timeout")
    }

    /// Waits for ChatGPT's read. If the essay didn't open, she does what the
    /// screen offers, once: Try again. A real site can fail to answer on CI.
    @MainActor
    private func waitForReadTryingAgain(_ name: String) -> String {
        let outcome = waitForRead()
        guard outcome == "no article" || outcome == "couldn't open" else { return outcome }
        look("\(name) didn't open (\(outcome))")
        print("TROUBLE \(scene) \(name) didn't open: \(failureScreen().summary)")
        let notice = app.staticTexts[outcome == "no article" ? "No article here" : "Couldn’t open this page"]
        tapButton("Try again")
        var waited = 0
        while notice.exists, waited < 5 { sleep(1); waited += 1 }
        let again = waitForRead(timeout: 120)
        print("TROUBLE \(scene) \(name) after Try again: \(again)")
        return again
    }

    /// Waits for Spine to find the article, or to say there's none.
    @MainActor
    private func waitForArticle(timeout: TimeInterval = 75) -> String {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            let labels = chrome().map(\.label)
            var found: String?
            if labels.contains("No article here") { found = "no article" }
            if labels.contains("Couldn’t open this page") { found = "couldn't open" }
            if labels.contains("Supercut") { found = "opened" }
            if let found {
                print("TROUBLE Spine looked for the article: \(found) after \(Int(Date().timeIntervalSince(start))) s")
                return found
            }
            sleep(1)
        }
        print("TROUBLE Spine was still looking for the article after \(Int(timeout)) s")
        return "timeout"
    }

    /// The buttons, links and words on screen outside the page, for the log.
    @MainActor
    private func printChrome(_ moment: String) {
        let lines = chrome().compactMap { item -> String? in
            guard !item.label.isEmpty || [.webView, .textField, .alert].contains(item.type) else { return nil }
            var line = "  \(Self.name(of: item.type)) “\(item.label)”"
            if !item.value.isEmpty { line += " = \(item.value)" }
            if !item.identifier.isEmpty { line += " #\(item.identifier)" }
            if !item.enabled { line += " (disabled)" }
            line += " at \(Int(item.frame.minX)),\(Int(item.frame.minY)) \(Int(item.frame.width))x\(Int(item.frame.height))"
            return line
        }
        print("TROUBLE \(scene) \(moment):\n" + lines.joined(separator: "\n"))
    }

    private static func name(of type: XCUIElement.ElementType) -> String {
        switch type {
        case .button: "button"
        case .link: "link"
        case .staticText: "text"
        case .textField: "field"
        case .webView: "page"
        case .alert: "alert"
        case .navigationBar: "bar"
        case .image: "image"
        case .switch: "switch"
        case .cell: "cell"
        case .other: "other"
        case .window: "window"
        case .application: "app"
        default: "type \(type.rawValue)"
        }
    }
}
