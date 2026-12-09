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
///
/// What the fixes after the first re-test should have made true gets a line
/// too, "TROUBLE NOW <what>", saying HOLDS, FAILS, PARTLY or CANNOT TELL: the
/// notes' words where Spine has no article, Try again's "Finding the
/// article…", what a refused plan is offered above the lenses, its Settings
/// switches, what VoiceOver says its lenses hold, and how a failed row names
/// its site.
///
/// Each problem the last round left gets a line as well, saying GONE, STILL
/// THERE or CANNOT TELL: "TROUBLE KNOWN <what>" for one known-final.txt lists,
/// such as the tap on Reading notes that opened nothing at the usage limit,
/// and "TROUBLE SKEPTIC <what>" for one the skeptic saw in the screenshots.
final class TroubleJourney: Journey {
    /// Essays long enough for ChatGPT to read: Spine skips pieces under 500 words.
    private static let essay = "https://paulgraham.com/hwh.html"
    private static let secondEssay = "https://paulgraham.com/useful.html"

    /// A new install's reader settings: the Auto theme, text size 19 and Skim
    /// to start in. A reset keeps the reader's settings, so without these she
    /// started where ChapterThenLensJourney left them: Night, two sizes
    /// larger and Supercut (run 48196146626).
    private static let newInstallSettings = ["-SpineTheme", "auto", "-SpineSize", "19", "-SpineLens", "skim"]

    /// What the reading notes say where Spine has no article to give ChatGPT.
    private static let couldntOpenNotes = "Spine couldn’t open this page, so there’s nothing for ChatGPT to read."
    private static let noArticleNotes = "There’s no article here for ChatGPT to read."

    /// The case the screenshots belong to: a, b, c or d.
    private var scene = ""
    /// What Spine found for each link added in case d, in order.
    private var outcomes: [String] = []
    /// The buttons on the reading notes the last time they opened.
    private var notesButtons: [String] = []
    /// The switches on the reading notes the last time they opened.
    private var notesSwitches: [Seen] = []
    /// Whether the last tap on Reading notes opened them at once: nil when
    /// there was no Reading notes button to tap.
    private var notesFirstTap: Bool?

    // MARK: a. Usage limit

    /// The reader should say the limit is reached, with Manage usage first.
    @MainActor
    func testA_UsageLimit() throws {
        scene = "a"
        launchAsNewInstall(Self.newInstallSettings, standIn: .limit)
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
              gone: notes.isEmpty ? nil : card.contains("Open this piece again") && card == notesSay,
              notes.isEmpty ? "The card says “\(card)”. The reading notes didn’t open, so there was nothing to compare."
                  : "The card says “\(card)”. The reading notes say “\(notesSay)”.")
        known("one tap on Reading notes opens nothing while the usage-limit card is up",
              gone: notesFirstTap,
              notesFirstTap == nil ? "The reader had no Reading notes button."
                  : notesFirstTap == true ? "The notes opened at the first tap."
                  : notes.isEmpty ? "The first tap opened nothing, nor did a second." : "The first tap opened nothing. A second tap opened the notes.")
        let manageInNotes = notesButtons.filter { $0 == "Manage usage" }.count
        skeptic("the notes at the usage limit offer Manage usage twice",
                gone: notes.isEmpty ? nil : manageInNotes < 2,
                notes.isEmpty ? "The notes didn’t open." : "The notes offer “Manage usage” \(manageInNotes) time\(manageInNotes == 1 ? "" : "s"): \(notesButtons.map { "“\($0)”" }.joined(separator: ", ")).")

        // The card's first action. Safari opens over Spine: where does it lead?
        // She gives the page up to 20 seconds to load.
        if manage.exists {
            manage.tap()
            let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
            let inSafari = safari.wait(for: .runningForeground, timeout: 15)
            var page = SafariPage()
            if inSafari {
                let start = Date()
                sleep(6)
                page = safariPage(safari)
                while !page.loaded, Date().timeIntervalSince(start) < 20 {
                    sleep(2)
                    page = safariPage(safari)
                }
                print("TROUBLE a Safari after \(Int(Date().timeIntervalSince(start))) s: \(page.summary)")
            } else {
                sleep(1)
            }
            look("Manage usage opens")
            print("TROUBLE a Manage usage: Safari \(inSafari ? "came to the front" : "didn’t come to the front within 15 s")")
            if inSafari { printOther(safari, "Safari after Manage usage") }
            known("Manage usage opens Safari, but no page from chatgpt.com shows there on CI",
                  gone: inSafari ? page.loaded : false,
                  inSafari ? "Safari came to the front. \(page.summary)." : "Safari didn’t come to the front within 15 s.")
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
        launchAsNewInstall(Self.newInstallSettings, standIn: .shortLived)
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

    /// The message should say Spine needs ChatGPT Plus or Pro. From then on,
    /// nothing should offer to read with ChatGPT: not the line above the
    /// lenses, not Settings' switches, not the lenses.
    @MainActor
    func testC_PlanThatCantBeUsed() throws {
        scene = "c"
        launchAsNewInstall(Self.newInstallSettings, standIn: .ineligible)
        guard signInDuringOnboarding() else { return }
        addLink(Self.essay, name: "an essay")
        let outcome = waitForReadTryingAgain("the essay")
        let refused = Self.clock()
        look("the reader once ChatGPT has tried (\(outcome))")
        let cardSeen = chrome()
        let texts = cardSeen.filter { $0.type == .staticText }.map(\.label)
        let message = texts.filter { $0.hasPrefix("Spine needs ChatGPT Plus or Pro") || $0.contains("apps like Spine") }.joined(separator: " ")
        print("TROUBLE the plan message: “\(message)”")
        XCTAssertEqual(outcome, "plan", "Expected the message about her plan")
        XCTAssertTrue(message.contains("Plus") && message.contains("Pro"), "The message doesn't name Plus and Pro: \(message)")
        printChrome("ineligible plan, after the read")
        let nextStep = message.contains("sign in with Plus or Pro") || message.contains("Settings")
        // What the line above the lenses offers, and what VoiceOver says the
        // lenses hold, at each moment from here on.
        var lines: [(moment: String, line: Line)] = [("the card, before OK", lineAbove(cardSeen))]
        var lenses: [(moment: String, values: [String])] = [("the card", lensValues(cardSeen))]

        let notes = openReadingNotes("the reading notes with a plan that can't be used")
        let notesIdeas = notesSwitches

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
        let afterOK = chrome()
        lines.append(("after OK", lineAbove(afterOK)))
        lenses.append(("after OK", lensValues(afterOK)))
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
            let top = chrome()
            let inReader = top.contains { $0.label == "Reading notes" }
            goneAtTop = inReader ? !planCardShows() : nil
            if inReader {
                lines.append(("back at the top", lineAbove(top)))
            } else {
                print("TROUBLE c the swipes left the reader, so the top of the essay wasn't seen")
            }
        }

        // What Settings says about her plan, then the essay once more.
        goBack()
        tapButton("Settings")
        sleep(2)
        look("Settings with a plan that can't be used")
        printChrome("Settings with a plan that can't be used")
        let settingsSeen = chrome()
        let settings = settingsSeen.filter { $0.type == .staticText }.map(\.label)
        let settingsUsing = settings.contains("Using ChatGPT plan")
        let settingsSay = settings.filter { $0.hasPrefix("Spine needs ChatGPT Plus or Pro") || $0.contains("can’t be used") }.joined(separator: " ")
        let notesUsing = notes.contains("Using ChatGPT plan")
        check(2, "Settings and the notes say the plan can’t be used",
              gone: notes.isEmpty ? nil : !settingsUsing && !notesUsing && !settingsSay.isEmpty,
              "Settings \(settingsUsing ? "shows" : "doesn’t show") “Using ChatGPT plan” and says “\(settingsSay)”. The reading notes \(notesUsing ? "show" : "don’t show") “Using ChatGPT plan” and say “\(notes.prefix(2).joined(separator: " / "))”.")
        let names = ["Send articles to ChatGPT", "Read with ChatGPT when I open an article"]
        let switches = names.compactMap { name in settingsSeen.first { $0.type == .switch && $0.label == name } }
        point("with a plan OpenAI turned down, Settings shows both ChatGPT switches off and greyed out",
              Self.verdict(switches.count == 2 ? switches.allSatisfy { $0.value == "0" && !$0.enabled } : nil),
              (switches.map { "“\($0.label)” is \($0.value == "0" ? "off" : "on (\($0.value))") and \($0.enabled ? "can be changed" : "greyed out")" }
                + (switches.count < 2 ? ["only \(switches.count) of the 2 switches were on screen"] : [])).joined(separator: "; ") + ".")
        // What else in Settings needs ChatGPT: the lens to start in, the
        // length under which Spine skips a piece, and the reading ideas.
        let startIn = settingsSeen.first { $0.type == .button && $0.label.hasPrefix("Start in") }
        let skip = settingsSeen.filter { $0.type == .button && $0.label.hasPrefix("Skip pieces under") }
        known("with a plan OpenAI turned down, Settings still offers Start in and Skip pieces under",
              gone: startIn.map { !$0.enabled || $0.label.contains("Plus or Pro") },
              (startIn.map { "“\($0.label)” \($0.enabled ? "can be changed" : "is greyed out")" } ?? "No Start in was on screen") + ". "
                + (skip.isEmpty ? "No Skip pieces under was on screen" : skip.map { "“\($0.label)” \($0.enabled ? "can be changed" : "is greyed out")" }.joined(separator: "; ")) + ".")
        let settingsIdeas = settingsSeen.filter { $0.type == .switch && !$0.label.isEmpty && !names.contains($0.label) }
        let ideas = notesIdeas + settingsIdeas
        skeptic("with a plan OpenAI turned down, the Reading ideas switches stay on and can be changed",
                gone: ideas.isEmpty ? nil : !ideas.contains { $0.enabled && $0.value == "1" },
                "In the reading notes: \(Self.describe(switches: notesIdeas)). In Settings: \(Self.describe(switches: settingsIdeas)).")
        tapButton("Done")
        sleep(1)
        tapButton("How to Work Hard")
        let reopened = Self.clock()
        let again = waitForRead()
        look("the essay opened again (\(again))")
        printChrome("ineligible plan, the essay opened again")
        let againSeen = chrome()
        lines.append(("the essay opened again", lineAbove(againSeen)))
        lenses.append(("the essay opened again", lensValues(againSeen)))
        let cardAgain = planCardShows()
        let quiet = words().filter { $0.hasPrefix("Spine needs ChatGPT Plus or Pro") }.joined(separator: " ")

        check(1, "the plan card has a next step and can be put away",
              gone: nextStep && hadOK && goneAfterOK && goneAtTop != false && !cardAgain,
              "Next step in the card: \(nextStep ? "yes" : "no"). OK: \(hadOK ? "yes" : "no"). The card after OK: \(goneAfterOK ? "gone" : "still there"). Back at the top: \(goneAtTop.map { $0 ? "gone" : "back" } ?? "not seen"). Opening the essay again: \(cardAgain ? "the card again" : "no card, a quiet line “\(quiet)”").")
        print("TROUBLE CHECK 1 asks OpenAI again? ChatGPT refused the plan at about \(refused) UTC and she opened the essay again at \(reopened) UTC. stand-in-8768.log should show one responses line, before \(refused), and none after.")

        // The quiet line goes after 8 seconds. Nothing should take its place.
        sleep(9)
        look("the essay a little later")
        printChrome("ineligible plan, the essay a little later")
        lines.append(("the essay a little later", lineAbove(chrome())))

        // The lenses look dim, and nothing on screen says why: she taps Skim.
        let dim = tapDimLens("Skim")
        skeptic("with a plan OpenAI turned down, nothing says why the lenses are dim, even when she taps one",
                gone: dim.map { $0.opened && $0.words.contains { $0.hasPrefix("Spine needs ChatGPT Plus or Pro") } },
                dim.map {
                    "Skim says “\($0.value)” to VoiceOver. After a tap, "
                        + ($0.opened ? "the reading notes opened and say “\($0.words.prefix(3).joined(separator: " / "))”."
                            : "no sheet opened, and the screen says “\($0.words.prefix(4).joined(separator: " / "))”.")
                } ?? "Skim wasn’t there to tap.")

        // A short page: on a plan that can read, Spine offers “Read it anyway”.
        goBack()
        addLink("example.com", name: "a short page")
        let short = waitForArticle()
        if short == "opened" { waitForLine() } else { sleep(1) }
        look("a short page with a plan that can't be used (\(short))")
        printChrome("ineligible plan, a short page")
        var notesOffer: [String] = []
        var shortNotes: [String] = []
        if short == "opened" {
            let shortSeen = chrome()
            lines.append(("a short page", lineAbove(shortSeen)))
            lenses.append(("a short page", lensValues(shortSeen)))
            shortNotes = openReadingNotes("the reading notes on a short page with a plan that can't be used")
            notesOffer = notesButtons.filter { Self.offering.contains($0) }
            sleep(6)
            look("the short page a little later")
            printChrome("ineligible plan, the short page a little later")
            lines.append(("the short page a little later", lineAbove(chrome())))
        }

        let offered = lines.filter { !$0.line.offers.isEmpty }
        let shortNote = short != "opened" ? "The short page didn’t open (\(short)), so a short piece wasn’t tried."
            : shortNotes.isEmpty ? "The short page’s reading notes didn’t open, so their buttons weren’t seen."
            : "The short page’s reading notes say “\(shortNotes.prefix(2).joined(separator: " / "))” and offer \(notesOffer.isEmpty ? "nothing to read with" : notesOffer.joined(separator: ", "))."
        point("with a plan OpenAI turned down, the line above the lenses never offers “Read with ChatGPT” or “Read it anyway”, before or after OK",
              Self.verdict(offered.isEmpty && notesOffer.isEmpty),
              lines.map { "\($0.moment): \(Self.describe($0.line))" }.joined(separator: ". ") + ". " + shortNote)
        let values = lenses.flatMap(\.values)
        let lensVerdict = values.allSatisfy { $0 == "missing" } ? "CANNOT TELL"
            : values.contains("Not available yet") ? "FAILS"
            : values.allSatisfy { $0 == "Needs ChatGPT Plus or Pro" } ? "HOLDS" : "PARTLY"
        point("with a plan OpenAI turned down, VoiceOver says Skim, Supercut and Outline need ChatGPT Plus or Pro, not “Not available yet”",
              lensVerdict,
              lenses.map { "\($0.moment): Skim, Supercut and Outline = \($0.values.map { "“\($0)”" }.joined(separator: ", "))" }.joined(separator: ". ") + ".")
    }

    // MARK: d. Things in Add that aren't articles

    @MainActor
    func testD_ThingsThatArentArticles() throws {
        scene = "d"
        outcomes = []
        launchAsNewInstall(["-SpineOnboarded", "YES"] + Self.newInstallSettings)
        XCTAssertTrue(app.buttons["Add a link"].waitForExistence(timeout: 20), "The library has no Add a link button")
        look("the library")
        checkButtonsHaveNames("the library")

        // A word, not a link: she taps Add, then Go on the keyboard.
        openAddSheet()
        type("hello")
        waitForField("hello")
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
        waitForField("example.com")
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
        if missingScreen.title == "No article here" {
            checkNotes(missingNotes, on: "a page with no article", expect: Self.noArticleNotes,
                       point: "the reading notes on a page with no article say “\(Self.noArticleNotes)”, without “yet”")
        } else {
            checkNotes(missingNotes, on: "a page that isn’t there (\(missing))",
                       expect: missingScreen.title.isEmpty ? Self.noArticleNotes : Self.couldntOpenNotes,
                       point: "the reading notes on the page that isn’t there, which ended “\(missingScreen.title)”")
            point("the reading notes on a page with no article say “\(Self.noArticleNotes)”, without “yet”", "CANNOT TELL",
                  "The page that isn’t there ended \(missingScreen.summary), not “No article here”.")
        }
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
        let trying = tryAgainWatching()
        sleep(1)
        look("after trying again (\(trying.outcome))")
        let after = failureScreen()
        func unreachable(_ screen: FailureScreen) -> Bool {
            screen.title == "Couldn’t open this page" && screen.first == "Try again" && screen.message.contains("connection")
        }
        check(0, "a page Spine can’t reach says so, with Try again first",
              gone: nothing == "timeout" ? nil : unreachable(before) && (trying.outcome == "timeout" || unreachable(after)),
              "Spine found: \(nothing). The screen: \(before.summary). After Try again (\(trying.outcome)): \(after.summary).")
        point("Try again shows “Finding the article…” for about 2 seconds before the failure comes back",
              nothing == "couldn't open" ? trying.verdict : "CANNOT TELL",
              "The page first ended \(nothing). \(trying.summary)")
        let notes = openReadingNotes("the reading notes on a page Spine couldn't reach")
        checkNotes(notes, on: "a page Spine couldn’t reach", expect: Self.couldntOpenNotes,
                   point: "the reading notes on a page Spine couldn’t reach say “\(Self.couldntOpenNotes)”")
        goBack()

        look("the library after everything she tried")
        printChrome("the library after everything she tried")
        let library = chrome()
        let line = libraryLine(library)
        let count = line.hasPrefix("Nothing") || line.hasPrefix("All read") ? 0 : Int(line.prefix { $0.isNumber })
        let opened = outcomes.filter { $0 == "opened" }.count
        let failed = outcomes.filter { $0 == "no article" || $0 == "couldn't open" }.count
        // A new install adds the sample essay, which she can read too.
        let readable = opened + 1
        let rows = libraryRows(library)
        let failedRows = rows.filter(Self.isFailedRow)
        let counted: Bool? = outcomes.contains("timeout") ? nil : count.map { $0 <= readable }
        let rowsSay = "Under To read: \(rows.count) rows, \(failedRows.count) of them links Spine couldn’t open."
        check(6, "failed links don’t count as pieces to read", gone: counted,
              "The library says “\(line)”. Of the \(outcomes.count) links she added, Spine opened \(opened) and couldn’t open \(failed). With the sample essay, \(readable) can be read. \(rowsSay)")
        point("failed links don’t count as pieces to read", Self.verdict(counted),
              "The library says “\(line)”, and \(readable) pieces can be read. \(rowsSay)")
        checkFailedRowsNameTheirSite(library, rows: failedRows)
        known("failed links stay under To read, among the pieces she can read (Luc’s call)",
              gone: rows.isEmpty ? nil : failedRows.isEmpty, rowsSay)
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
        waitForField(link)
        look("adding \(name)")
        addButton().tap()
    }

    /// Waits up to 3 seconds for the Add field to show everything she typed:
    /// one screenshot caught only “ex” of example.com.
    @MainActor
    private func waitForField(_ text: String) {
        let field = app.textFields.firstMatch
        for _ in 0..<12 {
            if (field.value as? String) == text { return }
            usleep(250_000)
        }
        print("TROUBLE \(scene) after 3 s the Add field shows “\((field.value as? String) ?? "")”, not “\(text)”")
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
    /// on the sheet, its title first, and keeps its buttons in notesButtons.
    /// If the sheet doesn't open after a tap, it says so, and she taps once
    /// more, as a person would. If it still doesn't open, it returns nothing,
    /// so no check reads the reader's own words as the notes'.
    @MainActor
    @discardableResult
    private func openReadingNotes(_ name: String) -> [String] {
        notesButtons = []
        notesSwitches = []
        notesFirstTap = nil
        let notes = app.buttons["Reading notes"]
        guard notes.waitForExistence(timeout: 5) else {
            printChrome("no Reading notes button")
            return []
        }
        notes.tap()
        var open = notesOpen(within: 4)
        notesFirstTap = open
        if open {
            print("TROUBLE \(scene) \(name): the reading notes opened at the first tap")
        } else {
            look("\(name) - after one tap")
            print("TROUBLE \(scene) \(name): the reading notes didn’t open after a tap on Reading notes. She taps it again.")
            printChrome("\(name), after one tap")
            if notes.waitForExistence(timeout: 2) { notes.tap() }
            open = notesOpen(within: 4)
            print("TROUBLE \(scene) \(name): the reading notes \(open ? "opened after a second tap" : "didn’t open after a second tap either")")
        }
        sleep(1)
        look(name)
        let seen = chrome()
        printChrome(name)
        guard open else { return [] }
        notesButtons = seen.filter { $0.type == .button }.map(\.label)
        notesSwitches = seen.filter { $0.type == .switch && !$0.label.isEmpty }
        closeSheet()
        return seen.filter { $0.type == .staticText }.map(\.label)
    }

    /// Taps a lens that has nothing to show, as she would, and reads what
    /// comes up: its VoiceOver value before the tap, whether the reading
    /// notes opened, and the words on screen. Nil when the lens wasn't there.
    @MainActor
    private func tapDimLens(_ name: String) -> (value: String, opened: Bool, words: [String])? {
        let lens = app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        guard lens.waitForExistence(timeout: 5), lens.isHittable else {
            printChrome("no \(name) lens to tap")
            return nil
        }
        let value = (lens.value as? String) ?? ""
        lens.tap()
        let opened = notesOpen(within: 4)
        sleep(1)
        look("she taps the dim \(name)")
        let seen = chrome()
        printChrome("she taps the dim \(name)")
        if opened { closeSheet() }
        return (value, opened, seen.filter { $0.type == .staticText }.map(\.label))
    }

    /// Whether the reading notes are up, by their grabber or their
    /// “Reading ideas” heading, waiting up to the given seconds.
    @MainActor
    private func notesOpen(within seconds: TimeInterval) -> Bool {
        let grabber = app.buttons["Sheet Grabber"]
        let ideas = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Reading ideas")).firstMatch
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if grabber.exists || ideas.exists { return true }
            usleep(250_000)
        } while Date() < end
        return false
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
    /// title, so she swipes while either says she's below it. The time left
    /// can read “12 min left”, “End of preview” or “Finished”, then “Contents”.
    @MainActor
    private func backToTop(_ page: XCUIElement) {
        var swipes = 0
        while swipes < 4 {
            let seen = chrome()
            let barsShow = seen.contains { $0.identifier == "BackButton" }
            let pastTitle = seen.contains { $0.type == .button && $0.label.hasSuffix(". Contents") }
            if barsShow && !pastTitle { break }
            page.swipeDown()
            sleep(1)
            swipes += 1
        }
        print("TROUBLE \(scene) back at the title after \(swipes) swipes down")
    }

    /// Waits up to 6 seconds for the line above the lenses to say something.
    @MainActor
    private func waitForLine() {
        for _ in 0..<12 {
            if !lineAbove(chrome()).words.isEmpty { return }
            usleep(500_000)
        }
    }

    /// Taps Try again on a page Spine couldn't open and watches the screen
    /// until Spine says how it went, timing each thing from the tap.
    @MainActor
    private func tryAgainWatching() -> Trying {
        var trying = Trying()
        let button = app.buttons["Try again"].firstMatch
        guard button.waitForExistence(timeout: 10) else {
            XCTFail("No button “Try again”")
            return trying
        }
        let start = Date()
        button.tap()
        trying.tapTook = Date().timeIntervalSince(start)
        look("trying again")
        while Date().timeIntervalSince(start) < 75 {
            let labels = chrome().filter { $0.type == .staticText }.map(\.label)
            let at = Date().timeIntervalSince(start)
            if trying.firstLook == nil { trying.firstLook = at }
            if labels.contains("Finding the article…") {
                if trying.findingFirst == nil { trying.findingFirst = at }
                trying.findingLast = at
            }
            var found: String?
            if labels.contains("No article here") { found = "no article" }
            if labels.contains("Couldn’t open this page") { found = "couldn't open" }
            if labels.contains("Supercut") { found = "opened" }
            if let found {
                trying.outcome = found
                trying.back = at
                break
            }
            usleep(150_000)
        }
        print("TROUBLE \(scene) Try again: \(trying.summary)")
        return trying
    }

    // MARK: Checks

    /// One plain line in the log for a problem the first swarm found.
    private func check(_ number: Int, _ problem: String, gone: Bool?, _ detail: String) {
        let verdict = gone.map { $0 ? "GONE" : "STILL THERE" } ?? "CANNOT TELL"
        print("TROUBLE CHECK \(number) \(problem): \(verdict). \(detail)")
    }

    /// One plain line in the log for something that should now be true.
    private func point(_ what: String, _ verdict: String, _ detail: String) {
        print("TROUBLE NOW \(what): \(verdict). \(detail)")
    }

    private static func verdict(_ holds: Bool?) -> String {
        holds.map { $0 ? "HOLDS" : "FAILS" } ?? "CANNOT TELL"
    }

    /// One plain line for a problem known-final.txt lists: is it still there?
    private func known(_ problem: String, gone: Bool?, _ detail: String) {
        print("TROUBLE KNOWN \(problem): \(Self.still(gone)). \(detail)")
    }

    /// One plain line for a problem the skeptic saw in the last screenshots.
    private func skeptic(_ problem: String, gone: Bool?, _ detail: String) {
        print("TROUBLE SKEPTIC \(problem): \(Self.still(gone)). \(detail)")
    }

    private static func still(_ gone: Bool?) -> String {
        gone.map { $0 ? "GONE" : "STILL THERE" } ?? "CANNOT TELL"
    }

    /// Switches by their title, whether they're on, and whether they're greyed out.
    private static func describe(switches: [Seen]) -> String {
        switches.isEmpty ? "no switch on screen"
            : switches.map { "“\($0.label.components(separatedBy: ", ").first ?? $0.label)” \($0.value == "1" ? "on" : "off")\($0.enabled ? "" : ", greyed out")" }
                .joined(separator: "; ")
    }

    /// The reading notes on a page Spine has no article for: they shouldn't
    /// say ChatGPT hasn't read it yet, and should say why it has nothing to
    /// read, as the page's failure calls for.
    private func checkNotes(_ notes: [String], on page: String, expect: String, point what: String) {
        let yet = notes.contains { $0.contains("hasn’t read") || $0.contains("read yet") }
        let said = "The notes say “\(notes.prefix(2).joined(separator: " / "))”."
        check(8, "the reading notes on \(page) don’t say ChatGPT hasn’t read it yet",
              gone: notes.isEmpty ? nil : !yet, said)
        point(what, Self.verdict(notes.isEmpty ? nil : notes.contains(expect) && !yet), said)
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
    private func libraryLine(_ seen: [Seen]) -> String {
        seen.filter { $0.type == .staticText }.map(\.label).first {
            ($0.contains("to read") || $0.hasPrefix("Nothing") || $0.hasPrefix("All read")) && !$0.hasPrefix("Spine")
        } ?? ""
    }

    /// The rows under the library's To read heading, which says Up next once
    /// a piece is under way and sits above it in Continue reading.
    private func libraryRows(_ seen: [Seen]) -> [Seen] {
        guard let heading = seen.first(where: { $0.type == .staticText && ["To read", "Up next"].contains($0.label) }) else { return [] }
        let finished = seen.first { $0.type == .button && $0.label.hasPrefix("Finished") }?.frame.minY ?? .infinity
        return seen.filter { $0.type == .button && $0.frame.minY >= heading.frame.maxY - 1 && $0.frame.minY < finished }
    }

    /// The words a library row has when Spine couldn't open its link.
    private static func isFailedRow(_ row: Seen) -> Bool {
        ["couldn’t", "aren’t supported", "didn’t let Spine in"].contains { row.label.contains($0) }
    }

    /// A failed row names its site once, and VoiceOver with it: they said
    /// “127.0.0.1” twice, as the source line and as the title.
    private func checkFailedRowsNameTheirSite(_ seen: [Seen], rows: [Seen]) {
        var said: [String] = []
        var once = true
        for row in rows {
            let words = seen.filter { $0.type == .staticText && row.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }.map(\.label)
            // The site, as VoiceOver hears it first: “127.0.0.1, Spine couldn’t…”.
            let site = (row.label.components(separatedBy: ", ").first ?? "").lowercased()
            let inLabel = site.isEmpty ? 0 : row.label.lowercased().components(separatedBy: site).count - 1
            let onScreen = words.filter { $0.lowercased() == site }.count
            if inLabel != 1 || onScreen != 1 { once = false }
            said.append("“\(row.label)”: VoiceOver names “\(site)” \(inLabel) time\(inLabel == 1 ? "" : "s"), the row shows it \(onScreen) time\(onScreen == 1 ? "" : "s"), its words \(words.map { "“\($0)”" }.joined(separator: ", "))")
        }
        point("a failed row names the site once", Self.verdict(rows.isEmpty ? nil : once),
              rows.isEmpty ? "No failed row was on screen." : said.joined(separator: ". ") + ".")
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

    /// What Try again showed, in seconds from the tap: when “Finding the
    /// article…” was first and last seen, and when Spine said how it went.
    private struct Trying {
        var outcome = "timeout"
        var tapTook: TimeInterval = 0
        var firstLook: TimeInterval?
        var findingFirst: TimeInterval?
        var findingLast: TimeInterval?
        var back: TimeInterval?

        /// About 2 seconds: Spine holds it 2 seconds from the tap, and the
        /// tap and each look take a moment of their own.
        var verdict: String {
            guard findingFirst != nil else {
                // Spine may have shown it and taken it down before the first look.
                return (firstLook ?? .infinity) < 1.8 ? "FAILS" : "CANNOT TELL"
            }
            guard let back else { return "FAILS" }
            return back >= 1.5 && back <= 8 ? "HOLDS" : "FAILS"
        }

        var summary: String {
            func at(_ time: TimeInterval?) -> String { time.map { String(format: "%.1f s", $0) } ?? "never" }
            return "The tap took \(at(tapTook)) and the first look came \(at(firstLook)) after it. “Finding the article…” was seen from \(at(findingFirst)) to \(at(findingLast)). Spine said how it went (\(outcome)) at \(at(back))."
        }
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

    /// The words and buttons in the line above the lenses, and those among
    /// them that offer to read with ChatGPT or to try again.
    private typealias Line = (words: [String], offers: [String])

    /// What offers reading on a refused plan: a button, or the title of the
    /// card or line that holds one.
    private static let offering: Set = ["Read with ChatGPT", "Read it anyway", "Try again", "Read with ChatGPT?", "A short piece"]

    private func lineAbove(_ seen: [Seen]) -> Line {
        let lenses = seen.filter { $0.type == .button && ["Read", "Skim", "Supercut", "Outline"].contains($0.label) }
        guard let top = lenses.map(\.frame.minY).min() else { return ([], []) }
        let line = seen.filter {
            ($0.type == .staticText || $0.type == .button) && !$0.label.isEmpty && $0.frame.minY > 120 && $0.frame.maxY <= top + 1
        }.map(\.label)
        return (line, line.filter { Self.offering.contains($0) })
    }

    private static func describe(_ line: Line) -> String {
        if !line.offers.isEmpty { return "offers \(line.offers.map { "“\($0)”" }.joined(separator: ", ")) (\(line.words.map { "“\($0)”" }.joined(separator: " / ")))" }
        return line.words.isEmpty ? "nothing" : "offers nothing, says \(line.words.map { "“\($0)”" }.joined(separator: " / "))"
    }

    /// What VoiceOver says Skim, Supercut and Outline hold.
    private func lensValues(_ seen: [Seen]) -> [String] {
        ["Skim", "Supercut", "Outline"].map { name in
            seen.first { $0.type == .button && $0.label == name }?.value ?? "missing"
        }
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

    /// What Safari shows after Manage usage: the address, whether it is
    /// still loading, whether its Start Page is still up, and the words of
    /// the page itself.
    private struct SafariPage {
        var looked = false
        var address = ""
        var loading = false
        var startPage = false
        var words: [String] = []
        /// A page with words took the Start Page's place and stopped
        /// loading. Run 48196146626 showed a white page and a reload button.
        var loaded: Bool { looked && !loading && !startPage && !words.isEmpty }

        var summary: String {
            guard looked else { return "Safari couldn’t be looked at" }
            let shows = startPage ? "still shows its Start Page"
                : words.isEmpty ? "shows a page with no words on it"
                : "shows a page that says “\(words.prefix(3).joined(separator: " / "))”"
            return "The address says “\(address)”. Safari \(loading ? "is still loading, with a Stop button," : "has stopped loading") and \(shows)"
        }
    }

    @MainActor
    private func safariPage(_ safari: XCUIApplication) -> SafariPage {
        var page = SafariPage()
        guard let root = try? safari.snapshot() else { return page }
        var nodes: [XCUIElementSnapshot] = []
        func walk(_ node: XCUIElementSnapshot) {
            guard nodes.count < 3000 else { return }
            nodes.append(node)
            for child in node.children { walk(child) }
        }
        walk(root)
        page.looked = true
        page.loading = nodes.contains { $0.identifier == "StopButton" }
        page.startPage = nodes.contains { $0.elementType == .staticText && $0.label == "Start Page" }
        // The address is the value of Safari's Address field, after a mark
        // that sets its direction.
        let marks = CharacterSet(charactersIn: "\u{200E}\u{200F}")
        let field = nodes.first { $0.elementType == .textField && ($0.label == "Address" || $0.identifier == "TabBarItemTitle") }
        page.address = ((field?.value as? String) ?? "").trimmingCharacters(in: marks)
        // The page's own words. Safari's bar has buttons, and the address as
        // a field or, while it loads, as words: “‎chatgpt.com”.
        page.words = nodes.filter { [.staticText, .link].contains($0.elementType) }
            .map { $0.label.trimmingCharacters(in: marks) }
            .filter { !$0.isEmpty && $0 != "chatgpt.com" && $0 != page.address }
        return page
    }

    /// What another app shows, such as Safari: its address first, then up to
    /// 40 buttons, fields, links and words.
    @MainActor
    private func printOther(_ other: XCUIApplication, _ moment: String) {
        guard let root = try? other.snapshot() else {
            print("TROUBLE \(scene) \(moment): no look at it")
            return
        }
        var nodes: [XCUIElementSnapshot] = []
        func walk(_ node: XCUIElementSnapshot) {
            guard nodes.count < 3000 else { return }
            nodes.append(node)
            for child in node.children { walk(child) }
        }
        walk(root)
        func line(_ node: XCUIElementSnapshot) -> String {
            let value = (node.value as? String) ?? ""
            return "  \(Self.name(of: node.elementType)) “\(node.label)”\(value.isEmpty ? "" : " = \(value)")\(node.identifier.isEmpty ? "" : " #\(node.identifier)")"
        }
        let address = nodes.filter {
            $0.elementType == .textField || $0.label.localizedCaseInsensitiveContains("address") || $0.identifier.localizedCaseInsensitiveContains("url")
        }
        let shown = nodes.filter {
            [.button, .link, .staticText].contains($0.elementType) && !$0.label.isEmpty
        }.prefix(40)
        print("TROUBLE \(scene) \(moment):\n" + (address.map(line) + shown.map(line)).joined(separator: "\n"))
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
