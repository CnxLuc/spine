import XCTest

/// Cleo, for whom everything goes slightly wrong. She needs Spine to tell her
/// clearly what happened and what to do. Each case starts from a fresh install:
///
///   a. her ChatGPT plan has reached its usage limit (stand-in 8766)
///   b. her sign-ins run out after 20 seconds and have to renew (8767)
///   c. her plan can't be used in other apps, as ChatGPT Free can't (8768)
///   d. she puts things in Add that aren't articles, one after another
final class TroubleJourney: Journey {
    /// Essays long enough for ChatGPT to read: Spine skips pieces under 500 words.
    private static let essay = "https://paulgraham.com/hwh.html"
    private static let secondEssay = "https://paulgraham.com/useful.html"

    /// The case the screenshots belong to: a, b, c or d.
    private var scene = ""

    // MARK: a. Usage limit

    /// The reader should say the limit is reached, with Manage usage first.
    @MainActor
    func testA_UsageLimit() throws {
        scene = "a"
        launchAsNewInstall(standIn: .limit)
        guard signInDuringOnboarding() else { return }
        addLink(Self.essay, name: "an essay")
        let outcome = waitForRead()
        look("the reader once ChatGPT has tried (\(outcome))")
        printChrome("usage limit, after the read")
        guard outcome == "limit" else {
            XCTFail("Expected the usage limit card, saw \(outcome)")
            return
        }
        let manage = labelled("Manage usage")
        let ok = app.buttons["OK"]
        XCTAssertTrue(manage.exists, "The usage limit card has no Manage usage")
        XCTAssertTrue(ok.exists, "The usage limit card has no OK")
        if manage.exists, ok.exists {
            print("TROUBLE Manage usage at \(manage.frame), OK at \(ok.frame)")
            XCTAssertLessThan(manage.frame.minX, ok.frame.minX, "Manage usage isn't the first action on the card")
        }

        // The reading notes, where the README says to manage usage.
        openReadingNotes("the reading notes at the limit")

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
        let first = waitForRead()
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
        if second == "no article" {
            tapButton("Try again")
            let notice = app.staticTexts["No article here"]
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
        let outcome = waitForRead()
        look("the reader once ChatGPT has tried (\(outcome))")
        let texts = chrome().filter { $0.type == .staticText }.map(\.label)
        let message = texts.filter { $0.hasPrefix("Spine needs ChatGPT Plus or Pro") || $0.contains("apps like Spine") }.joined(separator: " ")
        print("TROUBLE the plan message: “\(message)”")
        XCTAssertEqual(outcome, "plan", "Expected the message about her plan")
        XCTAssertTrue(message.contains("Plus") && message.contains("Pro"), "The message doesn't name Plus and Pro: \(message)")
        printChrome("ineligible plan, after the read")

        openReadingNotes("the reading notes with a plan that can't be used")

        // She puts the message away.
        let ok = app.buttons["OK"]
        XCTAssertTrue(ok.exists, "The plan message has no OK")
        if ok.exists {
            ok.tap()
            sleep(1)
            look("after OK")
            printChrome("ineligible plan, after OK")
        }

        // Can she put the message away? She reads on, then comes back up.
        let page = app.webViews.firstMatch
        if page.exists {
            page.swipeUp()
            sleep(1)
            look("reading on")
            page.swipeDown()
            page.swipeDown()
            sleep(1)
            look("back at the top")
        }

        // What Settings says about her plan, then the essay once more.
        goBack()
        tapButton("Settings")
        sleep(2)
        look("Settings with a plan that can't be used")
        printChrome("Settings with a plan that can't be used")
        tapButton("Done")
        sleep(1)
        tapButton("How to Work Hard")
        let again = waitForRead()
        look("the essay opened again (\(again))")
        printChrome("ineligible plan, the essay opened again")
    }

    // MARK: d. Things in Add that aren't articles

    @MainActor
    func testD_ThingsThatArentArticles() throws {
        scene = "d"
        launchAsNewInstall(["-SpineOnboarded", "YES"])
        XCTAssertTrue(app.buttons["Add a link"].waitForExistence(timeout: 20), "The library has no Add a link button")
        look("the library")
        checkButtonsHaveNames("the library")

        // A word, not a link: she taps Add, then Go on the keyboard.
        openAddSheet()
        type("hello")
        let add = addButton()
        print("TROUBLE Add is \(add.isEnabled ? "enabled" : "disabled") with hello")
        look("Add with hello")
        add.tap()
        sleep(1)
        let field = app.textFields.firstMatch
        field.tap()
        field.typeText("\n")
        sleep(1)
        look("after Add and Go with hello")
        printChrome("Add with hello")

        // A site's name, without https.
        let clear = app.buttons["Clear"]
        if clear.exists { clear.tap() }
        type("example.com")
        look("Add with example.com")
        addButton().tap()
        outcome(of: "example.com")

        quickAdd("https://paulgraham.com/this-page-does-not-exist.html")
        outcome(of: "a page that isn't there")

        // The PDF: she takes the screen's own advice and opens it in Safari.
        quickAdd("https://arxiv.org/pdf/1706.03762")
        outcome(of: "a PDF", leave: false)
        tapButton("Open in Safari")
        sleep(5)
        look("the PDF in Safari")
        closeSafari()
        look("back from Safari")
        goBack()

        quickAdd("https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        outcome(of: "a YouTube video")

        // Nothing answers there: she tries again, then looks at the notes.
        quickAdd("http://127.0.0.1:9/nothing")
        outcome(of: "an address that never answers", leave: false)
        tapButton("Try again")
        sleep(1)
        look("trying again")
        let retried = waitForArticle()
        sleep(1)
        look("after trying again (\(retried))")
        tapButton("Reading notes")
        sleep(2)
        look("the reading notes with no article")
        printChrome("the reading notes with no article")
        closeSheet()
        goBack()

        look("the library after everything she tried")
        printChrome("the library after everything she tried")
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
    private func outcome(of name: String, leave: Bool = true) {
        let found = waitForArticle()
        sleep(1)
        look("\(name) - \(found)")
        printChrome(name)
        if leave { goBack() }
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
        } else {
            printChrome("no back button")
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        XCTAssertTrue(app.buttons["Add a link"].waitForExistence(timeout: 10), "Back didn't reach the library")
        sleep(1)
    }

    @MainActor
    private func openReadingNotes(_ name: String) {
        let notes = app.buttons["Reading notes"]
        guard notes.waitForExistence(timeout: 5) else {
            printChrome("no Reading notes button")
            return
        }
        notes.tap()
        sleep(2)
        look(name)
        printChrome(name)
        closeSheet()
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
            if buttons.contains("Continue with ChatGPT") || buttons.contains(where: { $0.hasPrefix("Sign in") }) { return ended("sign-in") }
            if buttons.contains("Read with ChatGPT") { return ended("consent") }
            if buttons.contains("Try again") { return ended("error") }
            if texts.contains("A short piece") { return ended("short") }
            if texts.contains(where: { $0.hasPrefix("Ready") }) { return ended("ready") }
            let busy = texts.contains { working.contains($0) }
            let skim = seen.first { $0.label == "Skim" }?.value ?? ""
            if skim.contains("minutes"), !busy {
                if quietBefore { return ended("read") }
                quietBefore = true
            } else {
                quietBefore = false
            }
            sleep(1)
        }
        return ended("timeout")
    }

    /// Waits for Spine to find the article, or to say there's none.
    @MainActor
    private func waitForArticle(timeout: TimeInterval = 75) -> String {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            let labels = chrome().map(\.label)
            var found: String?
            if labels.contains("No article here") { found = "no article" }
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
