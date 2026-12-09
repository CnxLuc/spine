import CoreML
import UIKit
import Vision
import XCTest

/// Eve reads with the largest text size iOS offers, in dark mode, and relies
/// on VoiceOver. She goes through the first-run pages, the library, the sample
/// essay in each lens, the reader's sheets and Settings, looking for words cut
/// off or running into each other, text too faint on the dark page, buttons
/// too small to tap and buttons VoiceOver can't name. Then she reads further
/// in, with another Emerson essay waiting in her library: she goes to a
/// chapter that opens on a numbered passage, changes lens there, leaves for
/// her library and comes back, and reads to the end of the piece. Then the
/// contents at the four accessibility text sizes below hers, and a piece
/// with bulleted lists, signed in to ChatGPT, changing lens with a bullet at
/// the top.
///
/// Every launch sets her reading size as a new install would: a reset keeps
/// the size stored, and ChapterThenLensJourney, which runs before hers,
/// leaves 21.
///
/// Besides the screenshots, each screen is looked at in ways a person can't,
/// printed to ui-tests.log on lines that start with EVE:
///   LOOK   every element in one snapshot of the app, with its frame, flagged
///          when it hangs off the screen, overlaps another, or is a control
///          under 44 points or without a name
///   NAMES  every button on screen has a name, from one snapshot
///   AUDIT  Apple's accessibility audit: contrast, Dynamic Type, clipped text,
///          hit regions, descriptions and traits
///   READ   words read off a screenshot by Vision, as Eve's eyes read them,
///          to find a word broken across lines or cut short
///   CHECK  each problem Eve found on 8 December, every time it's looked at:
///          GONE, STILL THERE, PARTLY or CANNOT TELL, and what shows it; and
///          each thing the fixes since should make true for her: HOLDS,
///          FAILS, PARTLY or CANNOT TELL
final class ComfortJourney: Journey {
    /// The last of the accessibility text sizes, the largest there is.
    private static let largestText = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
    private static let onboarded = ["-SpineOnboarded", "YES"]
    /// Where a new reader starts, whichever lens an earlier journey left.
    private static let inSkim = ["-SpineLens", "skim"]
    /// A new install's theme, which follows the phone between light and dark.
    private static let autoTheme = ["-SpineTheme", "auto"]
    /// The theme Auto picks in dark mode. On CI, XCUIDevice's dark mode leaves
    /// the phone light, and the simulator's Settings has no Display &
    /// Brightness, so the journeys choose this theme, as Eve could in the
    /// appearance sheet, to see Spine as a dark phone shows it.
    private static let dusk = ["-SpineTheme", "dusk"]
    /// Her reading size, as a new install sets it at the largest text size.
    @MainActor
    private static var herSize: [String] { ["-SpineSize", String(readingSize(largestText[1]))] }
    /// The accessibility text sizes below hers, as iOS names them.
    private static let smallerAccessibilitySizes = [
        ("AX1", "UICTContentSizeCategoryAccessibilityM"), ("AX2", "UICTContentSizeCategoryAccessibilityL"),
        ("AX3", "UICTContentSizeCategoryAccessibilityXL"), ("AX4", "UICTContentSizeCategoryAccessibilityXXL"),
    ]

    /// The reading size a new install starts at with this text size: 19
    /// points, grown as iOS grows Body text (ReaderSettings.defaultSize).
    @MainActor
    private static func readingSize(_ category: String) -> Int {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(rawValue: category))
        return Int(UIFontMetrics(forTextStyle: .body).scaledValue(for: 19, compatibleWith: traits).rounded())
    }

    /// Text shorter than this hasn't grown with the largest text size: one
    /// line of iOS's smallest text style, Caption 2, is about 46 points tall
    /// there.
    private static let grown: CGFloat = 30
    /// The first page's demo, as VoiceOver should hear it.
    private static let demo = "A sample page, shown in Read, Skim, Supercut and Outline in turn"
    private static let lenses: Set<String> = ["Read", "Skim", "Supercut", "Outline"]
    /// What Apple's audit found on 8 December, before the fixes.
    private static let dynamicTypeBefore = [
        "first-run page 1": 4, "library": 7, "Settings": 4, "Settings, at the bottom": 1,
        "reader in Skim": 9, "appearance sheet": 11, "reading notes": 10, "contents sheet": 3,
    ]
    private static let contrastBefore = [
        "first-run page 1": 0, "library": 5, "Settings": 0, "Settings, at the bottom": 1,
        "reader in Skim": 4, "reader in Supercut": 4, "reader in Outline": 3,
        "appearance sheet": 11, "reading notes": 8, "contents sheet": 5,
    ]

    /// The sample's seventh chapter, as Claude named it, opens on the second
    /// of the essay's four numbered passages; its note starts on travelling.
    private static let chapterSeven = "Insist on yourself; never imitate"
    private static let numbered = "It is for want of self-culture"
    private static let chapterSevenNote = "Travelling is a fool"
    /// Another piece in Eve's library, so the sample ends on an Up next card:
    /// another Emerson essay, from the site the sample comes from.
    private static let nextPiece = "https://standardebooks.org/ebooks/ralph-waldo-emerson/essays/text/friendship"
    /// The top of the reading area, just under the reader's top bar.
    private static let pageTop: CGFloat = 118

    /// A piece with bulleted lists, served by the test itself: the sample's
    /// lists are numbered. The bullet she keeps at the top is the second of
    /// its first list.
    private static let gardenTitle = "Keeping a garden through a dry summer"
    private static let bullet = "Soak the ground, not the leaves"
    private static let gardenSection = "Water deeply and seldom"
    private static let gardenFirst = "A plant watered a little every day"
    /// Served from this process for the whole run: the simulator shares the
    /// Mac's network, so Spine reaches it at 127.0.0.1. Spine asks for it
    /// over https first, which fails, then its renderer loads it as given.
    private static let gardenServer = PageServer(page: gardenPage)
    private static let gardenPage = """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><title>\(gardenTitle)</title></head>
        <body><article>
        <h1>\(gardenTitle)</h1>
        <p>A dry summer tests a garden more than any frost, and the plants that come through it are rarely the ones that were watered most.</p>
        <h2>\(gardenSection)</h2>
        <p>\(gardenFirst) keeps its roots near the surface, where the soil dries first. Water it deeply once or twice a week, and the roots follow the water down.</p>
        <ul>
        <li>Water at dawn, before the sun is on the bed.</li>
        <li>\(bullet). Water that sits on leaves in the afternoon sun is lost to the air, and wet leaves at night invite mildew and rot.</li>
        <li>Water less often, but give each plant a full can. A light sprinkle wets the top inch of soil and teaches the roots to stay there.</li>
        <li>Check the soil with a finger before you water. If it is damp at the first knuckle, the plant can wait another day without harm.</li>
        </ul>
        <p>Containers are the exception. A pot in full sun can dry out in an afternoon, and its roots have nowhere deeper to go. Group pots together in the shade of a wall, stand them in saucers, and water them every evening while the heat lasts. A pot that has dried right through sheds water down its sides, so plunge it in a bucket until the bubbles stop.</p>
        <p>The difference between the two habits shows in the third week of a heatwave. Shallow roots give up first, and the plants that were watered every day wilt by noon. Deep roots carry on, because the ground a spade's depth down stays cool and damp long after the surface has cracked.</p>
        <h2>Shade, mulch and patience</h2>
        <p>Bare soil loses water fast. A layer of mulch, five centimetres of compost, bark or even grass cuttings, slows evaporation and keeps the ground cool. Put it down after a good soaking, never on dry soil, or it will keep the rain out as well as the water in.</p>
        <ul>
        <li>Mulch around plants, not against their stems. A collar of damp mulch rots the bark and lets disease in.</li>
        <li>Rig temporary shade for young plants. An old sheet on canes through the hottest hours can save a row of seedlings.</li>
        <li>Stop feeding in a drought. Fertiliser pushes soft new growth that the plant cannot keep alive without water.</li>
        <li>Let the lawn go brown. Grass is tougher than it looks, and it greens again within a fortnight of the first rain.</li>
        </ul>
        <p>Patience is the last tool and the hardest to use. A wilting plant at four in the afternoon is often only resting, and it lifts again by evening without help. Water it then and its roots learn nothing. Look again at dusk, and water only what is still drooping.</p>
        <p>When the rain finally comes, it rarely comes gently. The first storms after a drought run off hard ground instead of soaking in. Loosen the surface with a fork before the forecast rain, leave the mulch where it is, and the garden drinks what falls. By autumn the plants that came through are stronger for it, with roots that will see them through the next dry year as well.</p>
        <p>None of this is new. Gardeners in hot countries have done these things for centuries, and most of them cost nothing but attention. The hard part is giving up habits that feel kind to plants but leave them weaker when the heat comes back, and trusting the soil to hold what the sky gave it.</p>
        <p>A garden that has been through one drought is easier to keep through the next. Its gardener knows which beds dry first, which plants sulk and recover, and which ones were never worth the water. Write those things down in the autumn, while they are still fresh, and plant for them in the spring.</p>
        </article></body></html>
        """

    /// Everything a control said in minutes on this journey's screens.
    private var minutes: Set<String> = []
    /// What the top bar said about time left, in order.
    private var topBar: [String] = []
    /// Each contents title read off the screen: whole, broken or unread.
    private var titles: [String: String] = [:]
    /// Each contents summary whose end was read off the screen: full, cut
    /// short, or unclear.
    private var summaries: [String: String] = [:]
    /// Each time she opened the contents from More: whether the menu opened
    /// at the first tap.
    private var moreTaps: [String] = []
    /// What Apple's audit flagged on each screen: its kind, then the element.
    private var auditIssues: [String: [String]] = [:]
    /// Where each of Settings' two lines on what goes to ChatGPT first came
    /// on screen.
    private var whatGoes: [String: String] = [:]
    /// Each time a sheet's grabber sat over words, by the tree.
    private var grabberOverlaps: [String] = []
    private var displayFrame: CGRect?

    /// The screen, asked of the app once. Each ask is a query that takes a
    /// fifth of a second, too slow for every element of a long page.
    @MainActor
    private var display: CGRect {
        if let displayFrame { return displayFrame }
        let frame = app.frame
        if !frame.isEmpty { displayFrame = frame }
        return frame
    }

    // MARK: Journeys

    /// The three first-run pages, then the library they lead to.
    @MainActor
    func test1FirstRunPages() throws {
        inDarkMode()
        launchAsNewInstall(Self.largestText + Self.herSize + Self.inSkim + Self.dusk)

        print("EVE STEP her reading size, as a new install sets it at the largest text size: \(Self.herSize[1])")
        let start = button("Continue")
        XCTAssertTrue(start.waitForExistence(timeout: 20), "The first page never showed Continue")
        sleep(3) // The demo fades in and starts changing lenses.
        shot("first run, page 1, what Spine does")
        look("first-run page 1")
        checkDemo()
        checkFirstRunPage(1, button: start, named: "Continue", top: start, ending: "Spine brings them forward")
        guard reach(start, on: "first-run page 1") else { return }
        start.tap()

        let notNow = button("Not now")
        XCTAssertTrue(notNow.waitForExistence(timeout: 10), "The ChatGPT page never showed")
        sleep(2)
        shot("first run, page 2, ChatGPT")
        look("first-run page 2")
        checkFirstRunPictures()
        checkSignInPadding()
        checkFirstRunPage(2, button: notNow, named: "Not now", top: button("Continue with ChatGPT"), ending: "Reading counts toward")
        guard reach(notNow, on: "first-run page 2") else { return }
        notNow.tap()

        let startReading = button("Start reading")
        XCTAssertTrue(startReading.waitForExistence(timeout: 10), "The page about sending articles never showed")
        sleep(2)
        shot("first run, page 3, sending Spine an article")
        look("first-run page 3")
        checkFirstRunPage(3, button: startReading, named: "Start reading", top: startReading, ending: "Scroll the row of apps")
        guard reach(startReading, on: "first-run page 3") else { return }
        startReading.tap()

        let sample = text("Self-Reliance")
        let library = sample.waitForExistence(timeout: 15)
        XCTAssertTrue(library, "The library never showed after the first-run pages")
        print("EVE CHECK first run can be passed at the largest text size: \(library ? "HOLDS, all three pages were passed and the library showed" : "FAILS, the library never showed after page 3")")
        sleep(2)
        shot("first run, the library it leads to")
        inspect("library after the first run")
        names("library after the first run")
        backToLight()
    }

    /// The library, then Settings from top to bottom.
    @MainActor
    func test2LibraryAndSettings() throws {
        inDarkMode()
        launchAsNewInstall(Self.largestText + Self.herSize + Self.onboarded + Self.inSkim + Self.dusk)

        let sample = text("Self-Reliance")
        XCTAssertTrue(sample.waitForExistence(timeout: 20), "The library has no sample essay")
        sleep(2)
        shot("library")
        look("library")
        checkRowMarks()
        pageDown("library", most: 4)

        let settings = button("Settings")
        guard settings.waitForExistence(timeout: 10), reach(settings, on: "the library") else {
            print("EVE STEP the library has no Settings button:\n\(app.debugDescription)")
            return
        }
        settings.tap()
        waitFor("Who reads")
        sleep(2)
        shot("Settings")
        look("Settings")
        // Two steppers in the middle, looked at as they scroll past.
        var skip = false
        var size = false
        var screens = 0
        pageDown("Settings", most: 18) {
            if !skip { skip = self.checkSkipStepper() }
            if !size { size = self.checkSizeStepper() }
            self.noteWhatGoes(on: screens == 0 ? "Settings" : "Settings, \(screens) down")
            screens += 1
        }
        if !skip { print("EVE CHECK Settings keeps “Skip pieces under” whole: CANNOT TELL, the stepper was never wholly on screen") }
        if !size { print("EVE CHECK reading text grows past 30 points, in Settings: CANNOT TELL, the Text size stepper was never wholly on screen") }
        checkSaysOnceWhatGoes()
        look("Settings, at the bottom")
        checkDoneGrows()

        let done = button("Done")
        if done.exists, reach(done, on: "Settings") {
            done.tap()
            sleep(1)
            checkSettingsClosed()
        } else {
            shot("Settings, no Done to tap")
            print("EVE CHECK Done closes Settings: FAILS, Settings has no Done she can tap")
        }
        backToLight()
    }

    /// The sample essay in each of the four lenses, at the top and a little
    /// way down.
    @MainActor
    func test3SampleInEachLens() throws {
        inDarkMode()
        launchAsNewInstall(Self.largestText + Self.herSize + Self.onboarded + Self.inSkim + Self.dusk)
        guard openSample() else { return }

        shot("sample in Skim, where a new reader starts")
        look("reader in Skim")
        checkTimeLeftHidden()
        checkMore("the reader in Skim")
        checkTitleWhole()
        checkHead()
        readDown("sample in Skim") {
            self.checkFade("Skim")
            self.noteTimeLeft("half a screen down in Skim")
        }

        for lens in ["Read", "Supercut", "Outline"] {
            let segment = button(lens)
            if !segment.exists {
                // The lenses hide while the page moves down; a small pull up shows them.
                drag(from: 0.45, to: 0.6)
                sleep(1)
            }
            guard segment.waitForExistence(timeout: 10), reach(segment, on: "the lens bar") else {
                XCTFail("The lens bar has no \(lens) to tap")
                print("EVE STEP no \(lens) in the lens bar:\n\(app.debugDescription)")
                break
            }
            segment.tap()
            sleep(3)
            shot("sample in \(lens)")
            // Read is the plain page Skim's audit has seen; the other two dim
            // and fold text, so their contrast is checked too.
            look("reader in \(lens)", audit: lens == "Read" ? nil : .contrast)
            readDown("sample in \(lens)") {
                if lens == "Read" { self.checkFade("Read") }
            }
        }

        // Back to Skim, so the journeys after this one start where a new reader does.
        let skim = button("Skim")
        if skim.exists, skim.isHittable {
            skim.tap()
            sleep(1)
        }
        checkMinutes()
        backToLight()
    }

    /// The reader's appearance sheet, then its reading notes.
    @MainActor
    func test4AppearanceAndNotes() throws {
        inDarkMode()
        launchAsNewInstall(Self.largestText + Self.herSize + Self.onboarded + Self.inSkim + Self.dusk)
        guard openSample() else { return }

        let appearance = button("Appearance")
        if appearance.waitForExistence(timeout: 10), reach(appearance, on: "the reader's top bar") {
            appearance.tap()
            let auto = button("Auto theme")
            if auto.waitForExistence(timeout: 10) {
                sleep(2)
                shot("appearance sheet")
                look("appearance sheet")
                checkThemeNames()
                checkPageLiveBehindSheet()
                // Closed the way a person does, by pulling it down from its top edge.
                pullDown(above: auto)
                if auto.exists { pullDown(above: auto) }
                XCTAssertTrue(auto.waitForNonExistence(timeout: 5), "The appearance sheet didn't close when pulled down")
                shot("appearance sheet closed")
                // Open again, for the fonts, size and spacing further down it.
                checkTypeChoices(opening: appearance)
            } else {
                shot("appearance sheet never opened")
                XCTFail("The appearance sheet never opened")
                print("EVE STEP no appearance sheet:\n\(app.debugDescription)")
            }
        } else {
            print("EVE STEP no Appearance button:\n\(app.debugDescription)")
        }

        let notes = button("Reading notes")
        if notes.waitForExistence(timeout: 10), reach(notes, on: "the reader's top bar") {
            notes.tap()
            waitFor("Reading ideas")
            sleep(2)
            shot("reading notes")
            look("reading notes")
            checkNotesContrast("at the sheet's first height")
            // At this text size they should open full height already, and
            // a pull up would only scroll them.
            if !checkNotesFullHeight() {
                drag(from: 0.7, to: 0.15) // Pulls the sheet up to its full height.
                sleep(2)
            }
            shot("reading notes, pulled up")
            checkNotesContrast("pulled up to full height")
            pageDown("reading notes", most: 5)
            inspect("reading notes, at the end")
            names("reading notes, at the end")
            // Watched by its grabber: the page further down has its own
            // “Reading ideas from…”, which outlives the sheet.
            if button("Sheet Grabber").exists {
                closeSheet(showing: button("Sheet Grabber"), called: "The reading notes")
            } else {
                // A sheet with one height may show no grabber: pulled down
                // from its top edge instead, watched by its first switch.
                let toggle = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", "Accent the key sentences")).firstMatch
                for _ in 1...2 where toggle.exists {
                    let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.09))
                    from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)),
                               withVelocity: .fast, thenHoldForDuration: 0)
                    _ = toggle.waitForNonExistence(timeout: 4)
                }
                print("EVE STEP the reading notes show no grabber; pulled down from their top edge, they \(toggle.exists ? "stayed open" : "closed")")
            }
            shot("reading notes closed")
        } else {
            print("EVE STEP no Reading notes button:\n\(app.debugDescription)")
        }
        reportGrabber("the appearance sheet and the reading notes")
        backToLight()
    }

    /// The contents, opened from the reader's More menu.
    @MainActor
    func test5Contents() throws {
        inDarkMode()
        launchAsNewInstall(Self.largestText + Self.herSize + Self.onboarded + Self.inSkim + Self.dusk)
        guard openSample() else { return }

        let more = button("More")
        guard more.waitForExistence(timeout: 10), reach(more, on: "the reader's top bar") else {
            print("EVE STEP no More button:\n\(app.debugDescription)")
            return
        }
        more.tap()
        let contents = menuItem("Contents")
        guard contents.exists else {
            shot("More menu without Contents")
            XCTFail("More has no Contents")
            return
        }
        sleep(1)
        shot("More menu")
        inspect("More menu")
        names("the More menu")
        checkMenuWhole()
        guard reach(contents, on: "the More menu") else { return }
        contents.tap()
        sleep(3)
        shot("contents sheet")
        look("contents sheet")
        checkChapterMarks()
        checkSummaryHeights()
        // The first title, which pulling the sheet up scrolls away.
        readChapters()
        drag(from: 0.7, to: 0.15) // Pulls the sheet up to its full height.
        sleep(2)
        shot("contents sheet, pulled up")
        // Every chapter's title, and the end of each summary, read off the
        // screen as they pass.
        pageDown("contents sheet", most: 20) { self.readChapters() }
        reportChapters()
        inspect("contents sheet, at the end")
        names("contents sheet, at the end")
        reportGrabber("the contents")
        // Its title has scrolled away by now; the grabber is still there to watch.
        closeSheet(showing: button("Sheet Grabber"), called: "The contents")
        backToLight()
    }

    /// Further in. Another Emerson essay waits in her library, so the sample
    /// ends on an Up next card. She goes to chapter 7 from the contents,
    /// where a numbered passage opens the chapter, and opens the contents
    /// again there. She changes lens there in turn, then back to Read, where
    /// she chooses chapter 7 again and changes to Outline. She goes back to
    /// her library and returns, then reads to the end in Outline and goes on
    /// to the next essay.
    @MainActor
    func test6ReadingFurtherIn() throws {
        inDarkMode()
        launchAsNewInstall(Self.largestText + Self.herSize + Self.onboarded + Self.inSkim + Self.dusk + ["-SpineAdd", Self.nextPiece])
        let next = waitForNextPiece()
        guard openSample() else { return }
        shot("sample, before going further in")
        guard let passage = goToChapterSeven() else { return }
        // While she's sure to be in chapter 7: in run 1 of the final check a
        // change of lens had taken her to the last chapter by the time the
        // contents opened.
        checkContentsOpenAtHerChapter()
        changeLenses(at: passage)
        print("EVE STEP More, each time she opened the contents: \(moreTaps.joined(separator: "; "))")
        guard leaveAndComeBack(passage) else { return }
        readToTheEnd(next: next)
        if let next { goOnTo(next) }
        // Test 3's screens may have nothing 1 minute long; Outline's top bar
        // here said “1 minute left” in run 1 of this re-check.
        checkMinutes()
        backToLight()
    }

    /// The contents at the four accessibility text sizes below hers, each
    /// opened from More halfway through the essay. At every accessibility
    /// size a chapter can be taller than the sheet, so the contents should
    /// open with the current chapter's heading at the top, as test 6 checks
    /// at the largest size.
    @MainActor
    func test7ContentsAtTheOtherAccessibilitySizes() throws {
        inDarkMode()
        var results: [String] = []
        for (index, size) in Self.smallerAccessibilitySizes.enumerated() {
            let reading = Self.readingSize(size.1)
            let arguments = ["-UIPreferredContentSizeCategoryName", size.1, "-SpineSize", String(reading)]
                + Self.onboarded + Self.inSkim + Self.dusk + ["-SpineOpen", "first", "-SpineScroll", "0.55"]
            // A new install the first time, then the same library at the next size.
            if index == 0 { launchAsNewInstall(arguments) } else { launch(arguments, reset: false) }
            let check = "at \(size.0) the contents open with the current chapter's heading at the top"
            guard button("Skim").waitForExistence(timeout: 20) else {
                shot("\(size.0), the sample never opened")
                print("EVE CHECK \(check): CANNOT TELL, the sample never opened")
                results.append("\(size.0) CANNOT TELL")
                continue
            }
            sleep(2) // The page goes halfway down 600 ms after it opens.
            let page = topOfPage(pageElements())
            guard openContents("at \(size.0)") else {
                print("EVE CHECK \(check): CANNOT TELL, the contents didn't open")
                results.append("\(size.0) CANNOT TELL")
                continue
            }
            shot("contents at \(size.0), opened halfway through the essay")
            let verdict = currentChapterAtTop()
            print("EVE CHECK \(check): \(verdict). Reading size \(reading); on the page before, at the top: \(Self.describe(page))")
            results.append("\(size.0) \(verdict.prefix { $0 != "," && $0 != "." })")
        }
        let held = results.filter { $0.hasSuffix("HOLDS") }.count
        let verdict = held == results.count ? "HOLDS" : held > 0 ? "PARTLY" : results.allSatisfy { $0.hasSuffix("CANNOT TELL") } ? "CANNOT TELL" : "FAILS"
        print("EVE CHECK at AX1 to AX4 the contents open with the current chapter's heading at the top: \(verdict), \(results.joined(separator: "; "))")
        backToLight()
    }

    /// A piece with bulleted lists, which the test serves itself, read
    /// signed in to ChatGPT (the stand-in), so every lens has notes. With a
    /// bullet at the top of the page in Read, she changes to Supercut, Skim,
    /// Outline and back to Read. The bullet should stay at the top, or, in
    /// Outline, its section's heading or note should take its place.
    @MainActor
    func test8ABulletAtTheTop() throws {
        inDarkMode()
        themeBackToAuto(signedOut: true)
        let check = "changing lens at the largest reading size with a bullet at the top keeps it there and never marks the piece finished"
        guard let server = Self.gardenServer else {
            XCTFail("The test couldn't serve its page with bulleted lists")
            print("EVE CHECK \(check): CANNOT TELL, the test couldn't serve its page")
            return
        }
        let address = "http://127.0.0.1:\(server.port)/garden.html"
        launchAsNewInstall(Self.largestText + Self.herSize + Self.onboarded + Self.inSkim + Self.dusk + ["-SpineAdd", address])
        // Its title shows in the library once Spine has found the piece.
        let piece = text(Self.gardenTitle)
        guard piece.waitForExistence(timeout: 60) else {
            shot("library, the piece with bullets never found")
            print("EVE CHECK \(check): CANNOT TELL, the library never showed “\(Self.gardenTitle)”:\n\(app.debugDescription)")
            return
        }
        sleep(1)
        shot("library, with the piece with bullets")
        guard reach(piece, on: "the library") else { return }
        piece.tap()
        let card = app.staticTexts["Let ChatGPT read this with you"]
        guard card.waitForExistence(timeout: 60) else {
            shot("the piece with bullets, no ChatGPT card")
            print("EVE CHECK \(check): CANNOT TELL, the piece never showed the card that signs in to ChatGPT:\n\(app.debugDescription)")
            return
        }
        sleep(1)
        shot("the piece with bullets, signed out")
        guard signIn() else {
            print("EVE CHECK \(check): CANNOT TELL, signing in to ChatGPT didn't finish")
            return
        }
        guard notesReady() else {
            print("EVE CHECK \(check): CANNOT TELL, the lenses never got their notes")
            return
        }
        let read = button("Read")
        if !(read.exists && read.isHittable) {
            drag(from: 0.45, to: 0.55) // A small pull up shows the lenses.
            sleep(1)
        }
        guard read.exists, read.isHittable else {
            XCTFail("No Read lens to tap on the piece with bullets")
            return
        }
        read.tap()
        sleep(2)
        guard bringBulletToTheTop() else {
            print("EVE CHECK \(check): CANNOT TELL, the bullet “\(Self.bullet)…” never came to the top of the page")
            return
        }
        var changes: [LensChange] = []
        for lens in ["Supercut", "Skim", "Outline", "Read"] {
            changes.append(changeLens(to: lens, shot: "a bullet at the top, changed to \(lens)", place: "its section", under: "its section",
                                      ours: Self.inGardenSection, stands: Self.standsForGardenSection))
        }
        // Back from Outline without scrolling is known to land on the
        // section's first words, not the passage left (known-final.txt).
        let back = changes.last
        let early = changes.dropLast()
        let lost = early.filter(\.lost).count
        let moved = early.filter { $0.moved && !$0.lost }.count
        let finished = changes.contains(where: \.finished)
        var verdict = finished ? "FAILS, the top bar said Finished"
            : lost > 0 ? "FAILS, \(lost) of 3 changes lost the bullet"
            : moved > 0 ? "PARTLY, \(moved) of 3 changes moved the words at the top by more than 60 points"
            : "HOLDS, Supercut, Skim and Outline each kept the bullet at the top, or its section in Outline"
        if let back, !back.held {
            verdict += "; back to Read from Outline \(back.lost ? "lost it" : "moved it"), as known for going to Outline and straight back"
        }
        print("EVE CHECK \(check): \(verdict). \(changes.map(\.line).joined(separator: " | ")). The top bar: \(topBar.joined(separator: "; "))")
        checkNoLeftoverCard()
        backToLight()
    }

    /// In run 2 of this check, after Outline and back to Read, a faint frame
    /// with rounded corners stayed at the page's sides around the section's
    /// heading (03598A42): where Outline's note card had been, 8 points in
    /// from each edge, outside the column of words. Each side's band against
    /// the page's own margin, now and 5 seconds later.
    @MainActor
    private func checkNoLeftoverCard() {
        let check = "after Outline and back to Read, no frame of Outline's note card stays at the page's sides"
        func look(_ name: String) -> (line: String, frame: Bool)? {
            let screenshot = XCUIScreen.main.screenshot()
            shot(name)
            let top = Self.pageTop + 10
            let tall: CGFloat = 200
            let sides = [
                (band: CGRect(x: 10, y: top, width: 9, height: tall), page: CGRect(x: 1, y: top, width: 4, height: tall)),
                (band: CGRect(x: display.width - 19, y: top, width: 9, height: tall), page: CGRect(x: display.width - 5, y: top, width: 4, height: tall)),
            ]
            var parts: [String] = []
            var lighter = 0
            for side in sides {
                guard let band = brightness(side.band, of: screenshot), let page = brightness(side.page, of: screenshot) else { return nil }
                if band - page >= 4 { lighter += 1 }
                parts.append("\(Int(band.rounded())) against the margin's \(Int(page.rounded()))")
            }
            return ("the left band's brightness \(parts[0]), the right's \(parts[1])", lighter == sides.count)
        }
        guard let now = look("a bullet at the top, back in Read, its sides") else {
            print("EVE CHECK \(check): CANNOT TELL, the screenshot couldn't be measured")
            return
        }
        sleep(5)
        guard let later = look("a bullet at the top, back in Read, 5 seconds later") else {
            print("EVE CHECK \(check): CANNOT TELL, the second screenshot couldn't be measured")
            return
        }
        let verdict = !now.frame && !later.frame ? "HOLDS"
            : now.frame && !later.frame ? "PARTLY, a frame showed and was gone 5 seconds later"
            : "FAILS, a frame lighter than the page shows at both sides\(now.frame && later.frame ? " and was still there 5 seconds later" : " 5 seconds on")"
        print("EVE CHECK \(check): \(verdict). Just after: \(now.line). 5 seconds later: \(later.line)")
    }

    /// The average brightness, 0 to 255, of a part of a screenshot.
    @MainActor
    private func brightness(_ frame: CGRect, of screenshot: XCUIScreenshot) -> Double? {
        guard let image = crop(frame, of: screenshot), let pixels = rgba(image) else { return nil }
        var sum = 0
        var count = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            sum += Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])
            count += 3
        }
        return count > 0 ? Double(sum) / Double(count) : nil
    }

    // MARK: Steps

    /// After the last of Eve's journeys, the theme goes back to Auto, the lens
    /// to Skim and the reading size to 19, as a new install has them at the
    /// usual text size, for the tests after hers. A reset keeps all three: in
    /// run 1 of the final check the smoke journey's sample opened in Outline,
    /// the lens she left, and its words weren't found. After she signed in,
    /// a reset signs her out too, so no later launch takes the stand-in's
    /// sign-in to OpenAI; it empties the library for that launch only.
    /// Only test 8 sets it: tests run in name order, every test of hers sets
    /// its theme, lens and size at launch, and each relaunch here cost about
    /// 6 seconds of a run that reached CI's 45-minute limit.
    @MainActor
    private func themeBackToAuto(signedOut: Bool = false) {
        addTeardownBlock { @MainActor in
            let spine = XCUIApplication()
            let server = "http://127.0.0.1:\(Journey.StandIn.normal.rawValue)"
            let reset = ["-SpineReset", "YES", "-SpineOpenAIIssuer", server, "-SpineOpenAIAPI", "\(server)/v1"]
            spine.launchArguments = (signedOut ? reset : []) + ComfortJourney.autoTheme + ComfortJourney.inSkim + ["-SpineSize", "19"]
            spine.launch()
            spine.terminate()
        }
    }

    /// Dark mode for this journey, and light again after it even if it stops
    /// early, for the journeys that follow.
    @MainActor
    private func inDarkMode() {
        XCUIDevice.shared.appearance = .dark
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
        sleep(1)
    }

    @MainActor
    private func backToLight() {
        XCUIDevice.shared.appearance = .light
    }

    /// The sample essay, opened from the library, with its lenses showing.
    @MainActor
    private func openSample() -> Bool {
        let sample = text("Self-Reliance")
        guard sample.waitForExistence(timeout: 20) else {
            shot("library without the sample")
            XCTFail("The library has no sample essay")
            return false
        }
        guard reach(sample, on: "the library") else { return false }
        sample.tap()
        let skim = button("Skim")
        guard skim.waitForExistence(timeout: 20) else {
            shot("sample never opened")
            XCTFail("The reader never showed its lenses")
            print("EVE STEP the reader without its lenses:\n\(app.debugDescription)")
            return false
        }
        sleep(3)
        return true
    }

    /// Whether a person can tap the element where it is. If they can't, they
    /// try to scroll to it, as a person would, before giving up.
    @MainActor
    private func reach(_ element: XCUIElement, on screen: String) -> Bool {
        guard element.exists else {
            shot("\(screen), nothing to tap")
            XCTFail("On \(screen), the element to tap isn't there")
            return false
        }
        if element.isHittable { return true }
        let name = element.label
        print("EVE STEP \(screen): “\(name)” can't be tapped where it is, \(element.frame) on a \(app.frame.size) screen")
        shot("\(screen), \(name) out of reach")
        drag(from: 0.7, to: 0.3)
        sleep(1)
        if element.isHittable {
            print("EVE STEP \(screen): “\(name)” came into reach after scrolling, at \(element.frame)")
            shot("\(screen), \(name) after scrolling")
            return true
        }
        shot("\(screen), \(name) still out of reach after trying to scroll")
        XCTFail("On \(screen), “\(name)” is at \(element.frame), off the \(app.frame.size) screen, and nothing scrolls to it")
        return false
    }

    /// A steady drag between two heights, as shares of the screen, held at the
    /// end so nothing flings on.
    @MainActor
    private func drag(from start: CGFloat, to end: CGFloat) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: start))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: end))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: XCUIGestureVelocity(rawValue: 900), thenHoldForDuration: 0.3)
    }

    /// A steady drag between two heights in points, held at the end.
    @MainActor
    private func dragAt(from start: CGFloat, to end: CGFloat, velocity: CGFloat = 900, hold: TimeInterval = 0.3) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let from = origin.withOffset(CGVector(dx: display.width / 2, dy: start))
        let to = origin.withOffset(CGVector(dx: display.width / 2, dy: end))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: XCUIGestureVelocity(rawValue: velocity), thenHoldForDuration: hold)
    }

    /// Down a screen at a time, with a screenshot of each, until the screen
    /// stops moving. `each` looks at the first screen and every one after.
    @MainActor
    private func pageDown(_ screen: String, most: Int, each: () -> Void = {}) {
        var before = XCUIScreen.main.screenshot().pngRepresentation
        each()
        for page in 1...most {
            drag(from: 0.8, to: 0.25)
            Thread.sleep(forTimeInterval: 1.5)
            let after = XCUIScreen.main.screenshot().pngRepresentation
            if after == before {
                print("EVE STEP \(screen): the end, \(page - 1) screens down")
                return
            }
            before = after
            shot("\(screen), \(page) down")
            each()
        }
        print("EVE STEP \(screen): still more after \(most) screens down")
    }

    /// About half a screen down the page and a look, then most of the way back
    /// up, which shows the lenses again. Never back past the top: pulling down
    /// there takes the reader away, back to the library. `there` looks at the
    /// page half a screen down.
    @MainActor
    private func readDown(_ name: String, there: () -> Void = {}) {
        let before = XCUIScreen.main.screenshot().pngRepresentation
        drag(from: 0.68, to: 0.22)
        sleep(2)
        shot("\(name), half a screen down")
        guard XCUIScreen.main.screenshot().pngRepresentation != before else {
            print("EVE STEP \(name): the page didn't move")
            return
        }
        there()
        drag(from: 0.3, to: 0.7)
        sleep(2)
    }

    /// Pulls a sheet down by its top edge, just above the element at its top.
    @MainActor
    private func pullDown(above element: XCUIElement) {
        let height = app.frame.height
        let top = element.exists ? max(element.frame.minY - 12, 0) / height : 0.66
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: top))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
        sleep(2)
    }

    /// Pulls a sheet down by its grabber until the element in it leaves the
    /// screen, with a look after each pull. It stops once the element can't be
    /// touched: one more pull would land on the page and, at its top, take
    /// the reader away. Then it checks that the sheet left what VoiceOver
    /// reads too, not just the screen.
    @MainActor
    private func closeSheet(showing element: XCUIElement, called name: String) {
        for pull in 1...3 where element.exists && element.isHittable {
            let grabber = button("Sheet Grabber")
            let onGrabber = grabber.exists && grabber.isHittable
            // Without a grabber, only one pull from inside the sheet.
            guard onGrabber || pull == 1 else { break }
            let from = onGrabber
                ? grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                : app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
            _ = element.waitForNonExistence(timeout: 4)
            shot("\(name.lowercased()), after pull \(pull) down")
        }
        guard element.exists else { return }
        if element.isHittable {
            XCTFail("\(name) didn't close when pulled down by its grabber")
            return
        }
        print("EVE STEP \(name) left the screen, but “\(element.label)” is still in the accessibility tree at \(element.frame)")
        inspect("reader after \(name.lowercased()) closed")
        let gone = element.waitForNonExistence(timeout: 15)
        print("EVE STEP \(name): “\(element.label)” \(gone ? "had left" : "was still there") 15 seconds later")
        shot("\(name.lowercased()), 15 seconds after closing")
        XCTAssertTrue(gone, "\(name) left the screen but stayed in the accessibility tree")
    }

    @MainActor
    private func button(_ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    @MainActor
    private func exactly(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    @MainActor
    private func text(_ words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", words)).firstMatch
    }

    /// A menu's item, whichever kind of element iOS makes it.
    @MainActor
    private func menuItem(_ label: String) -> XCUIElement {
        let item = button(label)
        if item.waitForExistence(timeout: 5) { return item }
        print("EVE STEP no button “\(label)” in the menu:\n\(app.debugDescription)")
        let any = exactly(label)
        _ = any.waitForExistence(timeout: 2)
        return any
    }

    /// Whether a frame lies wholly on screen, below `top` and above the home
    /// indicator.
    @MainActor
    private func wholly(_ frame: CGRect, below top: CGFloat = 54) -> Bool {
        !frame.isEmpty && frame.minY >= top && frame.maxY <= display.height - 16
            && frame.minX >= -1 && frame.maxX <= display.width + 1
    }

    /// The top of what an open sheet shows, just below its grabber, or the
    /// status bar's foot without one.
    @MainActor
    private func sheetTop() -> CGFloat {
        let grabber = button("Sheet Grabber")
        return grabber.exists ? max(grabber.frame.maxY, 54) : 54
    }

    /// The part of a frame on screen, below the status bar and above the home
    /// indicator.
    @MainActor
    private func onScreen(_ frame: CGRect) -> CGRect {
        frame.intersection(CGRect(x: 0, y: 54, width: display.width, height: display.height - 70))
    }

    // MARK: Checks of what Eve found on 8 December

    /// The first page's demo, as VoiceOver finds it. On 8 December its lens
    /// bar was four buttons that did nothing, and its page's words were read
    /// out too. It should be one described picture, with the buttons inside
    /// it, where VoiceOver doesn't go.
    @MainActor
    private func checkDemo() {
        guard let root = try? app.snapshot() else {
            print("EVE CHECK the demo is one described picture to VoiceOver: CANNOT TELL, no snapshot")
            return
        }
        var picture: CGRect?
        var kind = ""
        var inside = 0
        var outside: [String] = []
        func visit(_ node: any XCUIElementSnapshot, inDemo: Bool) {
            let isDemo = node.label == Self.demo
            if isDemo {
                picture = node.frame
                kind = Self.typeName(node.elementType)
            }
            let within = inDemo || isDemo
            if node.elementType == .button, Self.lenses.contains(node.label) {
                if within { inside += 1 } else { outside.append(node.label) }
            }
            for child in node.children { visit(child, inDemo: within) }
        }
        visit(root, inDemo: false)
        let verdict: String
        if let picture, outside.isEmpty {
            verdict = "GONE, the demo is one \(kind) element, “\(Self.demo)”, at \(Self.place(picture)), with its \(inside) lens buttons inside it, where VoiceOver doesn't go (VoiceOver itself isn't run)"
        } else if picture == nil {
            verdict = "STILL THERE, no element describes the demo, and \(outside.count) lens buttons stand on their own: \(outside.joined(separator: ", "))"
        } else {
            verdict = "STILL THERE, the demo is described, but \(outside.count) lens buttons stand outside it: \(outside.joined(separator: ", "))"
        }
        print("EVE CHECK the demo is one described picture to VoiceOver: \(verdict)")
    }

    /// Whether a first-run page lets Eve read to its end and go on. On 8
    /// December page 1 was taller than the screen and didn't scroll: its
    /// Continue sat below the bottom edge and its wordmark above the top.
    @MainActor
    private func checkFirstRunPage(_ number: Int, button: XCUIElement, named name: String, top: XCUIElement, ending: String) {
        let check = "first run can be passed at the largest text size, page \(number)"
        guard button.exists else {
            print("EVE CHECK \(check): STILL THERE, “\(name)” isn't there")
            return
        }
        let screen = app.frame
        let frame = button.frame
        let tappable = button.isHittable
        let highest = highestTop()
        let buttons = top.exists ? min(top.frame.minY, frame.minY) : frame.minY
        let last = text(ending)
        func shown() -> Bool {
            last.exists && last.frame.maxY <= min(buttons + 1, screen.height - 16) && last.frame.maxY > 80
        }
        // Eve reads to the end of the page before going on.
        var drags = 0
        while !shown(), drags < 8 {
            drag(from: max(0.35, (buttons - 40) / screen.height), to: 0.12)
            drags += 1
            sleep(1)
            shot("first run, page \(number), \(drags) down")
        }
        let end = shown()
        let still = button.isHittable
        let clear = (highest ?? -1) >= 50
        let verdict = !(tappable || still) ? "STILL THERE" : end && clear ? "GONE" : "PARTLY"
        let highestY = highest.map { String(Int($0)) } ?? "?"
        print("EVE CHECK \(check): \(verdict). “\(name)” is at \(Self.place(frame)) on the \(Int(screen.width))x\(Int(screen.height)) screen and \(tappable ? "can" : "can't") be tapped as the page opens. The highest words or picture start at y=\(highestY)\(clear ? ", below the clock" : ", under the clock or above the screen"). The last words, “\(ending)…”, \(end ? "came into view above the buttons after \(drags) drag\(drags == 1 ? "" : "s")" : "never came into view above the buttons in \(drags) drags"), and then “\(name)” \(still ? "could" : "couldn't") be tapped")
    }

    /// The top of the highest word or picture on screen, outside any page.
    @MainActor
    private func highestTop() -> CGFloat? {
        guard let root = try? app.snapshot() else { return nil }
        var top: CGFloat?
        func visit(_ node: any XCUIElementSnapshot, inPage: Bool) {
            let page = inPage || node.elementType == .webView
            if !page, node.elementType == .staticText || node.elementType == .image, !node.frame.isEmpty {
                top = min(top ?? node.frame.minY, node.frame.minY)
            }
            for child in node.children { visit(child, inPage: page) }
        }
        visit(root, inPage: false)
        return top
    }

    /// Settings' “Skip pieces under”, once it's wholly on screen. On 8
    /// December it read “Skip / piec / es / un- / der” beside “500 / word /
    /// s”, squeezed by the − and +. Says nothing and returns false until it's
    /// on screen.
    @MainActor
    private func checkSkipStepper() -> Bool {
        let stepper = app.steppers.matching(NSPredicate(format: "label BEGINSWITH %@", "Skip pieces under")).firstMatch
        let label = app.staticTexts.matching(NSPredicate(format: "label == %@", "Skip pieces under")).firstMatch
        let bar = app.navigationBars.firstMatch
        let below = bar.exists ? bar.frame.maxY : 132
        bringUp(stepper, below: below)
        guard stepper.exists, label.exists, wholly(stepper.frame, below: below), wholly(label.frame, below: below) else { return false }
        // The value beside or under the label, not some other count of words.
        let values = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@ OR label == %@", " words", "Never skip")).allElementsBoundByIndex
        let value = values.min { Self.distance($0.frame, label.frame) < Self.distance($1.frame, label.frame) } ?? label
        let minus = stepper.buttons["Decrement"]
        let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: Self.largest)
        let needs = ["Skip", "pieces", "under"].map { Self.width($0, body) }.max() ?? 0
        let frame = label.frame
        let found = value.label != label.label
        let whole = frame.width + 3 >= needs
        let stacked = found && value.frame.minY >= frame.maxY - 4
        let lowest = found ? max(value.frame.maxY, frame.maxY) : frame.maxY
        let beside = minus.exists && minus.frame.minX >= frame.maxX - 4 && minus.frame.minY < lowest
        shot("Settings, Skip pieces under")
        let words = found ? "Skip pieces under \(value.label)" : "Skip pieces under"
        let area = found ? frame.union(value.frame) : frame
        let read = wordsVerdict(area, holding: words, in: XCUIScreen.main.screenshot())
        let verdict = !whole || read.hasPrefix("STILL") ? "STILL THERE" : beside ? "PARTLY" : "GONE"
        print("EVE CHECK Settings keeps “Skip pieces under” whole: \(verdict). The label is \(Int(frame.width)) points wide at \(Self.place(frame)), and its widest word, “pieces”, needs \(Int(needs.rounded())) at Body's \(Int(body.pointSize)) points, so its words are \(whole ? "whole" : "broken"); the value “\(found ? value.label : "?")” is \(stacked ? "under the label" : "beside it"); the − and + are \(beside ? "still beside the label, at \(Self.place(minus.frame))" : "below it"). Read off the screen: \(read)")
        return true
    }

    /// Signed out, Settings said twice what goes to ChatGPT on 8 December:
    /// “Once you sign in, Spine sends OpenAI's ChatGPT the text of the
    /// articles you open, and nothing else.” and “Nothing goes to ChatGPT
    /// until you sign in.” Minor wording.
    private static let saysWhatGoes = ["Once you sign in, Spine sends", "Nothing goes to ChatGPT until you sign in"]

    /// Which of the two lines are on this screen of Settings.
    @MainActor
    private func noteWhatGoes(on screen: String) {
        for words in Self.saysWhatGoes where whatGoes[words] == nil {
            let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
            if line.exists, onScreen(line.frame).height > 20 { whatGoes[words] = screen }
        }
    }

    @MainActor
    private func checkSaysOnceWhatGoes() {
        let seen = Self.saysWhatGoes.filter { whatGoes[$0] != nil }
        let verdict = seen.count == 2 ? "STILL THERE (minor wording), she reads both"
            : seen.isEmpty ? "CANNOT TELL, neither line came on screen"
            : "GONE, only one came on screen as she paged down"
        let lines = Self.saysWhatGoes.map { words in "“\(words)…” \(whatGoes[words].map { "on the screenshot “\($0)”" } ?? "not on any screen")" }
        print("EVE CHECK signed out, Settings says once what goes to ChatGPT: \(verdict). \(lines.joined(separator: "; "))")
    }

    /// A sheet's grabber drew over the words scrolled under it in the
    /// contents, the notes and the appearance sheet on 8 December: iOS's own
    /// sheet, cosmetic. The tree sees it only where words sit beside the
    /// grabber, not where they pass under its glass, so the screenshots of
    /// each sheet carry the rest.
    @MainActor
    private func reportGrabber(_ sheets: String) {
        let verdict = grabberOverlaps.isEmpty
            ? "NOT IN THE TREE, which sees only words beside the grabber; see the screenshots of \(sheets)"
            : "STILL THERE (iOS's own sheet, cosmetic), by the tree on \(grabberOverlaps.count) screens: \(grabberOverlaps.joined(separator: "; "))"
        print("EVE CHECK a sheet's grabber stays clear of the words under it, in \(sheets): \(verdict)")
        grabberOverlaps = []
    }

    /// Short, slow drags that bring a row wholly into view when part of it
    /// shows, its foot under the screen's edge or its top under the bar, and
    /// the whole row fits. The page-down strides of Settings left “Skip
    /// pieces under” cut by the edge, then above the top, in run 1 of the
    /// final check, and the Text size stepper cut at every stop in run 1 of
    /// this re-check. A list runs on past a slow drag too (asked 30 points,
    /// it once moved 173), so up to three drags, each cut by the last one's
    /// run.
    @MainActor
    private func bringUp(_ element: XCUIElement, below top: CGFloat) {
        guard element.exists else { return }
        let start = element.frame
        let bottom = display.height - 16
        guard start.height < bottom - top - 24 else { return }
        var runOn: CGFloat = 0
        var drags = 0
        while drags < 3, element.exists {
            let frame = element.frame
            guard !wholly(frame, below: top) else { break }
            // How far the row must go up, or down when negative.
            let need: CGFloat
            if frame.minY >= top, frame.minY < bottom - 8, frame.maxY > bottom {
                need = min(frame.maxY - bottom + 28, frame.minY - top - 4)
            } else if frame.minY < top, frame.maxY > top + 8, frame.maxY <= bottom {
                need = -min(top - frame.minY + 28, bottom - frame.maxY - 4)
            } else {
                break
            }
            guard abs(need) > 8 else { break }
            let ask = max(abs(need) - runOn, 12)
            let from = display.height * (need > 0 ? 0.7 : 0.4)
            dragAt(from: from, to: need > 0 ? from - ask : from + ask, velocity: 300, hold: 0.5)
            sleep(1)
            drags += 1
            runOn = max((frame.minY - element.frame.minY) * (need > 0 ? 1 : -1) - ask, 0)
        }
        if drags > 0 {
            print("EVE STEP brought “\(element.label.prefix(30))” into view in \(drags) drags, from \(Self.place(start)) to \(Self.place(element.frame))")
        }
    }

    /// How far apart two frames are, by their centres.
    private static func distance(_ one: CGRect, _ other: CGRect) -> CGFloat {
        hypot(one.midX - other.midX, one.midY - other.midY)
    }

    /// The first whole number in what an element says, as text or a number.
    private static func number(_ said: Any?) -> Int? {
        if let count = said as? NSNumber { return count.intValue }
        guard let words = said as? String,
              let range = words.range(of: "[0-9]+", options: .regularExpression) else { return nil }
        return Int(words[range])
    }

    /// Settings' “Text size”, once it's wholly on screen. On 8 December its +
    /// was greyed out at 30 at this text size.
    @MainActor
    private func checkSizeStepper() -> Bool {
        let stepper = app.steppers.matching(NSPredicate(format: "label BEGINSWITH %@", "Text size")).firstMatch
        let bar = app.navigationBars.firstMatch
        bringUp(stepper, below: bar.exists ? bar.frame.maxY : 132)
        guard stepper.exists, wholly(stepper.frame, below: bar.exists ? bar.frame.maxY : 132) else { return false }
        let plus = stepper.buttons["Increment"]
        let size = Self.number(stepper.value) ?? Self.number(stepper.label) ?? 0
        shot("Settings, Text size")
        let verdict = size > 30 && plus.exists && plus.isEnabled ? "GONE" : "STILL THERE"
        print("EVE CHECK reading text grows past 30 points, in Settings: \(verdict), Text size is \(size) and its + is \(plus.exists ? (plus.isEnabled ? "enabled" : "greyed out") : "missing")")
        return true
    }

    /// The top bar's time left, before the title has scrolled away. On 8
    /// December it was a button VoiceOver could find but Eve couldn't see.
    @MainActor
    private func checkTimeLeftHidden() {
        let timeLeft = timeLeftButton()
        if timeLeft.exists {
            print("EVE CHECK the time left stays out of VoiceOver until it shows: STILL THERE, “\(timeLeft.label)” is in the accessibility tree at \(Self.place(timeLeft.frame)) at the top of the page, \(timeLeft.isHittable ? "tappable" : "not tappable")")
        } else {
            print("EVE CHECK the time left stays out of VoiceOver until it shows: GONE, at the top of the page no time-left button is in the accessibility tree")
        }
    }

    @MainActor
    private func timeLeftButton() -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label ENDSWITH %@ OR label == %@ OR label == %@",
                                         "left. Contents", "Finished. Contents", "End of preview. Contents")).firstMatch
    }

    /// What the top bar says about time left, as VoiceOver reads it.
    @MainActor
    @discardableResult
    private func noteTopBar(_ when: String) -> String {
        let timeLeft = timeLeftButton()
        let said = timeLeft.exists ? timeLeft.label : "nothing"
        if timeLeft.exists { minutes.insert(said) }
        topBar.append("\(when): \(said)")
        print("EVE STEP the top bar, \(when): \(said)")
        return said
    }

    @MainActor
    private func noteTimeLeft(_ when: String) {
        let timeLeft = timeLeftButton()
        if timeLeft.exists { minutes.insert(timeLeft.label) }
        print("EVE STEP time left, \(when): \(timeLeft.exists ? "“\(timeLeft.label)” at \(Self.place(timeLeft.frame))" : "not shown yet")")
    }

    /// The reader's More button, as VoiceOver finds it. On 8 December a
    /// second, unnamed button sat inside the named one.
    @MainActor
    private func checkMore(_ screen: String) {
        let more = button("More")
        guard more.exists, let root = try? app.snapshot() else {
            print("EVE CHECK More is one named button, \(screen): CANNOT TELL, no More button or no snapshot")
            return
        }
        let frame = more.frame
        var named: [String] = []
        var unnamed: [String] = []
        func visit(_ node: any XCUIElementSnapshot) {
            if node.elementType == .button {
                let shared = node.frame.intersection(frame)
                let area = node.frame.width * node.frame.height
                if !shared.isNull, shared.width * shared.height > frame.width * frame.height / 2, area < frame.width * frame.height * 4 {
                    let label = node.label.trimmingCharacters(in: .whitespaces)
                    if label.isEmpty { unnamed.append(Self.place(node.frame)) } else { named.append("“\(label)”") }
                }
            }
            for child in node.children { visit(child) }
        }
        visit(root)
        let verdict = unnamed.isEmpty
            ? "GONE, the only button there is \(named.joined(separator: " and "))"
            : "STILL THERE, \(unnamed.count) unnamed button\(unnamed.count == 1 ? "" : "s") at \(unnamed.joined(separator: ", ")) beside \(named.joined(separator: " and "))"
        print("EVE CHECK More is one named button, \(screen): \(verdict), at \(Self.place(frame))")
    }

    /// The essay's title at the top of the reader. Once the reading size could
    /// pass 30, the title at twice that broke mid-word; it should stop growing
    /// and keep its words whole.
    @MainActor
    private func checkTitleWhole() {
        let title = app.webViews.staticTexts.matching(NSPredicate(format: "label == %@", "Self-Reliance")).firstMatch
        guard title.exists else {
            print("EVE CHECK the reader's title keeps its words whole: CANNOT TELL, no title on the page")
            return
        }
        let frame = title.frame
        print("EVE CHECK the reader's title keeps its words whole: \(wordsVerdict(frame, holding: "Self-Reliance", in: XCUIScreen.main.screenshot())); the title is at \(Self.place(frame))")
    }

    /// The colour of the page's sentences against the page, measured off a
    /// screenshot. In Skim on 8 December every sentence but the key ones faded
    /// to about 2:1 on the Dusk page; 3:1 is the least for large text. At her
    /// reading size one key sentence can fill the screen, so in Skim she reads
    /// on, up to three short drags, until a dimmer sentence shows, then goes
    /// back up: in run 3 of the final check the check measured only a key
    /// sentence and called the fade gone.
    @MainActor
    private func checkFade(_ lens: String) {
        var measured: [String] = []
        var seen: Set<String> = []
        var lowest = Double.infinity
        var drags = 0
        while true {
            let screenshot = XCUIScreen.main.screenshot()
            for sentence in sentencesOnScreen() where !seen.contains(sentence.words) {
                seen.insert(sentence.words)
                guard let found = colours(in: sentence.frame, of: screenshot) else { continue }
                lowest = min(lowest, found.ratio)
                measured.append("“\(sentence.words.prefix(30))…” \(found)")
            }
            // The page's text is about 14:1 on Dusk and a key sentence about
            // 11:1: under 4.5:1 is a faded sentence.
            guard lens == "Skim", lowest >= 4.5, drags < 3 else { break }
            drag(from: 0.7, to: 0.4)
            drags += 1
            sleep(1)
        }
        if drags > 0 {
            shot("sample in \(lens), \(drags) short drag\(drags == 1 ? "" : "s") further down, at faded text")
            for _ in 0..<drags { drag(from: 0.4, to: 0.7) }
            sleep(1)
        }
        let summary = measured.prefix(8).joined(separator: "; ")
        guard lens == "Skim" else {
            print("EVE STEP text colours in \(lens), beside Skim's: \(summary)")
            return
        }
        let ratio = String(format: "%.1f", lowest)
        let verdict = measured.isEmpty ? "CANNOT TELL, no sentence on screen to measure"
            : lowest < 3 ? "STILL THERE (known, Luc's call), the faintest sentence is \(ratio):1, under 3:1"
            : lowest < 4.5 ? "GONE, the faded sentences are \(ratio):1 or more, at least the 3:1 large text needs"
            : "CANNOT TELL, every sentence measured is 4.5:1 or more: no faded sentence came on screen in \(drags) drags"
        print("EVE CHECK Skim's faded text can be read on the dark page: \(verdict). \(measured.count) sentences measured, after \(drags) drags: \(summary)")
    }

    /// The page's sentences on screen, between the top bar and the lenses,
    /// each with the part that shows: 40 points or more, most of a line at
    /// her size.
    @MainActor
    private func sentencesOnScreen() -> [(words: String, frame: CGRect)] {
        guard let root = try? app.snapshot() else { return [] }
        let band = CGRect(x: 0, y: Self.pageTop, width: display.width, height: display.height - Self.pageTop - 100)
        var sentences: [(words: String, frame: CGRect)] = []
        func visit(_ node: any XCUIElementSnapshot, inPage: Bool) {
            let page = inPage || node.elementType == .webView
            let part = node.frame.intersection(band)
            if page, node.elementType == .staticText, node.label.count > 40, !part.isNull, part.height >= 40 {
                sentences.append((node.label, part))
            }
            for child in node.children { visit(child, inPage: page) }
        }
        visit(root, inPage: false)
        return sentences
    }

    /// The appearance sheet's theme names. On 8 December they were 11-point
    /// grey, and the swatches showed “•••” for “Aa”.
    @MainActor
    private func checkThemeNames() {
        let caption = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: Self.largest)
        let screenshot = XCUIScreen.main.screenshot()
        var shown: [String] = []
        var cut: [String] = []
        var narrow: [String] = []
        var small: [String] = []
        var faint: [String] = []
        var missing: [String] = []
        var whole = 0
        for name in ["Auto", "Paper", "White", "Sepia", "Dusk", "Night"] {
            let swatch = button("\(name) theme")
            guard swatch.exists else {
                missing.append(name)
                continue
            }
            // The name inside the swatch, or else the one drawn over it.
            var words = swatch.staticTexts.matching(NSPredicate(format: "label == %@", name)).firstMatch
            if !words.exists {
                let area = swatch.frame
                words = app.staticTexts.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex
                    .first { area.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) } ?? words
            }
            guard words.exists, wholly(words.frame, below: sheetTop()) else {
                missing.append(words.exists ? "\(name), not wholly on screen at \(Self.place(words.frame))" : name)
                continue
            }
            let frame = words.frame
            let font = swatch.isSelected ? UIFont.systemFont(ofSize: caption.pointSize, weight: .semibold) : caption
            let needs = Self.width(name, font)
            let read = wordsVerdict(frame.insetBy(dx: -6, dy: 0), holding: name, in: screenshot)
            if read.hasPrefix("STILL") {
                cut.append("\(name), \(read)")
            } else if read.hasPrefix("GONE") {
                whole += 1
            } else if frame.width + 3 < needs {
                cut.append("\(name), \(Int(frame.width)) wide of the \(Int(needs.rounded())) it needs, and \(read)")
            }
            if frame.width + 3 < needs { narrow.append("\(name) \(Int(frame.width)) of \(Int(needs.rounded()))") }
            if frame.height < Self.grown { small.append("\(name) \(Int(frame.height)) tall") }
            if let found = colours(in: frame, of: screenshot), found.ratio < 4.5 { faint.append("\(name) \(found)") }
            shown.append("\(name) \(Int(frame.width))x\(Int(frame.height))")
        }
        // The swatches' “Aa”, which showed “•••” on 8 December.
        var glyphs: [String] = []
        var dotted = 0
        for name in ["Auto", "Paper", "White", "Sepia", "Dusk", "Night"] {
            let aa = button("\(name) theme").staticTexts.matching(NSPredicate(format: "label == %@", "Aa")).firstMatch
            guard aa.exists, !aa.frame.isEmpty else { continue }
            let words = (read(aa.frame, in: screenshot) ?? []).joined(separator: " ")
            if words.contains("…") || words.contains("...") || words.contains("•") { dotted += 1 }
            glyphs.append("\(name) “\(words)” \(Int(aa.frame.width))x\(Int(aa.frame.height))")
        }
        let verdict = !cut.isEmpty || !small.isEmpty || dotted > 0 ? "STILL THERE" : whole > 0 ? "GONE" : "CANNOT TELL"
        var line = "EVE CHECK the appearance sheet's theme names show whole and grow: \(verdict), \(whole) of 6 read whole off the screen. \(shown.joined(separator: ", ")), at Caption 2's \(Int(caption.pointSize)) points"
        if !cut.isEmpty { line += "; cut: " + cut.joined(separator: "; ") }
        if !narrow.isEmpty { line += "; narrower than the name needs: " + narrow.joined(separator: ", ") }
        if !small.isEmpty { line += "; small: " + small.joined(separator: ", ") }
        if !faint.isEmpty { line += "; under 4.5:1: " + faint.joined(separator: ", ") }
        if !missing.isEmpty { line += "; not found: " + missing.joined(separator: ", ") }
        line += "; the swatches' Aa, \(dotted) of \(glyphs.count) dotted: " + (glyphs.isEmpty ? "none found" : glyphs.joined(separator: ", "))
        print(line)
    }

    /// Further down the appearance sheet: the fonts, the reading size and the
    /// spacing. On 8 December the fonts read “New…” and “Ch…”, and the
    /// larger A was greyed out at 30. The sheet opens again for this, after
    /// Eve's own visit, and closes by its grabber.
    @MainActor
    private func checkTypeChoices(opening appearance: XCUIElement) {
        guard appearance.exists, appearance.isHittable else {
            print("EVE CHECK the appearance sheet shows whole font and spacing names: CANNOT TELL, Appearance couldn't be tapped again")
            return
        }
        appearance.tap()
        guard button("Auto theme").waitForExistence(timeout: 10) else {
            print("EVE CHECK the appearance sheet shows whole font and spacing names: CANNOT TELL, the sheet didn't open again")
            return
        }
        sleep(2)
        let airy = button("Airy")
        var drags = 0
        while !(airy.exists && wholly(airy.frame, below: sheetTop())), drags < 6 {
            drag(from: 0.88, to: 0.5)
            drags += 1
            sleep(1)
        }
        shot("appearance sheet, its fonts, size and spacing")
        inspect("appearance sheet, its fonts, size and spacing")
        let screenshot = XCUIScreen.main.screenshot()
        var results: [String] = []
        var broken = 0
        var read = 0
        let top = sheetTop()
        for name in ["Newsreader", "Charter", "Sans", "Compact", "Normal", "Airy"] {
            let choice = button(name)
            guard choice.exists, wholly(choice.frame, below: top) else {
                results.append("\(name): not wholly on screen")
                continue
            }
            let verdict = wordsVerdict(choice.frame, holding: name, in: screenshot)
            if verdict.hasPrefix("STILL") { broken += 1 }
            if verdict.hasPrefix("GONE") { read += 1 }
            results.append("\(name), \(Int(choice.frame.height)) tall: \(verdict)")
        }
        let overall = broken > 0 ? "STILL THERE" : read > 0 ? "GONE" : "CANNOT TELL"
        print("EVE CHECK the appearance sheet shows whole font and spacing names: \(overall), \(read) of 6 read whole. \(results.joined(separator: "; "))")
        checkReadingSize()
        closeSheet(showing: button("Sheet Grabber"), called: "The appearance sheet")
        if button("Auto theme").exists {
            print("EVE STEP the appearance sheet is still open after pulling its grabber:\n\(app.debugDescription)")
        }
        shot("appearance sheet closed again")
    }

    /// The reading size in the appearance sheet, and whether the larger A
    /// can make it larger. On 8 December it was 30, and the larger A was
    /// greyed out. Nothing is tapped: a new size would stay for later tests.
    @MainActor
    private func checkReadingSize() {
        let larger = button("Larger text")
        let smaller = button("Smaller text")
        guard larger.exists, smaller.exists else {
            print("EVE CHECK reading text grows past 30 points, in the appearance sheet: CANNOT TELL, no Larger text button")
            return
        }
        // The number between the two A buttons.
        let around = smaller.frame.union(larger.frame).insetBy(dx: -20, dy: -20)
        let number = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+")).allElementsBoundByIndex
            .first { around.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        guard let number, let size = Int(number.label) else {
            print("EVE CHECK reading text grows past 30 points, in the appearance sheet: CANNOT TELL, no size between the two A buttons")
            return
        }
        let enabled = larger.isEnabled
        let verdict = size > 30 && enabled ? "GONE" : "STILL THERE"
        print("EVE CHECK reading text grows past 30 points, in the appearance sheet: \(verdict), the reading size is \(size) at this text size, at \(Self.place(number.frame)), and Larger text is \(enabled ? "enabled" : "greyed out")")
    }

    /// The reading notes' grey details against the sheet. On 8 December the
    /// sheet's first height was see-through, and its small grey details failed
    /// Apple's contrast audit 8 times.
    @MainActor
    private func checkNotesContrast(_ when: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let details = [
            NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "This essay comes with", "Read by"),
            NSPredicate(format: "label ==[c] %@", "Reading ideas"),
            NSPredicate(format: "label BEGINSWITH %@", "While you skim"),
        ]
        var measured: [String] = []
        var lowest = Double.infinity
        for predicate in details {
            let element = app.staticTexts.matching(predicate).firstMatch
            guard element.exists else { continue }
            let part = onScreen(element.frame)
            guard !part.isNull, part.height >= 40, let found = colours(in: part, of: screenshot) else { continue }
            lowest = min(lowest, found.ratio)
            measured.append("“\(element.label.prefix(40))” \(found)")
        }
        let verdict = measured.isEmpty ? "CANNOT TELL, no grey detail on screen"
            : lowest >= 4.5 ? "GONE, every grey detail measured is 4.5:1 or more"
            : lowest >= 3 ? "PARTLY, the grey details are large now and 3:1 or more, but under 4.5:1"
            : "STILL THERE, a grey detail is under 3:1"
        print("EVE CHECK the reading notes' grey details can be read, \(when): \(verdict). \(measured.joined(separator: "; "))")
    }

    /// The marks beside suggested chapters, as VoiceOver names them. On 8
    /// December each said “Chapter ChatGPT suggested”, for chapters Claude
    /// wrote.
    @MainActor
    private func checkChapterMarks() {
        let new = app.staticTexts.matching(NSPredicate(format: "label == %@", "Suggested chapter")).count
        let newRows = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Suggested chapter")).count
        let old = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "ChatGPT suggested")).count
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "ChatGPT suggested")).count
        let verdict = old + rows > 0 ? "STILL THERE" : new + newRows > 0 ? "GONE" : "CANNOT TELL, no chapter marks found"
        print("EVE CHECK VoiceOver doesn't credit ChatGPT with Claude's chapters: \(verdict), \(new) marks and \(newRows) rows say “Suggested chapter”, \(old) marks and \(rows) rows say “ChatGPT suggested”")
    }

    /// The contents' summaries, by their height, from one snapshot. On 8
    /// December every one stopped after 4 lines, 178 to 186 points, with “…”.
    @MainActor
    private func checkSummaryHeights() {
        let heights = chapters().compactMap { $0.summaryFrame?.height }
        guard !heights.isEmpty else {
            print("EVE CHECK contents shows full summaries, by their height: CANNOT TELL, no summaries found")
            return
        }
        let short = heights.filter { $0 <= 190 }.count
        print("EVE CHECK contents shows full summaries, by their height: \(short == 0 ? "GONE" : "STILL THERE"), \(heights.count) summaries are \(heights.map { String(Int($0)) }.joined(separator: ", ")) points tall, \(short) of them 4 lines or less (190 points, where all 8 stopped on 8 December)")
    }

    private struct Chapter {
        let title: String
        let titleFrame: CGRect
        let summary: String?
        let summaryFrame: CGRect?
        let row: CGRect
    }

    /// The contents' chapters from one snapshot: each row's title and summary.
    @MainActor
    private func chapters() -> [Chapter] {
        guard let root = try? app.snapshot() else { return [] }
        let marks: Set<String> = ["Suggested chapter", "Chapter ChatGPT suggested"]
        var found: [Chapter] = []
        func visit(_ node: any XCUIElementSnapshot) {
            if node.elementType == .button, node.label.contains(", "), !node.label.hasPrefix("Contents") {
                let texts = node.children.filter {
                    $0.elementType == .staticText && !marks.contains($0.label) && !$0.label.hasSuffix(" min")
                }
                if let title = texts.first {
                    let summary = texts.dropFirst().max { $0.label.count < $1.label.count }
                    found.append(Chapter(title: title.label, titleFrame: title.frame, summary: summary?.label, summaryFrame: summary?.frame, row: node.frame))
                    return
                }
            }
            for child in node.children { visit(child) }
        }
        visit(root)
        return found
    }

    /// The contents' chapters on screen: each title read once it's wholly on
    /// screen, to see whether a word breaks, and the end of each summary once
    /// it shows, to see whether it stops short.
    @MainActor
    private func readChapters() {
        let rows = chapters()
        guard !rows.isEmpty else { return }
        let screenshot = XCUIScreen.main.screenshot()
        // Rows scrolled above the sheet's top are hidden, though their frames
        // are on screen.
        let top = max(90, sheetTop())
        for row in rows where titles[row.title] == nil && wholly(row.titleFrame, below: top) {
            // A word forced apart fills its line to the column's edge.
            let room = row.row.maxX - 12 - row.titleFrame.maxX
            let verdict = wordsVerdict(row.titleFrame, holding: row.title, in: screenshot)
            titles[row.title] = verdict.hasPrefix("GONE") ? "whole"
                : verdict.hasPrefix("STILL") ? "broken"
                : room >= 40 ? "whole, by its width" : "unread"
            print("EVE READ contents title “\(row.title)”: \(verdict); \(Int(room)) points spare before the column's edge")
        }
        for row in rows {
            guard let words = row.summary, let frame = row.summaryFrame, summaries[row.title] == nil,
                  frame.maxY > top + 30, frame.maxY <= display.height - 16 else { continue }
            // Its last lines, up to about four.
            let from = max(frame.minY, frame.maxY - 240, top + 4)
            let end = CGRect(x: frame.minX, y: from, width: frame.width, height: frame.maxY - from)
            guard let lines = read(end, in: screenshot), let last = lines.last else { continue }
            // SwiftUI ends a cut summary's last line with “…”; none of the
            // sample's summaries has one of its own.
            let ellipsis = { (line: String) in line.contains("…") || line.contains("...") }
            let short = !ellipsis(words) && lines.contains(where: ellipsis)
            let ends = Self.tokens(last).last == Self.tokens(words).last
            summaries[row.title] = short ? "cut" : ends ? "full" : "unclear"
            print("EVE READ contents summary of “\(row.title)”: its last line reads “\(last)”, \(short ? "cut short" : ends ? "its last word" : "not clearly its last word, “\(Self.tokens(words).last ?? "")”")")
        }
    }

    @MainActor
    private func reportChapters() {
        let whole = titles.filter { $0.value.hasPrefix("whole") }.count
        let broken = titles.filter { $0.value == "broken" }.keys.sorted()
        let unread = titles.filter { $0.value == "unread" }.keys.sorted()
        let foolish = titles["A foolish consistency"] ?? "never wholly on screen"
        let verdict = !broken.isEmpty ? "STILL THERE" : whole > 0 ? "GONE" : "CANNOT TELL"
        var line = "EVE CHECK contents keeps chapter titles whole: \(verdict), \(whole) of \(titles.count) titles on screen were whole"
        if !broken.isEmpty { line += "; broken: " + broken.joined(separator: ", ") }
        if !unread.isEmpty { line += "; couldn't tell: " + unread.joined(separator: ", ") }
        print(line + "; “A foolish consistency”: \(foolish)")
        let cut = summaries.filter { $0.value == "cut" }.keys.sorted()
        let full = summaries.filter { $0.value == "full" }.count
        let unclear = summaries.filter { $0.value == "unclear" }.keys.sorted()
        var ended = !cut.isEmpty ? "STILL THERE, \(cut.count) of \(summaries.count) stop short with “…”: \(cut.joined(separator: ", "))"
            : full > 0 ? "GONE, \(full) of \(summaries.count) summaries read to their last word, none stops short"
            : "CANNOT TELL, no summary's end was read off the screen"
        if !unclear.isEmpty { ended += "; last word not read clearly: " + unclear.joined(separator: ", ") }
        print("EVE CHECK contents shows full summaries, read off the screen: \(ended)")
    }

    /// What the reader said in minutes. Before the fixes, a lens or time left
    /// of 1 minute was said as “1 minutes”.
    @MainActor
    private func checkMinutes() {
        let said = minutes.sorted()
        let wrong = said.filter { $0.range(of: #"\b1 minutes"#, options: .regularExpression) != nil }
        let one = said.contains { $0.range(of: #"\b1 minute\b"#, options: .regularExpression) != nil }
        let verdict = !wrong.isEmpty ? "STILL THERE, " + wrong.joined(separator: "; ")
            : one ? "GONE" : "CANNOT TELL, nothing on these screens was 1 minute long, and nothing said “1 minutes”"
        print("EVE CHECK VoiceOver says “1 minute”, not “1 minutes”: \(verdict). Said in minutes: \(said.joined(separator: "; "))")
    }

    // MARK: Checks of what the fixes since the first re-test should make true

    /// The pictures on first-run page 2, as VoiceOver names them. In the
    /// first re-test they were “ChatGPTLogo”, “Plain Text Document”, “Lock”
    /// and “gauge.with.dots.needle.33percent”.
    @MainActor
    private func checkFirstRunPictures() {
        let named = app.images.allElementsBoundByIndex.map(\.label).filter { !$0.isEmpty }
        let files: Set<String> = ["ChatGPTLogo", "Plain Text Document", "Lock", "gauge.with.dots.needle.33percent"]
        let wrong = named.filter { files.contains($0) }
        print("EVE CHECK VoiceOver names no picture on first-run page 2 by its file or symbol: \(wrong.isEmpty ? "GONE" : "STILL THERE, \(wrong.joined(separator: ", "))"). Pictures VoiceOver can name there: \(named.isEmpty ? "none" : named.joined(separator: ", "))")
    }

    /// Settings, after Done. The first re-test tapped Done and looked at
    /// nothing after it.
    @MainActor
    private func checkSettingsClosed() {
        let gone = text("Who reads").waitForNonExistence(timeout: 6)
        let settings = button("Settings")
        let library = settings.waitForExistence(timeout: 6) && settings.isHittable
        shot("after Done, Settings closed")
        let verdict = gone && library ? "HOLDS, “Who reads” has gone and the library's Settings button can be tapped again"
            : gone ? "PARTLY, Settings has gone, but the library's Settings button can't be tapped"
            : "FAILS, “Who reads” is still there 6 seconds after Done"
        print("EVE CHECK Done closes Settings: \(verdict)")
    }

    /// The site's name and the byline above the essay. In the first re-test
    /// they stayed 14 and 18 points tall beside 54-point text, and each “·”
    /// stood on its own between the byline's parts.
    @MainActor
    private func checkHead() {
        let seen = pageElements()
        func first(_ test: (String) -> Bool) -> Seen? { seen.first { test(Self.bare($0.label)) } }
        let site = first { $0.caseInsensitiveCompare("Standard Ebooks") == .orderedSame }
        let parts = [first { $0.hasPrefix("Ralph Waldo Emerson") }, first { $0.hasPrefix("1841") }, first { $0.hasSuffix("min read") }]
            .compactMap { $0 }
        guard let site, !parts.isEmpty else {
            print("EVE CHECK the site's name and byline grow with the reading size: CANNOT TELL, \(site == nil ? "no site name" : "no byline") on the page")
            return
        }
        let small = ([site] + parts).filter { $0.frame.height < Self.grown }
        let sizes = ([site] + parts).map { "“\(Self.bare($0.label))” \(Int($0.frame.height)) tall" }.joined(separator: ", ")
        print("EVE CHECK the site's name and byline grow with the reading size: \(small.isEmpty ? "HOLDS" : "FAILS"), \(sizes); text that has grown is \(Int(Self.grown)) points tall or more")
        // A “·” that starts a line sits at the column's left edge, on its own
        // or at the front of a part.
        let area = parts.map(\.frame).reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -6, dy: -4)
        let dots = seen.filter { Self.isDot($0.label) }
        let leading = dots.filter { $0.frame.minX < area.minX + 24 } + parts.filter { Self.bare($0.label).first.map(Self.isDot) ?? false }
        let lines = recognize(area, in: XCUIScreen.main.screenshot()) ?? []
        let dotFirst = lines.filter { line in
            line.x < area.minX + 30 && (line.words.trimmingCharacters(in: .whitespaces).first.map(Self.isDot) ?? false)
        }
        let verdict = leading.isEmpty && dotFirst.isEmpty ? "HOLDS" : "FAILS"
        let read = lines.isEmpty ? "nothing" : lines.map { "“\($0.words)” from x=\(Int($0.x))" }.joined(separator: " / ")
        print("EVE CHECK no line of the byline starts with “·”: \(verdict). The byline's parts are at \(parts.map { Self.place($0.frame) }.joined(separator: ", ")); \(dots.count) “·” of their own in the tree\(dots.isEmpty ? "" : ", at " + dots.map { Self.place($0.frame) }.joined(separator: ", ")); read off the screen, column from x=\(Int(area.minX + 6)): \(read)")
    }

    /// Whether the page behind the appearance sheet still moves under her
    /// finger, so she can see a new size or theme on the words she reads.
    /// The sheet itself should stay where it is.
    @MainActor
    private func checkPageLiveBehindSheet() {
        let check = "the page stays live behind the appearance sheet"
        let grabber = button("Sheet Grabber")
        guard grabber.exists else {
            print("EVE CHECK \(check): CANNOT TELL, the sheet has no grabber to find its top")
            return
        }
        let top = grabber.frame.minY
        guard top > 320 else {
            print("EVE CHECK \(check): CANNOT TELL, the sheet's top is at y=\(Int(top)), with too little page above it to drag")
            return
        }
        let before = pageElements().filter { $0.label.count > 12 && $0.frame.minY > 100 && $0.frame.minY < top }
        let from = (top - 40) / display.height
        let to = 150 / display.height
        drag(from: from, to: to)
        sleep(2)
        shot("appearance sheet, the page dragged behind it")
        let after = pageElements()
        var shifts: [String] = []
        var moved: CGFloat = 0
        for seen in before.prefix(3) {
            guard let same = after.first(where: { $0.label == seen.label }) else { continue }
            let shift = seen.frame.minY - same.frame.minY
            moved = max(moved, shift)
            shifts.append("“\(seen.label.prefix(24))” \(Int(shift)) points up")
        }
        let stayed = grabber.exists && abs(grabber.frame.minY - top) < 30
        let verdict = before.isEmpty ? "CANNOT TELL" : moved > 60 ? (stayed ? "HOLDS" : "PARTLY") : "FAILS"
        print("EVE CHECK \(check): \(verdict). A drag on the page from y=\(Int(top - 40)) to y=150, above the sheet, moved \(shifts.isEmpty ? "no words found again" : shifts.joined(separator: ", ")); the sheet's top \(stayed ? "stayed at y=\(Int(top))" : "moved")")
        // Back up the page, short of its top, where a pull down takes the
        // reader away. Going up brings the top bar back.
        drag(from: to, to: (top - 100) / display.height)
        sleep(2)
    }

    /// From one size above the usual text the reading notes open full
    /// height. In the first re-test they opened with their top at y=350.
    @MainActor
    private func checkNotesFullHeight() -> Bool {
        let check = "the reading notes open full height at this text size"
        let grabber = button("Sheet Grabber")
        let headline = app.staticTexts.matching(NSPredicate(format: "label == %@ OR label == %@", "Notes that come with Spine", "Reading notes")).firstMatch
        guard grabber.exists || headline.exists else {
            print("EVE CHECK \(check): CANNOT TELL, no grabber and no headline on screen")
            return false
        }
        let top = grabber.exists ? grabber.frame.minY : headline.frame.minY - 40
        let state = grabber.exists ? (grabber.value as? String) ?? "" : ""
        let full = top < 120
        print("EVE CHECK \(check): \(full ? "HOLDS" : "FAILS"), the sheet's top is at y=\(Int(top)) of \(Int(display.height))\(state.isEmpty ? "" : ", its grabber says “\(state)”")\(headline.exists ? ", its headline “\(headline.label)” at \(Self.place(headline.frame))" : "")")
        return full
    }

    // MARK: Reading further in

    private struct Seen {
        let type: XCUIElement.ElementType
        let label: String
        let frame: CGRect
    }

    /// The words, links and buttons inside the page, from one snapshot.
    @MainActor
    private func pageElements() -> [Seen] {
        guard let root = try? app.snapshot() else { return [] }
        let kinds: [XCUIElement.ElementType] = [.staticText, .button, .link]
        var seen: [Seen] = []
        func visit(_ node: any XCUIElementSnapshot, inPage: Bool) {
            let page = inPage || node.elementType == .webView
            if page, kinds.contains(node.elementType), !node.frame.isEmpty, !Self.bare(node.label).isEmpty {
                seen.append(Seen(type: node.elementType, label: node.label, frame: node.frame))
            }
            for child in node.children { visit(child, inPage: page) }
        }
        visit(root, inPage: false)
        return seen
    }

    /// What she reads at the top of the page, just under the top bar: the
    /// innermost words or button across its first line, or else the first
    /// below it. A list's number or a lone “·” is too short to count.
    @MainActor
    private func topOfPage(_ seen: [Seen]) -> Seen? {
        let line = Self.pageTop + 14
        let shown = seen.filter { Self.bare($0.label).count >= 4 && $0.frame.maxY > Self.pageTop && $0.frame.minY < display.height - 150 }
        if let across = shown.filter({ $0.frame.minY <= line && $0.frame.maxY > line }).min(by: { $0.frame.height < $1.frame.height }) {
            return across
        }
        return shown.filter { $0.frame.minY > line }.min { $0.frame.minY < $1.frame.minY }
    }

    private static func describe(_ seen: Seen?) -> String {
        guard let seen else { return "nothing" }
        let words = bare(seen.label)
        return "\(seen.type == .button ? "the button " : "")“\(words.prefix(60))\(words.count > 60 ? "…" : "")” at y=\(Int(seen.frame.minY))"
    }

    private static func bare(_ label: String) -> String {
        label.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{2060}")))
    }

    private static func isDot(_ label: String) -> Bool {
        ["·", "•", "∙", "⋅"].contains(bare(label))
    }

    private static func isDot(_ character: Character) -> Bool {
        "·•∙⋅".contains(character)
    }

    /// Chapter 7's own words: its heading and note, which Outline shows, and
    /// the first words of its paragraphs.
    private static func inChapterSeven(_ label: String) -> Bool {
        let words = bare(label)
        return words == chapterSeven
            || [numbered, chapterSevenNote, "I have no churlish objection", "But the rage of travelling", "Insist on yourself"].contains { words.hasPrefix($0) }
    }

    /// What Outline shows in chapter 7's place: its heading or its note.
    private static func standsForChapterSeven(_ label: String) -> Bool {
        bare(label) == chapterSeven || bare(label).hasPrefix(chapterSevenNote)
    }

    /// The garden piece's first section, around the bullet: its heading,
    /// its first words, which the stand-in's note for it quotes, and its
    /// bullets.
    private static func inGardenSection(_ label: String) -> Bool {
        let words = bare(label)
        return standsForGardenSection(label)
            || [bullet, "Water at dawn", "Water less often", "Check the soil"].contains { words.hasPrefix($0) }
    }

    /// What Outline shows in the bullet's place: its section's heading or note.
    private static func standsForGardenSection(_ label: String) -> Bool {
        let words = bare(label)
        return words == gardenSection || words.contains(gardenFirst)
    }

    /// The second essay in her library, once Spine has found it on the web.
    @MainActor
    private func waitForNextPiece() -> String? {
        let found = text("Friendship").waitForExistence(timeout: 45)
        sleep(1)
        shot("library, with a second essay")
        print("EVE STEP the library \(found ? "has the second essay, “Friendship”, ready" : "never showed “Friendship” in 45 seconds: the site didn't answer, so the sample can't end on Up next")")
        if found { checkSiteWhole() }
        return found ? "Friendship" : nil
    }

    /// The second essay's site line in the library. Known: in the last check
    /// it broke as “STANDARDE-” / “BOOKS.ORG”, which reads as another address.
    @MainActor
    private func checkSiteWhole() {
        let check = "the library keeps “standardebooks.org” whole, or breaks it only at the dot"
        let site = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "standardebooks.org")).firstMatch
        guard site.exists, wholly(site.frame) else {
            print("EVE CHECK \(check): CANNOT TELL, the site line isn't wholly on screen")
            return
        }
        let lines = read(site.frame, in: XCUIScreen.main.screenshot()) ?? []
        let joined = lines.joined().replacingOccurrences(of: " ", with: "").lowercased()
        let verdict = lines.dropLast().contains { $0.hasSuffix("-") } ? "STILL THERE (known), a line ends in a hyphen the address doesn't have"
            : joined == "standardebooks.org" ? "GONE"
            : "CANNOT TELL, Vision read something else"
        print("EVE CHECK \(check): \(verdict). The site line is at \(Self.place(site.frame)), read off the screen as \(lines.isEmpty ? "nothing" : Self.quoted(lines))")
    }

    /// The contents, from the More menu, with their rows showing.
    @MainActor
    private func openContents(_ when: String) -> Bool {
        let more = button("More")
        if !(more.exists && more.isHittable) {
            drag(from: 0.45, to: 0.55) // A small pull up shows the top bar.
            sleep(1)
        }
        guard more.waitForExistence(timeout: 5), more.isHittable else {
            shot("no More button, \(when)")
            XCTFail("The reader has no More button to tap, \(when)")
            return false
        }
        more.tap()
        var item = menuItem("Contents")
        if item.exists {
            moreTaps.append("\(when): the menu opened at the first tap")
        } else {
            // Once in 3 runs of the final check, More opened nothing just
            // after a jump from the contents. She taps it again.
            shot("More opened nothing, \(when)")
            print("EVE STEP More opened nothing at the first tap, \(when); she taps it again")
            sleep(1)
            if more.exists, more.isHittable { more.tap() }
            item = menuItem("Contents")
            moreTaps.append("\(when): nothing opened at the first tap, \(item.exists ? "the menu opened at the second" : "nor at the second")")
        }
        guard item.exists else {
            shot("More without Contents, \(when)")
            XCTFail("More has no Contents, \(when)")
            return false
        }
        item.tap()
        guard app.buttons.matching(NSPredicate(format: "label CONTAINS %@", " min, ")).firstMatch.waitForExistence(timeout: 10) else {
            shot("the contents never opened, \(when)")
            XCTFail("The contents never opened, \(when)")
            return false
        }
        sleep(2)
        return true
    }

    /// Chapter 7, chosen in the contents. Its first words are a numbered
    /// passage, the second of the essay's four. Returns those words.
    @MainActor
    private func goToChapterSeven() -> String? {
        guard openContents("at the start of the essay") else { return nil }
        shot("contents, at the start of the essay")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", Self.chapterSeven)).firstMatch
        guard row.exists else {
            XCTFail("The contents have no “\(Self.chapterSeven)”")
            return nil
        }
        // Up to full height, then down the list to the chapter, as she
        // would scroll it.
        drag(from: 0.7, to: 0.15)
        sleep(1)
        var drags = 0
        while row.frame.minY > display.height * 0.55, drags < 24 {
            drag(from: 0.85, to: 0.2)
            drags += 1
            Thread.sleep(forTimeInterval: 0.6)
        }
        if row.frame.minY < sheetTop() + 6 {
            drag(from: 0.4, to: 0.62)
            sleep(1)
        }
        let place = row.frame
        shot("contents, at “\(Self.chapterSeven)”")
        print("EVE STEP the contents: “\(Self.chapterSeven)” at \(Self.place(place)) after \(drags) drags down the list")
        guard place.minY > sheetTop(), place.minY < display.height - 120 else {
            XCTFail("“\(Self.chapterSeven)” never came into reach in the contents: \(place)")
            return nil
        }
        // Her finger on the chapter's name, at the top of its row.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: place.minX + 90, dy: place.minY + 34)).tap()
        Thread.sleep(forTimeInterval: 0.3)
        checkPageShowsWords()
        Thread.sleep(forTimeInterval: 2.4)
        shot("chapter 7, chosen in the contents")
        let seen = pageElements()
        let passage = seen.first { Self.bare($0.label).hasPrefix(Self.numbered) }
        let near = passage.map { $0.frame.minY > 60 && $0.frame.minY < 460 } ?? false
        noteTopBar("at chapter 7")
        print("EVE CHECK choosing a chapter in the contents goes to it, at this text size: \(near ? "HOLDS" : "FAILS"). After “\(Self.chapterSeven)”, its numbered passage, “\(Self.numbered)…”, is \(passage.map { "at \(Self.place($0.frame))" } ?? "not on the page"); at the top: \(Self.describe(topOfPage(seen)))")
        return passage?.label ?? topOfPage(seen)?.label
    }

    /// On 8 December the page showed no words for about 2 seconds after she
    /// chose chapter 7 in the contents (screen recording EAE60004, test 6).
    /// Just after the tap: how much of the page, from under the top bar to
    /// above the lenses, is drawn in a colour unlike its own.
    @MainActor
    private func checkPageShowsWords() {
        let check = "the page shows chapter 7's words just after she chooses it in the contents"
        let screenshot = XCUIScreen.main.screenshot()
        shot("chapter 7, just after choosing it")
        let band = CGRect(x: 0, y: Self.pageTop, width: display.width, height: display.height - Self.pageTop - 150)
        guard let image = crop(band, of: screenshot), let pixels = rgba(image) else {
            print("EVE CHECK \(check): CANNOT TELL, the screenshot couldn't be measured")
            return
        }
        // The commonest brightness is the page's; ink is anything 40 levels off it.
        var counts = [Int](repeating: 0, count: 256)
        var levels: [Int] = []
        for y in stride(from: 0, to: image.height, by: 3) {
            for x in stride(from: 0, to: image.width, by: 3) {
                let i = (y * image.width + x) * 4
                let level = (Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])) / 3
                counts[level] += 1
                levels.append(level)
            }
        }
        let page = counts.indices.max { counts[$0] < counts[$1] } ?? 0
        let share = Double(levels.filter { abs($0 - page) > 40 }.count) / Double(max(levels.count, 1))
        let verdict = share >= 0.01 ? "HOLDS" : "FAILS, the page is blank"
        print("EVE CHECK \(check): \(verdict), \(String(format: "%.1f", share * 100))% of the page between the top bar and the lenses is drawn in words")
    }

    /// At the numbered passage, each lens in turn, then back to Skim. Each
    /// change should keep the words at the top of the screen where they
    /// were or, where the new lens folds them away, put what stands for
    /// them there: a pill in Supercut, the chapter's heading and note in
    /// Outline. No change should mark the essay finished. After a change
    /// that loses chapter 7, she goes back to it from the contents, so the
    /// next change starts there too: in run 1 of the final check the change
    /// to Supercut took her to the end, and the last two changes started there.
    /// Then, as ChapterThenLensJourney's third change at her size: back to
    /// Read, chapter 7 chosen there, then Outline.
    @MainActor
    private func changeLenses(at passage: String) {
        var changes: [LensChange] = []
        var away = false
        func change(to lens: String, shot name: String) {
            let made = changeLens(to: lens, shot: name, place: "chapter 7", under: "the chapter",
                                  ours: Self.inChapterSeven, stands: Self.standsForChapterSeven)
            changes.append(made)
            away = made.lost
        }
        for lens in ["Read", "Supercut", "Outline", "Skim"] {
            if away {
                backToChapterSeven(before: lens)
                away = false
            }
            change(to: lens, shot: "chapter 7, changed to \(lens)")
        }
        if away { backToChapterSeven(before: "Read") }
        change(to: "Read", shot: "chapter 7, back to Read")
        backToChapterSeven(before: "Outline, chosen in Read")
        change(to: "Outline", shot: "chapter 7, chosen in Read, changed to Outline")
        let count = changes.count
        let lost = changes.filter(\.lost).count
        let moved = changes.filter { $0.moved && !$0.lost }.count
        let verdict = changes.contains(where: \.finished) ? "FAILS, the top bar said Finished"
            : lost > 0 ? "FAILS, \(lost) of \(count) changes lost the passage"
            : moved > 0 ? "PARTLY, \(moved) of \(count) changes moved the words at the top by more than 60 points"
            : "HOLDS, all \(count) changes kept the passage at the top"
        print("EVE CHECK changing lens at the largest reading size keeps the numbered passage at the top and never marks the essay finished: \(verdict). \(changes.map(\.line).joined(separator: " | ")). The top bar: \(topBar.joined(separator: "; "))")
    }

    /// What one change of lens did to the words at the top of the page.
    private struct LensChange {
        let line: String
        /// The words at the top stayed, or what stands for them took their place.
        var held = false
        /// They moved more than 60 points.
        var moved = false
        /// Her place left the top of the screen.
        var lost = false
        var finished = false
    }

    /// One change of lens, and what it did to the words at the top of the
    /// page. `ours` says whether words are her place's own (its heading,
    /// note or first words), `stands` whether they're what Outline shows in
    /// its place; `place` and `under` name it for the log.
    @MainActor
    private func changeLens(to lens: String, shot name: String, place: String, under: String,
                            ours: (String) -> Bool, stands: (String) -> Bool) -> LensChange {
        let segment = button(lens)
        if !(segment.exists && segment.isHittable) {
            drag(from: 0.45, to: 0.55) // A small pull up shows the lenses.
            sleep(1)
        }
        guard segment.exists, segment.isHittable else {
            print("EVE STEP lens change to \(lens): no lens to tap")
            return LensChange(line: "\(lens): no lens to tap", lost: true)
        }
        let before = topOfPage(pageElements())
        segment.tap()
        sleep(3)
        shot(name)
        var seen = pageElements()
        var after = topOfPage(seen)
        // Run 2 of this check read nothing at all on the page just after
        // Supercut, though its screenshot shows the passage at the top
        // (3F35FA8C) and the next change started from it. An empty look is
        // the tree, not the page: look again once it settles.
        var looks = 1
        while after == nil, looks < 3 {
            Thread.sleep(forTimeInterval: 2)
            seen = pageElements()
            after = topOfPage(seen)
            looks += 1
        }
        if looks > 1 {
            shot("\(name), looked at again")
            print("EVE STEP lens change to \(lens): the first look found nothing on the page; \(after == nil ? "nor did \(looks - 1) more, 2 seconds apart" : "look \(looks), \(2 * (looks - 1)) seconds later, found \(Self.describe(after))")")
        }
        let finished = noteTopBar("after changing to \(lens)").hasPrefix("Finished")
        // The same words, by their start: a lens that folds part of a
        // passage changes the rest of its label.
        let start = { (label: String) in String(Self.bare(label).prefix(24)) }
        let same = before.flatMap { first in seen.first { start($0.label) == start(first.label) && abs($0.frame.minY - first.frame.minY) < 4000 } }
        let shift = before.flatMap { first in same.map { $0.frame.minY - first.frame.minY } }
        // Outline keeps a few folded lines above a note, so the note can sit lower.
        let reach: CGFloat = lens == "Outline" ? 420 : 320
        let mine = seen.filter { ours($0.label) && $0.frame.maxY > Self.pageTop - 10 && $0.frame.minY < Self.pageTop + reach }
            .min { $0.frame.minY < $1.frame.minY }
        let standsIn = mine.map { stands($0.label) } ?? false
        // The piece's closing lines or its Up next card on screen: she's at its end.
        let atEnd = seen.contains { item in
            let words = Self.bare(item.label)
            return onScreen(item.frame).height > 0 && (words == "⁂" || words == "Reading ideas from" || words.uppercased().hasPrefix("UP NEXT"))
        }
        var change = LensChange(line: "", finished: finished)
        let outcome: String
        if lens == "Outline", standsIn, let mine {
            change.held = true
            outcome = "folded under \(under), whose \(Self.describe(mine)) is at the top"
        } else if let shift, abs(shift) <= 60 {
            change.held = true
            outcome = "kept, \(Int(shift)) points from where they were"
        } else if same == nil, let mine {
            change.held = true
            outcome = "folded away, and \(place) stands in at the top: \(Self.describe(mine))"
        } else if same == nil, lens == "Supercut", after?.type == .button, !atEnd {
            change.held = true
            outcome = "folded into the pill at the top"
        } else if let shift {
            change.moved = true
            change.lost = abs(shift) > 400 && mine == nil
            outcome = "moved \(Int(shift)) points\(mine.map { ", with \(place) still at the top: \(Self.describe($0))" } ?? "")\(atEnd ? ", to the end of the piece" : "")"
        } else {
            change.lost = true
            outcome = "gone from the top\(atEnd ? ": she is at the end of the piece, its closing lines on screen" : "")"
        }
        let line = "\(lens): before, \(Self.describe(before)); after, \(Self.describe(after)); the words from the top \(outcome)"
        print("EVE STEP lens change to \(line)")
        return LensChange(line: line, held: change.held, moved: change.moved, lost: change.lost, finished: finished)
    }

    /// Chapter 7 again, from the contents, after a change of lens took her
    /// away from it. The contents open at the chapter she's in, so she
    /// scrolls the list up or down to chapter 7 and taps its name.
    @MainActor
    private func backToChapterSeven(before lens: String) {
        guard openContents("before the change to \(lens)") else { return }
        let marked = app.buttons.matching(NSPredicate(format: "selected == true AND label CONTAINS %@", " min, ")).firstMatch
        let opened = marked.exists ? "“\(marked.label.prefix(50))…” marked as hers" : "no chapter marked as hers"
        // The contents' row, not a pill or note on the page that quotes the
        // chapter's name: a row says “Suggested chapter, ” before it.
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "chapter, \(Self.chapterSeven)")).firstMatch
        guard row.exists else {
            print("EVE STEP the contents have no “\(Self.chapterSeven)” before the change to \(lens)")
            closeSheet(showing: button("Sheet Grabber"), called: "The contents")
            return
        }
        // Up to full height by the grabber. The list opens at her chapter,
        // not at its top, so a drag on it scrolls it, and a drag above the
        // sheet closes it: run 2 of the final check lost the sheet so.
        let grabber = button("Sheet Grabber")
        if grabber.exists, grabber.isHittable {
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06))
            grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: to, withVelocity: XCUIGestureVelocity(rawValue: 900), thenHoldForDuration: 0.3)
            sleep(1)
        }
        // Then along the list to the chapter's name, with every stroke
        // inside the sheet: slow, held at the end, each cut by how far the
        // last ran on, aimed to put the name near the sheet's top. In run 2
        // of this check ten quick 400-point drags overshot both ways and
        // never settled, with the name on screen at the start.
        let name = row.staticTexts.matching(NSPredicate(format: "label == %@", Self.chapterSeven)).firstMatch
        func nameFrame() -> CGRect { name.exists ? name.frame : row.frame }
        func inReach(_ frame: CGRect) -> Bool { frame.minY >= sheetTop() + 4 && frame.minY < display.height - 180 }
        var drags = 0
        var runOn: CGFloat = 0
        var strokes: [String] = []
        while drags < 8, row.exists, !inReach(nameFrame()) {
            let top = sheetTop()
            let was = nameFrame().minY
            let need = top + 120 - was // Down the screen when more than 0.
            let size = min(max(abs(need) - runOn, 60), 400)
            if need > 0 {
                dragAt(from: top + 110, to: top + 110 + size, velocity: 300, hold: 1)
            } else {
                dragAt(from: display.height - 120, to: display.height - 120 - size, velocity: 300, hold: 1)
            }
            Thread.sleep(forTimeInterval: 0.8)
            drags += 1
            let moved = abs(nameFrame().minY - was)
            runOn = max(0, moved - size)
            strokes.append("\(Int(size)) \(need > 0 ? "down" : "up"), moved \(Int(moved))")
        }
        let how = strokes.isEmpty ? "" : " (\(strokes.joined(separator: "; ")))"
        guard row.exists else {
            shot("contents gone before the change to \(lens)")
            print("EVE STEP back to chapter 7 before the change to \(lens): the contents opened with \(opened), and after \(drags) drags their rows had gone\(how)")
            return
        }
        let place = nameFrame()
        guard inReach(place) else {
            shot("contents, chapter 7 out of reach before the change to \(lens)")
            print("EVE STEP back to chapter 7 before the change to \(lens): the contents opened with \(opened), and after \(drags) drags “\(Self.chapterSeven)” was still out of reach, at \(Self.place(place))\(how)")
            closeSheet(showing: button("Sheet Grabber"), called: "The contents")
            return
        }
        // Her finger on the chapter's name, on its first line.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: min(place.minX + 90, place.midX), dy: place.minY + min(34, place.height / 2))).tap()
        sleep(3)
        shot("chapter 7 again, before the change to \(lens)")
        noteTopBar("back at chapter 7, before \(lens)")
        print("EVE STEP back to chapter 7 before the change to \(lens): the contents opened with \(opened); after \(drags) drags along the list\(how) and a tap on its name at \(Self.place(place)), at the top: \(Self.describe(topOfPage(pageElements())))")
    }

    /// The contents, opened in chapter 7. At the accessibility text sizes a
    /// chapter is taller than the sheet: they should open with its heading
    /// at the top, not centred with the heading scrolled off above.
    @MainActor
    private func checkContentsOpenAtHerChapter() {
        let check = "at the accessibility text sizes the contents open with her chapter's heading at the top"
        // Where she is, from the page: chapter 7's words on screen.
        let page = pageElements().filter { Self.inChapterSeven($0.label) && onScreen($0.frame).height > 0 }
        let inSeven = !page.isEmpty
        let opened = openContents("in chapter 7, just after the jump")
        let tap = moreTaps.last ?? "More was never tapped"
        let first = tap.hasSuffix("opened at the first tap")
        print("EVE CHECK More opens its menu at the first tap just after a jump from the contents: \(first ? "HOLDS" : "FAILS (known: once in 3 runs on 8 December)"). \(tap)\(opened ? "" : "; the contents never opened")")
        guard opened else {
            print("EVE CHECK \(check): CANNOT TELL, the contents didn't open")
            return
        }
        shot("contents, opened in chapter 7")
        let current = app.buttons.matching(NSPredicate(format: "selected == true AND label CONTAINS %@", " min, ")).firstMatch
        let list = app.scrollViews.containing(NSPredicate(format: "label BEGINSWITH %@", "Contents, ")).firstMatch
        let top = list.exists ? list.frame.minY : sheetTop()
        if current.exists {
            let frame = current.frame
            let heading = current.staticTexts.matching(NSPredicate(format: "label == %@", Self.chapterSeven)).firstMatch
            let words = heading.exists ? heading.frame : frame
            let hers = current.label.contains(Self.chapterSeven)
            let atTop = frame.minY >= top - 1 && frame.minY < top + 100
            let shown = words.minY >= top - 1 && words.maxY <= display.height - 16
            let verdict = !inSeven ? "CANNOT TELL, chapter 7's words weren't on the page when the contents opened"
                : !hers ? "FAILS, the contents mark another chapter as hers"
                : atTop && shown ? "HOLDS"
                : shown ? "PARTLY, her chapter's heading shows, but not at the top"
                : "FAILS, her chapter's heading is off the sheet"
            print("EVE CHECK \(check): \(verdict). On the page, \(page.first.map { Self.describe($0) } ?? "no words of chapter 7"). The chapter marked as hers is “\(current.label.prefix(60))…” at \(Self.place(frame)), its heading at \(Self.place(words)), and the list starts at y=\(Int(top))")
        } else {
            print("EVE CHECK \(check): FAILS, no chapter is marked as the one she's reading")
        }
        closeSheet(showing: button("Sheet Grabber"), called: "The contents")
    }

    /// Back to her library, where the essay should wait, unfinished, under
    /// Continue reading, then into it again.
    @MainActor
    private func leaveAndComeBack(_ passage: String) -> Bool {
        let back = app.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label == 'Back'")).firstMatch
        if !(back.exists && back.isHittable) {
            drag(from: 0.45, to: 0.55) // A small pull up shows the top bar.
            sleep(1)
        }
        guard back.exists, back.isHittable else {
            shot("no way back to the library")
            XCTFail("The reader has no Back button to tap")
            return false
        }
        back.tap()
        _ = button("Settings").waitForExistence(timeout: 10)
        sleep(2)
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Continue reading")).firstMatch
        if card.exists, !card.isHittable {
            // The list stays where she left it: up to its top, where the card is.
            drag(from: 0.3, to: 0.8)
            sleep(1)
        }
        shot("library, after leaving the essay at chapter 7")
        inspect("library, after leaving the essay at chapter 7")
        let allRead = text("All read").exists
        let finishedList = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Finished · ")).firstMatch.exists
        let waiting = card.exists && card.label.contains("Self-Reliance")
        print("EVE CHECK after the lens changes, the library keeps the essay unfinished: \(waiting && !allRead && !finishedList ? "HOLDS" : "FAILS"). \(card.exists ? "Continue reading says “\(card.label.prefix(90))”" : "There's no Continue reading card"); “All read” \(allRead ? "shows" : "doesn't show"); a Finished list \(finishedList ? "shows" : "doesn't show")")
        guard card.exists, card.isHittable else {
            XCTFail("Continue reading can't be tapped in the library")
            return false
        }
        card.tap()
        guard button("Skim").waitForExistence(timeout: 20) else {
            shot("the essay never opened again")
            XCTFail("The essay never opened again from Continue reading")
            return false
        }
        sleep(3)
        shot("the essay, opened again")
        // The app's own toast, which goes after a few seconds.
        let pickedUp = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Picked up where you left off")).firstMatch.exists
        let seen = pageElements()
        let ours = seen.filter { Self.inChapterSeven($0.label) && onScreen($0.frame).height > 0 }
        noteTopBar("opened again")
        print("EVE STEP opened again from Continue reading: at the top, \(Self.describe(topOfPage(seen))); chapter 7's words on screen: \(ours.isEmpty ? "none" : ours.map { Self.describe($0) }.joined(separator: ", ")); the passage she left at \(seen.contains { $0.label == passage } ? "is on the page" : "isn't on the page")")
        // She left in Outline, chapter 7's passage folded above its note. In
        // runs 1 and 2 of this check the essay opened a screen higher, in the
        // chapter before, under “Picked up where you left off”.
        let shown = ours.filter { $0.frame.minY < display.height - 150 }
        print("EVE CHECK opened again from Continue reading, the essay is where she left it, chapter 7 on screen: \(shown.isEmpty ? "FAILS" : "HOLDS"). At the top, \(Self.describe(topOfPage(seen))); chapter 7 \(shown.isEmpty ? "is off the screen" : "shows: \(shown.map { Self.describe($0) }.joined(separator: ", "))"); the page \(pickedUp ? "says “Picked up where you left off”" : "says nothing about where it opened")")
        return true
    }

    /// From chapter 7 to the end in Outline, with long strokes, as the
    /// shorter page lets her at this size. Then the closing lines and Up next.
    @MainActor
    private func readToTheEnd(next: String?) {
        let outline = button("Outline")
        if !(outline.exists && outline.isHittable) {
            drag(from: 0.45, to: 0.55) // A small pull up shows the lenses.
            sleep(1)
        }
        guard outline.exists, outline.isHittable else {
            XCTFail("No Outline lens to tap before reading to the end")
            return
        }
        outline.tap()
        sleep(3)
        shot("Outline, before reading to the end")
        print("EVE STEP Outline, before reading to the end: at the top, \(Self.describe(topOfPage(pageElements())))")
        // Until two strokes in a row leave the screen as it was.
        var before = XCUIScreen.main.screenshot().pngRepresentation
        var strokes = 0
        var still = 0
        while strokes < 20, still < 2 {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: still == 0 ? 0.78 : 0.62))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: XCUIGestureVelocity(rawValue: 4000), thenHoldForDuration: 0)
            strokes += 1
            Thread.sleep(forTimeInterval: 2)
            let after = XCUIScreen.main.screenshot().pngRepresentation
            still = after == before ? still + 1 : 0
            before = after
        }
        sleep(1)
        shot("the end of the essay")
        print("EVE STEP read to the end in Outline in \(strokes) strokes")
        inspect("the end of the essay")
        noteTopBar("at the end of the essay")
        checkClosingLines(next: next)
    }

    /// The end of the essay. Its closing lines should grow with the reading
    /// size, as the site's name and the byline do. The Up next card under
    /// them keeps its sizes, 11, 21 and 13 points, and so does the gap above
    /// it, 31 points: at this size it was 89 before the fix.
    @MainActor
    private func checkClosingLines(next: String?) {
        let seen = pageElements().filter { onScreen($0.frame).height > 0 }
        let card = seen.first { item in
            item.type == .button && (item.label.localizedCaseInsensitiveContains("up next") || next.map { item.label.contains($0) } == true)
        }
        let inside = { (frame: CGRect) in card.map { $0.frame.insetBy(dx: -2, dy: -2).contains(frame) } ?? false }
        let marks = ["⁂", "From", "Standard Ebooks", "Reading ideas", "Interfaces that think", "Tareq Ismail"]
        let closing = seen.filter { item in item.type != .button && !inside(item.frame) && marks.contains { item.label.contains($0) } }
        let small = closing.filter { $0.frame.height < Self.grown }
        let sizes = closing.map { "“\(Self.bare($0.label).prefix(28))” \(Int($0.frame.height))" }.joined(separator: ", ")
        let grows = closing.isEmpty ? "CANNOT TELL, no closing lines on screen"
            : small.isEmpty ? "HOLDS" : "FAILS, \(small.count) of \(closing.count) are under \(Int(Self.grown)) points"
        print("EVE CHECK the closing lines grow with the reading size: \(grows). Their heights: \(sizes.isEmpty ? "none found" : sizes)")
        guard let card else {
            print("EVE CHECK the Up next card and the gap above it keep their sizes: CANNOT TELL, no Up next card at the end\(next == nil ? ", as the second essay never loaded" : "")")
            return
        }
        let words = seen.filter { $0.type == .staticText && inside($0.frame) }
        let tall = words.filter { $0.frame.height > 40 }
        let above = closing.filter { $0.frame.maxY <= card.frame.minY + 2 }.map(\.frame.maxY).max()
        let gap = above.map { card.frame.minY - $0 }
        let sized = words.isEmpty ? card.frame.height <= 140 : tall.isEmpty
        let verdict = !sized ? "FAILS, the card grew"
            : gap.map { $0 <= 55 ? "HOLDS" : "FAILS, the gap above it grew" } ?? "PARTLY, its words keep their sizes, but no closing line above it to measure the gap from"
        print("EVE CHECK the Up next card and the gap above it keep their sizes: \(verdict). The card “\(Self.bare(card.label).prefix(60))” at \(Self.place(card.frame)); its words \(words.isEmpty ? "aren't in the tree on their own" : words.map { "“\(Self.bare($0.label).prefix(24))” \(Int($0.frame.height))" }.joined(separator: ", ")); the gap above it \(gap.map { "is \(Int($0.rounded())) points" } ?? "wasn't measured")")
    }

    /// Up next, to the second essay, and the card there that asks her to
    /// sign in to ChatGPT. Like every card above the lenses, it stops
    /// growing at the first accessibility size, by design, so it can't
    /// cover the page.
    @MainActor
    private func goOnTo(_ next: String) {
        let check = "the ChatGPT card above the lenses stays at the first accessibility size, by design"
        let card = app.webViews.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", next)).firstMatch
        guard card.exists, onScreen(card.frame).height > 20 else {
            print("EVE CHECK \(check): CANNOT TELL, no Up next card on screen to tap")
            return
        }
        // On its title, near the top of the card, clear of the lenses.
        let spot = onScreen(card.frame)
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: spot.midX, dy: spot.minY + min(30, spot.height / 2))).tap()
        let headline = app.staticTexts["Let ChatGPT read this with you"]
        guard headline.waitForExistence(timeout: 25) else {
            shot("the next essay, with no ChatGPT card")
            print("EVE CHECK \(check): CANNOT TELL, no card on “\(next)”")
            return
        }
        sleep(2)
        shot("the next essay, with the ChatGPT card")
        inspect("the next essay, with the ChatGPT card")
        let frame = headline.frame
        func height(_ category: UIContentSizeCategory) -> Int {
            let style = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
            let font = UIFont.systemFont(ofSize: style.pointSize, weight: .semibold)
            let box = (headline.label as NSString).boundingRect(with: CGSize(width: frame.width + 2, height: .greatestFiniteMagnitude),
                                                                options: [.usesLineFragmentOrigin], attributes: [.font: font], context: nil)
            return Int(box.height.rounded(.up))
        }
        let capped = height(.accessibilityMedium)
        let largest = height(.accessibilityExtraExtraExtraLarge)
        let atCap = abs(Int(frame.height) - capped) < abs(Int(frame.height) - largest)
        let signIn = button("Continue with ChatGPT")
        let notNow = button("Not now")
        let reach = signIn.exists && signIn.isHittable && notNow.exists && notNow.isHittable
        let spans = [headline, signIn, notNow].filter(\.exists).map(\.frame).reduce(CGRect.null) { $0.union($1) }
        let verdict = atCap && reach ? "HOLDS" : atCap ? "PARTLY, its buttons can't both be tapped" : "FAILS, it grew past the first accessibility size"
        print("EVE CHECK \(check): \(verdict). Its headline is \(Int(frame.height)) points tall in \(Int(frame.width)); set at the first accessibility size it would be \(capped), at the largest \(largest). Its words and buttons run from y=\(Int(spans.minY)) to y=\(Int(spans.maxY)) of \(Int(display.height)); Continue with ChatGPT and Not now \(reach ? "can both be tapped" : "can't both be tapped")")
        // The skeptic's find in the last check: Not now was 92 by 30 points.
        if notNow.exists {
            let size = notNow.frame
            print("EVE CHECK the card's Not now is at least 44 points tall, the least Apple asks for a tap: \(size.height >= 44 ? "HOLDS" : "FAILS"), it is \(Int(size.width)) by \(Int(size.height)) points at \(Self.place(size))")
        }
    }

    // MARK: Known problems from the last check, and this round's new steps

    /// The room either side of “Continue with ChatGPT”'s logo and words.
    /// Known and cosmetic: in the last check the logo touched the button's
    /// left edge and the words ran almost to its right.
    @MainActor
    private func checkSignInPadding() {
        let check = "“Continue with ChatGPT” has room either side at this text size"
        let start = button("Continue with ChatGPT")
        guard start.exists, let span = inkSpan(in: start.frame, of: XCUIScreen.main.screenshot()) else {
            print("EVE CHECK \(check): CANNOT TELL, the button or its words weren't found")
            return
        }
        let left = Int(span.left.rounded())
        let right = Int(span.right.rounded())
        print("EVE CHECK \(check): \(min(left, right) >= 12 ? "GONE" : "STILL THERE (known, cosmetic)"). In the button at \(Self.place(start.frame)), its logo and words leave \(left) points on the left and \(right) on the right")
    }

    /// The library row's source icon and unread dot. Known and cosmetic: in
    /// the last check they stayed 15 by 14 and 6 by 6 points at this text
    /// size, beside words that had grown.
    @MainActor
    private func checkRowMarks() {
        guard let root = try? app.snapshot() else { return }
        var icon: CGRect?
        var dot: CGRect?
        func visit(_ node: any XCUIElementSnapshot, inCell: Bool) {
            let cell = inCell || node.elementType == .cell
            if cell, icon == nil, node.elementType == .image, node.label.isEmpty, !node.frame.isEmpty { icon = node.frame }
            if cell, dot == nil, node.label == "New", node.elementType != .button, !node.frame.isEmpty { dot = node.frame }
            for child in node.children { visit(child, inCell: cell) }
        }
        visit(root, inCell: false)
        let size = { (frame: CGRect?) in frame.map { "\(Int($0.width)) by \(Int($0.height)) points" } ?? "not found" }
        let small = [icon, dot].compactMap { $0 }.filter { $0.height < Self.grown }
        let verdict = icon == nil && dot == nil ? "CANNOT TELL, neither was found" : small.isEmpty ? "GONE" : "STILL THERE (known, cosmetic)"
        print("EVE CHECK the library's source icon and unread dot grow with the text size: \(verdict). The icon is \(size(icon)) and the dot \(size(dot)), beside words \(Int(Self.grown)) points tall or more")
    }

    /// Settings' Done, at the bottom. Known: Apple's audit said its text
    /// size was partly unsupported, and it stayed 74 by 36 points.
    @MainActor
    private func checkDoneGrows() {
        let done = button("Done")
        let flagged = (auditIssues["Settings, at the bottom"] ?? []).filter { $0.hasPrefix("Dynamic Type") && $0.contains("“Done”") }
        let verdict = !done.exists ? "CANNOT TELL, no Done" : flagged.isEmpty ? "GONE" : "STILL THERE (known)"
        print("EVE CHECK Settings' Done grows with the text size: \(verdict). Done is at \(done.exists ? Self.place(done.frame) : "nowhere"); Apple's audit \(flagged.isEmpty ? "doesn't flag its Dynamic Type" : "flags it: " + flagged.joined(separator: "; "))")
    }

    /// The More menu's last item. Known, iOS's own menu: in the last check
    /// “Copy the supercut” was cut by the menu's lower edge.
    @MainActor
    private func checkMenuWhole() {
        let check = "the More menu shows “Copy the supercut” whole"
        let item = button("Copy the supercut")
        guard item.exists, !onScreen(item.frame).isNull else {
            print("EVE CHECK \(check): CANNOT TELL, the item isn't on screen")
            return
        }
        let lines = read(onScreen(item.frame), in: XCUIScreen.main.screenshot()) ?? []
        let whole = lines.joined(separator: " ").lowercased().contains("supercut")
        print("EVE CHECK \(check): \(whole ? "GONE" : "STILL THERE (known, iOS's own menu)"). The item is at \(Self.place(item.frame)); read off the screen: \(lines.isEmpty ? "nothing" : Self.quoted(lines))")
    }

    /// Whether the open contents show the chapter marked as current with
    /// its heading at the top of the list.
    @MainActor
    private func currentChapterAtTop() -> String {
        let current = app.buttons.matching(NSPredicate(format: "selected == true AND label CONTAINS %@", " min, ")).firstMatch
        guard current.exists else { return "FAILS, no chapter is marked as the one she's reading" }
        let list = app.scrollViews.containing(NSPredicate(format: "label BEGINSWITH %@", "Contents, ")).firstMatch
        let top = list.exists ? list.frame.minY : sheetTop()
        let frame = current.frame
        let heading = chapters().first { abs($0.row.minY - frame.minY) < 2 }?.titleFrame ?? frame
        let atTop = frame.minY >= top - 1 && frame.minY < top + 100
        let shown = heading.minY >= top - 1 && heading.maxY <= display.height - 16
        let verdict = atTop && shown ? "HOLDS" : shown ? "PARTLY, its heading shows, but not at the top" : "FAILS, its heading is off the sheet"
        return "\(verdict). The chapter marked as current is “\(current.label.prefix(60))…” at \(Self.place(frame)), its heading at \(Self.place(heading)), and the list starts at y=\(Int(top))"
    }

    /// Continue with ChatGPT on the reader's card, iOS's question, the
    /// stand-in's sign-in, then OpenAI's notice, as she goes through them.
    @MainActor
    private func signIn() -> Bool {
        let start = button("Continue with ChatGPT")
        guard start.exists, reach(start, on: "the reader's ChatGPT card") else { return false }
        start.tap()
        allowSignInSheet(timeout: 20)
        let gotIt = app.buttons["Got it"]
        guard gotIt.waitForExistence(timeout: 45) else {
            shot("no notice after signing in")
            XCTFail("OpenAI's notice never showed after signing in from the reader")
            return false
        }
        sleep(1)
        shot("signed in, OpenAI's notice")
        // At this size the notice scrolls, with Got it below the fold.
        for _ in 1...3 where !gotIt.isHittable {
            drag(from: 0.75, to: 0.35)
            sleep(1)
        }
        gotIt.tap()
        _ = gotIt.waitForNonExistence(timeout: 10)
        return true
    }

    /// The stand-in's notes, once in: Supercut then says its minutes.
    @MainActor
    private func notesReady() -> Bool {
        let supercut = button("Supercut")
        let start = Date()
        while Date().timeIntervalSince(start) < 60 {
            if supercut.exists, let value = supercut.value as? String, value.contains("minute") {
                sleep(1)
                shot("the piece with bullets, its notes in")
                print("EVE STEP the notes came in \(seconds(since: start)) after the notice closed: Supercut says “\(value)”")
                return true
            }
            Thread.sleep(forTimeInterval: 1)
        }
        shot("the piece with bullets, no notes after a minute")
        XCTFail("The lenses never got their notes after signing in")
        return false
    }

    /// The first list's four bullets, by their first words.
    private static let firstBullets = ["Water at dawn", bullet, "Water less often", "Check the soil"]

    private static func isFirstBullet(_ label: String) -> Bool {
        let words = bare(label)
        return firstBullets.contains { words.hasPrefix($0) }
    }

    /// In Read, the page dragged until one of the first list's bullets is
    /// what she reads at the top, its first line just under the top bar, with
    /// the lenses showing. The page runs on past the finger, even after a
    /// stroke held still at its end: in run 1 strokes of 250 to 400 points
    /// moved it 250 to 420 points further, and the bullet swung past the top
    /// 7 times. So plain strokes while it is far off, then slow ones, each cut
    /// by how far the last slow one ran on. The lenses come back only after
    /// the page is pulled down 44 points (ReaderController.scrolled), and a
    /// pull to show them later would move the bullet, so on the way up it
    /// aims past the top, and the last stroke is a pull down of 60 or more.
    @MainActor
    private func bringBulletToTheTop() -> Bool {
        let target = Self.pageTop - 10
        let lenses = button("Read")
        var strokes: [String] = []
        var runOn: CGFloat = 0
        var last: (label: String, y: CGFloat, asked: CGFloat, slow: Bool)?
        for _ in 1...14 {
            let seen = pageElements()
            let bullets = seen.filter { Self.isFirstBullet($0.label) }
            guard !bullets.isEmpty else {
                shot("the piece with bullets, no bullet")
                XCTFail("The page has no “\(Self.bullet)”")
                return false
            }
            if let stroke = last, let now = bullets.first(where: { $0.label == stroke.label }) {
                let moved = (stroke.y - now.frame.minY) * (stroke.asked > 0 ? 1 : -1)
                strokes.append("\(stroke.slow ? "slow " : "")\(Int(abs(stroke.asked))) \(stroke.asked > 0 ? "up" : "down"), moved \(Int(moved))")
                if stroke.slow { runOn = min(max(moved - abs(stroke.asked), 0), 400) }
            }
            let showing = lenses.exists && lenses.isHittable
            if let top = topOfPage(seen), Self.isFirstBullet(top.label), top.frame.minY >= target - 40, showing {
                shot("the piece with bullets in Read, a bullet at the top")
                print("EVE STEP in Read, the bullet “\(Self.bare(top.label).prefix(40))…” is at \(Self.place(top.frame)), at the top of the page, after \(strokes.count) strokes: \(strokes.joined(separator: "; "))")
                return true
            }
            guard let aim = bullets.min(by: { abs($0.frame.minY - target) < abs($1.frame.minY - target) }) else { return false }
            let distance = aim.frame.minY - target
            let slow = abs(distance) < 700
            let asked: CGFloat
            if slow {
                // Up past the top while the lenses are hidden or the bullet is
                // low, so a pull down of 60 or more comes last.
                let goal = distance > 0 || (!showing && distance > -60) ? distance + 100 : distance
                let size = min(max(abs(goal) - runOn, 60), 460)
                asked = goal > 0 ? size : -size
            } else {
                asked = distance > 0 ? 480 : -480
            }
            let from = asked > 0 ? display.height - 170 : Self.pageTop + 60
            if slow {
                dragAt(from: from, to: from - asked, velocity: 300, hold: 1)
            } else {
                dragAt(from: from, to: from - asked)
            }
            last = (aim.label, aim.frame.minY, asked, slow)
            Thread.sleep(forTimeInterval: slow ? 1 : 1.5)
        }
        shot("the piece with bullets, the bullet not at the top")
        print("EVE STEP in Read, no bullet came to the top in \(strokes.count) strokes: \(strokes.joined(separator: "; "))")
        return false
    }

    /// How far a control's words and pictures stay from its left and right
    /// edges, in points, measured off a screenshot across the middle of its
    /// height, clear of its rounded corners.
    @MainActor
    private func inkSpan(in frame: CGRect, of screenshot: XCUIScreenshot) -> (left: CGFloat, right: CGFloat)? {
        // Two points in from each side, past the edge's smoothing.
        let band = frame.insetBy(dx: 2, dy: frame.height * 0.2)
        guard let crop = crop(band, of: screenshot), let pixels = rgba(crop) else { return nil }
        let width = crop.width
        let height = crop.height
        let scale = CGFloat(width) / band.width
        func colour(_ x: Int, _ y: Int) -> RGB {
            let i = (y * width + x) * 4
            return RGB(r: Double(pixels[i]), g: Double(pixels[i + 1]), b: Double(pixels[i + 2]))
        }
        // The fill: the colour at most sampled points.
        var counts: [Int: Int] = [:]
        for y in stride(from: 0, to: height, by: 3) {
            for x in stride(from: 0, to: width, by: 3) {
                let i = (y * width + x) * 4
                counts[(Int(pixels[i]) >> 3) << 10 | (Int(pixels[i + 1]) >> 3) << 5 | Int(pixels[i + 2]) >> 3, default: 0] += 1
            }
        }
        guard let key = counts.max(by: { $0.value < $1.value })?.key else { return nil }
        let fill = RGB(r: Double((key >> 10) << 3), g: Double(((key >> 5) & 31) << 3), b: Double((key & 31) << 3))
        let inked = { (x: Int) in stride(from: 0, to: height, by: 2).contains { RGB.contrast(colour(x, $0), fill) >= 2 } }
        guard let first = (0..<width).first(where: inked), let last = (0..<width).reversed().first(where: inked) else { return nil }
        return (CGFloat(first) / scale + 2, CGFloat(width - 1 - last) / scale + 2)
    }

    // MARK: Reading the screen

    /// Whether the words in a frame show whole, read off a screenshot.
    @MainActor
    private func wordsVerdict(_ frame: CGRect, holding label: String, in screenshot: XCUIScreenshot) -> String {
        guard let lines = read(frame, in: screenshot), !lines.isEmpty else {
            return "CANNOT TELL, Vision couldn't read the words off the screen"
        }
        let broken = Self.brokenWords(lines, of: label)
        if !broken.isEmpty { return "STILL THERE, read as \(Self.quoted(lines)): \(broken.joined(separator: ", "))" }
        let found = Set(Self.tokens(lines.joined(separator: " ")))
        let words = Self.tokens(label)
        if words.filter({ found.contains($0) }).count * 2 < words.count {
            return "CANNOT TELL, read only \(Self.quoted(lines))"
        }
        return "GONE, read as \(Self.quoted(lines)), every word whole"
    }

    /// The lines of words in part of a screenshot, top to bottom, as Vision
    /// reads them; nil when Vision can't.
    @MainActor
    private func read(_ frame: CGRect, in screenshot: XCUIScreenshot) -> [String]? {
        recognize(frame, in: screenshot)?.map(\.words)
    }

    /// The lines of words in part of a screenshot, top to bottom, each with
    /// the screen's x where it starts; nil when Vision can't read them.
    @MainActor
    private func recognize(_ frame: CGRect, in screenshot: XCUIScreenshot) -> [(words: String, x: CGFloat)]? {
        let area = frame.insetBy(dx: -4, dy: -3)
        let shown = area.intersection(display)
        guard let crop = crop(area, of: screenshot) else { return nil }
        func request(onProcessor: Bool) -> VNRecognizeTextRequest {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            // Corrected words would hide the broken ones.
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US"]
            // The simulator has no Neural Engine, and CI's Mac no graphics
            // processor for it, so Vision reads on the processor first.
            if onProcessor, let devices = try? request.supportedComputeStageDevices[.main],
               let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) {
                request.setComputeDevice(cpu, for: .main)
            }
            return request
        }
        var done: VNRecognizeTextRequest?
        for onProcessor in [true, false] {
            let attempt = request(onProcessor: onProcessor)
            do {
                try VNImageRequestHandler(cgImage: crop, options: [:]).perform([attempt])
                done = attempt
                break
            } catch {
                print("EVE READ \(Self.place(frame)): Vision couldn't read it\(onProcessor ? " on the processor" : ""), \(error)")
            }
        }
        guard let done else { return nil }
        let lines = (done.results ?? [])
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            .compactMap { line in
                line.topCandidates(1).first.map { (words: $0.string, x: shown.minX + line.boundingBox.minX * shown.width) }
            }
        print("EVE READ \(Self.place(frame)): \(lines.isEmpty ? "nothing" : Self.quoted(lines.map(\.words)))")
        return lines
    }

    /// Part of a screenshot, given in the screen's points.
    @MainActor
    private func crop(_ frame: CGRect, of screenshot: XCUIScreenshot) -> CGImage? {
        guard let image = screenshot.image.cgImage else { return nil }
        let scale = CGFloat(image.width) / display.width
        let area = frame.intersection(display)
        guard !area.isNull, area.width >= 4, area.height >= 4 else { return nil }
        return image.cropping(to: CGRect(x: area.minX * scale, y: area.minY * scale, width: area.width * scale, height: area.height * scale).integral)
    }

    private struct RGB {
        let r: Double
        let g: Double
        let b: Double

        var hex: String { String(format: "#%02X%02X%02X", Int(r.rounded()), Int(g.rounded()), Int(b.rounded())) }

        /// Relative luminance, as WCAG counts it.
        var luminance: Double {
            func channel(_ value: Double) -> Double {
                let share = value / 255
                return share <= 0.04045 ? share / 12.92 : pow((share + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
        }

        static func contrast(_ one: RGB, _ other: RGB) -> Double {
            let a = one.luminance
            let b = other.luminance
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
    }

    /// A part of the screen's background, as its commonest colour, and its
    /// text, as the commonest colour clearly different from it.
    private struct Colours: CustomStringConvertible {
        let background: RGB
        let text: RGB
        var ratio: Double { RGB.contrast(text, background) }
        var description: String { "\(text.hex) on \(background.hex), \(String(format: "%.1f", ratio)):1" }
    }

    @MainActor
    private func colours(in frame: CGRect, of screenshot: XCUIScreenshot) -> Colours? {
        guard let crop = crop(frame, of: screenshot), let pixels = rgba(crop) else { return nil }
        let width = crop.width
        let height = crop.height
        // Colours counted at 5 bits a channel, every other pixel each way,
        // with their sums for an average.
        var buckets: [Int: (count: Int, r: Int, g: Int, b: Int)] = [:]
        for y in stride(from: 0, to: height, by: 2) {
            for x in stride(from: 0, to: width, by: 2) {
                let i = (y * width + x) * 4
                let r = Int(pixels[i])
                let g = Int(pixels[i + 1])
                let b = Int(pixels[i + 2])
                let key = (r >> 3) << 10 | (g >> 3) << 5 | b >> 3
                let old = buckets[key] ?? (0, 0, 0, 0)
                buckets[key] = (old.count + 1, old.r + r, old.g + g, old.b + b)
            }
        }
        func average(_ bucket: (count: Int, r: Int, g: Int, b: Int)) -> RGB {
            let count = Double(bucket.count)
            return RGB(r: Double(bucket.r) / count, g: Double(bucket.g) / count, b: Double(bucket.b) / count)
        }
        guard let commonest = buckets.values.max(by: { $0.count < $1.count }) else { return nil }
        let background = average(commonest)
        let inks = buckets.values.filter { RGB.contrast(average($0), background) >= 1.3 }
        guard let ink = inks.max(by: { $0.count < $1.count }) else { return nil }
        return Colours(background: background, text: average(ink))
    }

    /// An image's pixels in sRGB, four bytes each, top row first.
    private func rgba(_ image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    /// The largest text size there is, for measuring words as iOS sets them.
    @MainActor
    private static var largest: UITraitCollection {
        UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
    }

    @MainActor
    private static func width(_ words: String, _ font: UIFont) -> CGFloat {
        (words as NSString).size(withAttributes: [.font: font]).width
    }

    private static func tokens(_ words: String) -> [String] {
        words.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-‐–—/")))
            .map { $0.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols)) }
            .filter { !$0.isEmpty }
    }

    /// Words the screen's lines break in two or cut short, given the words
    /// the element holds.
    private static func brokenWords(_ lines: [String], of label: String) -> [String] {
        let words = Set(tokens(label))
        var broken: [String] = []
        for line in lines {
            if line.contains("…") || line.contains("...") {
                broken.append("“\(line)” stops short")
                continue
            }
            // One letter alone is more likely a speck than half a word.
            for token in tokens(line) where !words.contains(token) && token.count >= 2 {
                if words.contains(where: { $0.count > token.count && ($0.hasPrefix(token) || $0.hasSuffix(token)) }) {
                    broken.append("“\(token)” is part of a word")
                }
            }
        }
        return broken
    }

    private static func quoted(_ lines: [String]) -> String {
        lines.map { "“\($0)”" }.joined(separator: " / ")
    }

    // MARK: Looking

    /// What's on screen, three ways. The audit is slow on the reader's page,
    /// so screens of the page alone skip it.
    @MainActor
    private func look(_ screen: String, audit types: XCUIAccessibilityAuditType? = .all) {
        inspect(screen)
        names(screen)
        if let types { audit(screen, types) }
    }

    /// Every element on screen from one snapshot, with what a person would
    /// trip on flagged. Text inside the page is listed only while on screen.
    /// Then whether the words on screen have grown with the text size.
    @MainActor
    private func inspect(_ screen: String) {
        let started = Date()
        let root: any XCUIElementSnapshot
        do {
            root = try app.snapshot()
        } catch {
            print("EVE LOOK \(screen): no snapshot, \(error)")
            return
        }
        let bounds = root.frame
        var lines: [String] = []
        var flagged = 0
        var native: [(label: String, frame: CGRect)] = []
        let controls: [XCUIElement.ElementType] = [.button, .link, .switch, .toggle, .slider, .stepper, .textField, .menuItem, .segmentedControl]
        let shown: [XCUIElement.ElementType] = [.staticText, .image, .webView, .navigationBar, .sheet, .alert, .cell, .scrollView, .collectionView]
        // Words on screen, Spine's own and the page's, and those too short to
        // have grown. The lens bar and the time left stop growing by design.
        var spineTexts = 0
        var pageTexts = 0
        var capped = 0
        var smallInSpine: [String] = []
        var smallOnPage: [String] = []
        var smallest: (label: String, height: CGFloat)?

        // A control inside a named control is part of it, as a switch is of
        // its row: VoiceOver reads the outer one.
        func visit(_ node: any XCUIElementSnapshot, depth: Int, inPage: Bool, insideNamedControl: Bool, around: String?, inDemo: Bool, system: Bool) {
            let type = node.elementType
            let frame = node.frame
            let page = inPage || type == .webView
            let label = node.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let control = controls.contains(type)
            let visible = !frame.isEmpty && frame.intersects(bounds)
            let demo = inDemo || node.label == Self.demo
            let bar = system || type == .navigationBar || type == .menu || type == .menuItem
            if !frame.isEmpty, control || !label.isEmpty || shown.contains(type), visible || !page {
                var flags: [String] = []
                if !visible {
                    flags.append("OFF SCREEN")
                } else if !bounds.contains(frame) {
                    flags.append("PARTLY OFF SCREEN")
                }
                if control, visible, !insideNamedControl, frame.width < 44 || frame.height < 44 {
                    flags.append("SMALL \(Int(frame.width))x\(Int(frame.height))")
                }
                if control, label.isEmpty, !insideNamedControl {
                    flags.append("NO NAME")
                }
                if !flags.isEmpty { flagged += 1 }
                // Words inside a named control are part of it, not drawn over it.
                if !page, visible, !insideNamedControl, type == .staticText || control { native.append((label, frame)) }
                let words = label.replacingOccurrences(of: "\n", with: " / ")
                let shortened = words.count > 90 ? String(words.prefix(90)) + "…" : words
                let value = (node.value as? String).map { $0.isEmpty || $0 == label ? "" : " = \($0.prefix(40))" } ?? ""
                let indent = String(repeating: " ", count: min(depth, 14))
                lines.append("\(indent)\(Self.typeName(type)) “\(shortened)”\(value) \(Self.place(frame))\(flags.isEmpty ? "" : "  <- " + flags.joined(separator: ", "))")
            }
            if type == .staticText, visible, !label.isEmpty, !demo, !bar {
                let words = "“\(label.prefix(30))” \(Int(frame.height))"
                if let around, Self.lenses.contains(around) || around.hasSuffix("left. Contents") || around == "Finished. Contents" {
                    capped += 1
                } else if page {
                    pageTexts += 1
                    if frame.height < Self.grown { smallOnPage.append(words) }
                } else {
                    spineTexts += 1
                    if frame.height < Self.grown { smallInSpine.append(words) }
                    if frame.height < (smallest?.height ?? .infinity) { smallest = (label, frame.height) }
                }
            }
            if control {
                let said = [label, (node.value as? String) ?? ""]
                for words in said where words.contains("minute") { minutes.insert(words) }
            }
            let named = control && !label.isEmpty
            for child in node.children {
                visit(child, depth: depth + 1, inPage: page, insideNamedControl: insideNamedControl || named,
                      around: named ? label : around, inDemo: demo, system: bar)
            }
        }
        visit(root, depth: 0, inPage: false, insideNamedControl: false, around: nil, inDemo: false, system: false)

        // Words or controls drawn over each other, outside the page.
        var overlaps: [String] = []
        for (index, first) in native.enumerated() {
            for second in native.dropFirst(index + 1) {
                let shared = first.frame.intersection(second.frame)
                guard !shared.isNull, !first.frame.contains(second.frame), !second.frame.contains(first.frame) else { continue }
                let smaller = min(first.frame.width * first.frame.height, second.frame.width * second.frame.height)
                if smaller > 0, shared.width * shared.height > smaller * 0.15 {
                    overlaps.append("“\(first.label.prefix(40))” and “\(second.label.prefix(40))” share \(Int(shared.width))x\(Int(shared.height))")
                }
            }
        }

        print("EVE LOOK \(screen): \(lines.count) elements, \(flagged) flagged, \(overlaps.count) overlaps, screen \(Int(bounds.width))x\(Int(bounds.height)), \(seconds(since: started))")
        print(lines.map { "EVE LOOK | \($0)" }.joined(separator: "\n"))
        for overlap in overlaps { print("EVE LOOK \(screen): OVERLAP \(overlap)") }
        grabberOverlaps += overlaps.filter { $0.contains("Sheet Grabber") }.map { "\(screen): \($0)" }

        guard spineTexts + pageTexts > 0 else { return }
        let least = Int(Self.grown)
        var check = "EVE CHECK small text grows with the text size, \(screen): "
        if spineTexts == 0 {
            check += "CANNOT TELL for Spine's own words, none on screen"
        } else if smallInSpine.isEmpty {
            check += "GONE, all \(spineTexts) of Spine's own texts on screen are \(least) points tall or more"
            if let smallest { check += ", the smallest “\(smallest.label.prefix(30))” at \(Int(smallest.height))" }
        } else {
            check += "STILL THERE, \(smallInSpine.count) of Spine's \(spineTexts) texts on screen are under \(least) points: \(smallInSpine.joined(separator: ", "))"
        }
        if pageTexts > 0 {
            check += smallOnPage.isEmpty
                ? "; on the page, all \(pageTexts) texts are \(least) or more"
                : "; on the page, \(smallOnPage.count) of \(pageTexts) texts are under \(least): \(smallOnPage.prefix(8).joined(separator: ", "))"
        }
        if capped > 0 { check += "; \(capped) in the lens bar or the time left stop growing at xxxLarge by design" }
        print(check)
    }

    /// Every button on screen has a name, as Journey's own check asks, from
    /// one snapshot: asking each button in turn took 104 seconds over these
    /// screens in run 3 of the final check, and the run must end within CI's
    /// 45 minutes. A button inside a named one is part of it, as VoiceOver
    /// reads it.
    @MainActor
    private func names(_ screen: String) {
        let started = Date()
        guard let root = try? app.snapshot() else {
            print("EVE NAMES \(screen): no snapshot")
            return
        }
        var count = 0
        var unnamed: [String] = []
        func visit(_ node: any XCUIElementSnapshot, insideNamed: Bool) {
            let named = !node.label.trimmingCharacters(in: .whitespaces).isEmpty
            if node.elementType == .button, !insideNamed, !node.frame.isEmpty, node.frame.intersects(display) {
                count += 1
                if !named { unnamed.append(Self.place(node.frame)) }
            }
            for child in node.children { visit(child, insideNamed: insideNamed || node.elementType == .button && named) }
        }
        visit(root, insideNamed: false)
        XCTAssertTrue(unnamed.isEmpty, "On \(screen), \(unnamed.count) buttons have no name, at \(unnamed.joined(separator: ", "))")
        print("EVE NAMES \(screen): \(count) buttons on screen, \(unnamed.isEmpty ? "all named" : "\(unnamed.count) without a name, at \(unnamed.joined(separator: ", "))"), \(seconds(since: started))")
    }

    /// Apple's accessibility audit of what's on screen. Issues are printed,
    /// not recorded as failures, so the journey's own failures stay readable.
    /// The first issues of each screen are located from a snapshot of their
    /// element; the rest are counted. Then how the counts compare with 8
    /// December's.
    @MainActor
    private func audit(_ screen: String, _ types: XCUIAccessibilityAuditType) {
        let started = Date()
        var count = 0
        var kinds: [String: Int] = [:]
        var explained: Set<String> = []
        var flagged: [String] = []
        do {
            try app.performAccessibilityAudit(for: types) { issue in
                count += 1
                let kind = Self.auditName(issue.auditType)
                kinds[kind, default: 0] += 1
                var element = "no element"
                if let found = issue.element {
                    if count <= 30, let snapshot = try? found.snapshot() {
                        let words = snapshot.label.replacingOccurrences(of: "\n", with: " / ")
                        element = "\(Self.typeName(snapshot.elementType)) “\(words.prefix(70))” \(Self.place(snapshot.frame))"
                    } else {
                        element = String(describing: found)
                    }
                }
                print("EVE AUDIT \(screen) #\(count) \(kind): \(issue.compactDescription) | \(element)")
                flagged.append("\(kind): \(element)")
                if !explained.contains(kind) {
                    explained.insert(kind)
                    print("EVE AUDIT \(screen) about \(kind): \(issue.detailedDescription)")
                }
                return true
            }
        } catch {
            print("EVE AUDIT \(screen): the audit couldn't run, \(error)")
        }
        auditIssues[screen, default: []] += flagged
        let summary = kinds.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        print("EVE AUDIT \(screen): \(count) issues\(summary.isEmpty ? "" : " (\(summary))"), \(seconds(since: started))")
        if let before = Self.dynamicTypeBefore[screen], types.contains(.dynamicType) {
            print("EVE CHECK Apple's audit of Dynamic Type, \(screen): \(kinds["Dynamic Type"] ?? 0) issues now, \(before) on 8 December")
        }
        if let before = Self.contrastBefore[screen], types.contains(.contrast) {
            print("EVE CHECK Apple's audit of contrast, \(screen): \(kinds["contrast"] ?? 0) issues now, \(before) on 8 December")
        }
    }

    private func seconds(since start: Date) -> String {
        String(format: "%.1fs", Date().timeIntervalSince(start))
    }

    private static func place(_ frame: CGRect) -> String {
        "\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
    }

    private static func auditName(_ type: XCUIAccessibilityAuditType) -> String {
        switch type {
        case .contrast: "contrast"
        case .elementDetection: "element detection"
        case .hitRegion: "hit region"
        case .sufficientElementDescription: "description"
        case .dynamicType: "Dynamic Type"
        case .textClipped: "clipped text"
        case .trait: "trait"
        default: "audit \(type.rawValue)"
        }
    }

    private static func typeName(_ type: XCUIElement.ElementType) -> String {
        switch type {
        case .application: "App"
        case .window: "Window"
        case .other: "Other"
        case .button: "Button"
        case .link: "Link"
        case .staticText: "Text"
        case .image: "Image"
        case .switch: "Switch"
        case .toggle: "Toggle"
        case .cell: "Cell"
        case .webView: "WebView"
        case .navigationBar: "NavBar"
        case .sheet: "Sheet"
        case .alert: "Alert"
        case .scrollView: "ScrollView"
        case .collectionView: "CollectionView"
        case .table: "Table"
        case .slider: "Slider"
        case .stepper: "Stepper"
        case .textField: "TextField"
        case .menu: "Menu"
        case .menuItem: "MenuItem"
        case .segmentedControl: "Segmented"
        case .picker: "Picker"
        case .toolbar: "Toolbar"
        case .statusBar: "StatusBar"
        case .incrementArrow: "Increment"
        case .decrementArrow: "Decrement"
        default: "Type\(type.rawValue)"
        }
    }
}

/// A web page served from the test runner, for a piece no site offers as
/// plainly. The simulator shares the Mac's network, so Spine reaches it at
/// 127.0.0.1, on a port the system picks (as ChatGPTJourney's SilentServer
/// does). It answers every address with the page, and lives as long as the
/// test runner.
final class PageServer: Sendable {
    let port: UInt16

    init?(page: String) {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(listener, generic, length) == 0
                    && listen(listener, 16) == 0
                    && getsockname(listener, generic, &length) == 0
            }
        }
        guard ready else {
            close(listener)
            return nil
        }
        port = UInt16(bigEndian: address.sin_port)
        let body = Data(page.utf8)
        let thread = Thread {
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else {
                    usleep(100_000)
                    continue
                }
                PageServer.answer(client, with: body)
            }
        }
        thread.start()
    }

    /// One request: its head read, then the page, then the connection closed.
    private static func answer(_ client: Int32, with body: Data) {
        var on: Int32 = 1
        // A closed connection mustn't end the test runner with SIGPIPE.
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var wait = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var request = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while request.count < 65536 {
            let count = recv(client, &chunk, chunk.count, 0)
            guard count > 0 else { break }
            request += chunk.prefix(count)
            // Spine asks over https first: a TLS hello, which nothing here speaks.
            if request.first == 0x16 {
                close(client)
                return
            }
            if String(decoding: request, as: UTF8.self).contains("\r\n\r\n") { break }
        }
        let line = String(decoding: request.prefix(200), as: UTF8.self)
        let found = !line.hasPrefix("GET /favicon")
        let content = found ? body : Data()
        let head = "HTTP/1.1 \(found ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(content.count)\r\nConnection: close\r\n\r\n"
        let response = Data(head.utf8) + content
        response.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = send(client, bytes.baseAddress! + sent, bytes.count - sent, 0)
                guard count > 0 else { break }
                sent += count
            }
        }
        // Closed gently: the reader reads to the end before the socket goes.
        shutdown(client, SHUT_WR)
        while recv(client, &chunk, chunk.count, 0) > 0 {}
        close(client)
    }
}
