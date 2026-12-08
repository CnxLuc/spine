import XCTest

/// Ana got Spine's TestFlight link from Luc. She has an iPhone and ChatGPT
/// Free, doesn't know what Plus is, and wants to see what Spine is before she
/// gives it anything. She goes through the first screens without signing in,
/// opens the sample essay, tries each lens, changes how the page looks, finds
/// the contents and the reading notes, and reads Settings. Last, still without
/// an account, she asks ChatGPT to read the sample again.
///
/// The tests run in order, each from a new install, as one first evening.
/// Lines in ui-tests.log that start with ANA are this journey's notes; ANA TREE
/// lines list what was on screen where the journey needed to learn a label.
final class FirstRunJourney: Journey {
    static let lensNames = ["Read", "Skim", "Supercut", "Outline"]
    /// The reader's text size before Ana changes it, put back at the end.
    @MainActor static var startingSize = "19"
    /// Between the reader's top buttons and its lenses: where a finger can
    /// reach the page.
    static let pageTop: CGFloat = 130
    static let pageBottom: CGFloat = 760

    // MARK: Journeys

    /// The three first screens, without signing in, then the library and the
    /// sample essay in Skim, where a new reader starts.
    @MainActor
    func test1_MeetsSpineWithoutSigningIn() throws {
        launchAsNewInstall()

        // What Spine does.
        let next = button("Continue")
        guard next.waitForExistence(timeout: 30) else {
            return stuck("The first screen never showed Continue", at: "no first screen")
        }
        sleep(2)
        shot("first screen")
        inventory("first screen")
        sleep(3)
        shot("first screen, a few seconds later")
        checkButtonsHaveNames("the first screen")
        next.tap()

        // Who reads, and on what plan.
        guard staticText("Let ChatGPT read with you").waitForExistence(timeout: 10) else {
            return stuck("Continue didn't lead to the ChatGPT screen", at: "no ChatGPT screen")
        }
        sleep(2)
        shot("ChatGPT screen")
        inventory("ChatGPT screen")
        checkButtonsHaveNames("the ChatGPT screen")

        // Before giving Spine anything, she reads what it does with her things.
        readPrivacyPolicy()

        // She has ChatGPT Free and doesn't know what Plus is: not now.
        let notNow = button("Not now")
        guard notNow.waitForExistence(timeout: 10) else {
            return stuck("The ChatGPT screen has no Not now", at: "no Not now")
        }
        notNow.tap()

        // How to send Spine an article.
        let start = button("Start reading")
        guard start.waitForExistence(timeout: 10) else {
            return stuck("Not now didn't lead to the next screen", at: "stuck after Not now")
        }
        sleep(2)
        shot("share screen")
        checkButtonsHaveNames("the share screen")
        start.tap()

        // The library, with the sample essay.
        let sample = staticText("Self-Reliance")
        guard sample.waitForExistence(timeout: 15) else {
            return stuck("The library has no sample essay", at: "library without the sample")
        }
        sleep(2)
        shot("library")
        inventory("library")
        checkButtonsHaveNames("the library")

        guard openSample() else { return }
        shot("the sample opens")
        inventory("the sample opens")
        expectNotes(after: "opening the sample, signed out")

        // A faded paragraph comes back with a tap, and fades with another.
        tapFadedParagraph()
    }

    /// The sample essay in each lens: a pill opened in Supercut, a section
    /// note opened in Outline.
    @MainActor
    func test2_TriesEachLensOnTheSample() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineLens", "skim"])
        guard openSample() else { return }

        // Everything, as written.
        tapLens("Read")
        shot("Read")

        // Only the key sentences; the rest folds into pills.
        tapLens("Supercut")
        shot("Supercut")
        inventory("Supercut")
        openPill()

        // A note for each section.
        tapLens("Outline")
        shot("Outline")
        inventory("Outline")
        scrollPage(by: 0.4)
        shot("Outline, scrolled down")
        openSectionNote()

        tapLens("Skim")
        shot("Skim again")
        expectNotes(after: "trying every lens")
    }

    /// The appearance sheet, the contents, the reading notes, then Settings.
    @MainActor
    func test3_ChangesTheLookAndFindsHerWayAround() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineLens", "skim"])
        guard openSample() else { return }

        changeAppearance()
        useContents()
        readNotes(after: "using the contents")

        // Back to the library, then Settings.
        closeArticle()
        let settings = button("Settings")
        guard settings.waitForExistence(timeout: 10) else {
            return stuck("Closing the essay didn't lead back to the library", at: "no library after reading")
        }
        sleep(1)
        shot("library after reading")
        settings.tap()
        guard staticText("Who reads").waitForExistence(timeout: 10) else {
            return stuck("Settings never opened", at: "no Settings")
        }
        sleep(1)
        shot("Settings")
        inventory("Settings")
        checkButtonsHaveNames("Settings")
        let last = element("Source code")
        for page in 1...6 {
            app.swipeUp(velocity: .slow)
            sleep(1)
            shot("Settings, further down \(page)")
            if last.exists, last.isHittable { break }
        }
        inventory("Settings, at the bottom")
        let done = button("Done")
        if done.waitForExistence(timeout: 5) {
            done.tap()
            sleep(1)
            shot("library after Settings")
        } else {
            XCTFail("Settings has no Done")
        }
    }

    /// Without an account, she asks ChatGPT to read the sample again, says
    /// not now, and opens the sample once more.
    @MainActor
    func test4_AsksChatGPTToReadTheSampleWithoutAnAccount() throws {
        defer { putBackAsFound() }
        launchAsNewInstall(["-SpineOnboarded", "YES", "-SpineLens", "skim", "-SpineTheme", "auto", "-SpineSize", Self.startingSize])
        guard openSample() else { return }

        button("Reading notes").tap()
        let marker = notesMarker()
        guard marker.waitForExistence(timeout: 10) else {
            return stuck("Reading notes opened no sheet", at: "no reading notes")
        }
        sleep(1)
        shot("reading notes, signed out")
        let again = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "read again")).firstMatch
        if again.waitForExistence(timeout: 3), !again.isHittable {
            pullUpSheet()
        }
        guard again.exists, again.isHittable else {
            note("No Ask ChatGPT to read again for a signed-out reader")
            shot("reading notes, no read again")
            inventory("reading notes, no read again")
            closeSheet(marker, name: "the reading notes")
            return
        }
        again.tap()
        sleep(3)
        shot("after asking ChatGPT to read again")
        note("After asking ChatGPT to read again: \(glance().summary)")

        // Not now, on the card that asks her to sign in.
        let notNow = button("Not now")
        if notNow.waitForExistence(timeout: 5) {
            notNow.tap()
            sleep(2)
            shot("after Not now")
            note("After Not now: \(glance().summary)")
        } else {
            note("Nothing on the page offered Not now")
            shot("no Not now")
            inventory("no Not now")
        }
        // Signed out, asking again starts nothing, so the sample keeps its notes.
        expectNotes(after: "asking ChatGPT to read again while signed out")

        // Supercut, now: does it still work, or does it ask?
        tapLens("Supercut")
        shot("Supercut after asking")
        let sheet = notesMarker()
        if sheet.waitForExistence(timeout: 2) {
            inventory("the sheet from Supercut")
            closeSheet(sheet, name: "the sheet from Supercut")
            shot("after closing the sheet from Supercut")
            note("After closing the sheet from Supercut: \(glance().summary)")
        }

        // The sample, opened again.
        closeArticle()
        guard openSample() else { return }
        shot("the sample, opened again")
        expectNotes(after: "opening the sample again")
    }

    // MARK: Steps

    /// The privacy policy, from its link on the ChatGPT screen, then back.
    @MainActor
    private func readPrivacyPolicy() {
        let link = app.links.matching(NSPredicate(format: "label CONTAINS[c] %@", "Privacy")).firstMatch
        guard link.waitForExistence(timeout: 3) else {
            note("No Privacy policy link on the ChatGPT screen")
            return
        }
        note("Privacy policy link at \(link.frame)")
        link.tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        let opened = safari.wait(for: .runningForeground, timeout: 15)
        note("The privacy policy opened in Safari: \(opened)")
        // Safari's first launch on a new simulator is slow: wait for the policy's words.
        let words = safari.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "collects no data")).firstMatch
        let loaded = opened && words.waitForExistence(timeout: 30)
        note("The privacy policy's words showed in Safari: \(loaded)")
        sleep(1)
        shot("privacy policy")
        if loaded {
            safari.swipeUp()
            sleep(1)
            shot("privacy policy, further down")
        }
        app.activate()
        if !button("Not now").waitForExistence(timeout: 10) {
            shot("after the privacy policy")
            inventory("after the privacy policy")
        }
        sleep(1)
    }

    /// In Skim, a tap on a faded paragraph, then another on the same place.
    @MainActor
    private func tapFadedParagraph() {
        // Where the first faded sentence showed on an iPhone 17 Pro.
        var point = CGPoint(x: 201, y: 444)
        let faded = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "The soul always hears")).firstMatch
        if faded.waitForExistence(timeout: 5) {
            let frame = faded.frame
            note("The faded sentence is at \(frame)")
            if frame.midY > Self.pageTop, frame.midY < Self.pageBottom { point = CGPoint(x: frame.midX, y: frame.midY) }
        } else {
            note("No faded sentence found by its words; tapping where it showed before")
        }
        tap(at: point)
        sleep(2)
        shot("Skim, a faded paragraph tapped")
        note("After tapping the faded paragraph: \(glance().summary)")
        tap(at: point)
        sleep(2)
        shot("Skim, the same paragraph tapped again")
        note("After tapping it again: \(glance().summary)")
    }

    /// The first pill on screen in Supercut, opened with a tap.
    @MainActor
    private func openPill() {
        let pills = pageElements().filter {
            $0.type == .button && ($0.label.hasSuffix("Show the full text") || $0.label == "Show hidden text")
        }
        note("Supercut has \(pills.count) pills")
        guard let pill = pills.first(where: { $0.frame.minY > Self.pageTop && $0.frame.maxY < Self.pageBottom }) else {
            shot("Supercut, no pill in reach")
            XCTFail("Supercut shows no folded pill on screen")
            return
        }
        note("Tapping the pill “\(pill.label)” at \(pill.frame)")
        // A pill wraps like text: its last line starts at the left of the column.
        let frame = pill.frame
        tap(at: frame.height > 40 ? CGPoint(x: frame.minX + 14, y: frame.maxY - 12) : CGPoint(x: frame.midX, y: frame.midY))
        sleep(2)
        shot("Supercut, a pill opened")
        note("After tapping the pill: \(glance().summary)")
    }

    /// A section note on screen in Outline, opened with a tap.
    @MainActor
    private func openSectionNote() {
        let notes = pageElements().filter { $0.type == .button && $0.label.contains("Read the full section") }
        note("Outline has \(notes.count) section notes")
        guard let callout = notes.first(where: { $0.frame.midY > Self.pageTop + 40 && $0.frame.midY < Self.pageBottom - 40 }) else {
            shot("Outline, no note in reach")
            XCTFail("Outline shows no section note on screen")
            return
        }
        note("Opening the note “\(callout.label.prefix(90))” at \(callout.frame)")
        tap(at: CGPoint(x: callout.frame.midX, y: callout.frame.midY))
        sleep(2)
        shot("Outline, a section opened")
        note("After opening the section: \(glance().summary)")
    }

    /// Two themes, then the text two sizes larger, from the Aa sheet.
    @MainActor
    private func changeAppearance() {
        bringBackChrome()
        let appearance = button("Appearance")
        guard appearance.waitForExistence(timeout: 10) else {
            return stuck("The reader has no Appearance button", at: "no Appearance button")
        }
        appearance.tap()
        let auto = button("Auto theme")
        guard auto.waitForExistence(timeout: 10) else {
            return stuck("Appearance opened no sheet", at: "no appearance sheet")
        }
        sleep(1)
        shot("appearance sheet")
        inventory("appearance sheet")
        let size = textSize()
        if size.exists { Self.startingSize = size.label }
        for theme in ["Sepia", "Night"] {
            let swatch = button("\(theme) theme")
            guard swatch.waitForExistence(timeout: 5) else {
                XCTFail("The appearance sheet has no \(theme) theme")
                continue
            }
            swatch.tap()
            sleep(2)
            shot("\(theme) theme")
        }
        let larger = button("Larger text")
        if larger.waitForExistence(timeout: 5) {
            larger.tap()
            sleep(1)
            larger.tap()
            sleep(2)
            shot("text two sizes larger")
            note("Text size \(Self.startingSize) became \(textSize().exists ? textSize().label : "unknown")")
        } else {
            XCTFail("The appearance sheet has no Larger text")
        }
        closeSheet(auto, name: "the appearance sheet")
        sleep(1)
        shot("the page, in Night and larger")
    }

    /// Partway into the essay, a chapter chosen from the contents in Skim; then
    /// another in Outline, where chapters show their headings.
    @MainActor
    private func useContents() {
        scrollPage(by: 0.5)
        scrollPage(by: 0.5)
        bringBackChrome()
        sleep(1)
        shot("partway down, before the contents")
        note("Partway down in Skim, the first line on screen: \(firstLineOnScreen())")
        guard chooseChapter("Who is the Trustee?", landsOn: "The magnetism", in: "Skim") else { return }
        tapLens("Outline")
        chooseChapter("We must go alone", landsOn: "We must go alone", in: "Outline")
    }

    /// The contents, from the More menu, and a chapter chosen there. Says
    /// whether the chapter's first words then show near the top of the page.
    @MainActor
    @discardableResult
    private func chooseChapter(_ title: String, landsOn words: String, in lensName: String) -> Bool {
        bringBackChrome()
        let more = button("More")
        guard more.waitForExistence(timeout: 10) else {
            stuck("The reader has no More button", at: "no More button")
            return false
        }
        more.tap()
        let item = element("Contents")
        guard item.waitForExistence(timeout: 5) else {
            stuck("More has no Contents", at: "More without Contents")
            return false
        }
        sleep(1)
        shot("More menu, in \(lensName)")
        item.tap()
        let chapter = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch
        guard chapter.waitForExistence(timeout: 10) else {
            stuck("The contents never listed “\(title)”", at: "contents without chapters")
            closeSheet(contentsHeader(), name: "the contents")
            return false
        }
        sleep(1)
        shot("contents, in \(lensName)")
        if !chapter.isHittable {
            pullUpSheet()
            shot("contents, pulled up, in \(lensName)")
        }
        guard chapter.isHittable else {
            XCTFail("“\(title)” can't be tapped in the contents")
            closeSheet(contentsHeader(), name: "the contents")
            return false
        }
        chapter.tap()
        sleep(3)
        shot("\(lensName), after choosing \(title)")
        let landed = pageElements().contains {
            $0.type == .staticText && $0.label.hasPrefix(words) && $0.frame.minY > 60 && $0.frame.minY < 420
        }
        note("In \(lensName), after choosing “\(title)” in the contents, the first line on screen: \(firstLineOnScreen()); “\(words)” near the top: \(landed)")
        XCTAssertTrue(landed, "In \(lensName), choosing “\(title)” in the contents didn't bring “\(words)” near the top")
        return true
    }

    /// The reading notes, the whole sheet, then closed.
    @MainActor
    private func readNotes(after moment: String) {
        bringBackChrome()
        let notes = button("Reading notes")
        guard notes.waitForExistence(timeout: 10) else {
            return stuck("The reader has no Reading notes button", at: "no Reading notes button")
        }
        notes.tap()
        let marker = notesMarker()
        guard marker.waitForExistence(timeout: 10) else {
            return stuck("Reading notes opened no sheet", at: "no reading notes")
        }
        sleep(1)
        shot("reading notes, \(moment)")
        inventory("reading notes")
        pullUpSheet()
        shot("reading notes, pulled up")
        closeSheet(marker, name: "the reading notes")
        shot("after closing the reading notes")
        note("After closing the reading notes: \(glance().summary)")
    }

    // MARK: Moving around

    /// The sample essay, opened from the library, once its lenses show.
    @MainActor
    private func openSample() -> Bool {
        let sample = staticText("Self-Reliance")
        guard sample.waitForExistence(timeout: 20) else {
            stuck("The library has no sample essay", at: "no sample in the library")
            return false
        }
        sample.tap()
        guard lens("Skim").waitForExistence(timeout: 20) else {
            stuck("The sample essay never showed its lenses", at: "the sample never opened")
            return false
        }
        sleep(2)
        return true
    }

    @MainActor
    private func tapLens(_ name: String) {
        bringBackChrome()
        let segment = lens(name)
        guard segment.waitForExistence(timeout: 5), segment.isHittable else {
            return stuck("No \(name) lens to tap", at: "no \(name) lens")
        }
        segment.tap()
        sleep(2)
        if !lens(name).isSelected { note("\(name) isn't chosen after tapping it: \(glance().summary)") }
    }

    /// The reader's top buttons and lenses step aside while reading down; a
    /// person scrolls up a little to bring them back.
    @MainActor
    private func bringBackChrome() {
        let marker = button("Appearance")
        if marker.exists, marker.isHittable { return }
        note("The reader's buttons are hidden; scrolling up a little")
        scrollPage(by: -0.15)
        if !(marker.exists && marker.isHittable) { note("Still hidden after scrolling up: \(glance().summary)") }
    }

    /// Scrolls the page by a share of the screen's height, down for a positive
    /// share, with a finger on the page.
    @MainActor
    private func scrollPage(by share: CGFloat) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: share > 0 ? 0.7 : 0.4))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: share > 0 ? 0.7 - share : 0.4 - share))
        from.press(forDuration: 0.05, thenDragTo: to)
        sleep(2)
    }

    @MainActor
    private func closeArticle() {
        bringBackChrome()
        let back = app.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label == 'Back'")).firstMatch
        if back.waitForExistence(timeout: 5), back.isHittable {
            back.tap()
        } else {
            note("No back button; swiping from the edge")
            let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
            edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
        }
        sleep(1)
    }

    /// Pulls a sheet down by its grabber until something only the sheet has
    /// goes. It never drags the page underneath.
    @MainActor
    private func closeSheet(_ marker: XCUIElement, name: String) {
        for attempt in 1...3 where marker.exists {
            let grabber = button("Sheet Grabber")
            guard grabber.exists else {
                note("\(name) has no grabber to pull down")
                break
            }
            drag(from: grabber, by: app.frame.height)
            if marker.waitForNonExistence(timeout: 3) { break }
            note("\(name) still open after pull \(attempt)")
        }
        if marker.exists {
            shot("\(name) won't close")
            inventory("\(name) won't close")
            XCTFail("\(name) didn't close when pulled down by its grabber")
        }
        sleep(1)
    }

    /// Pulls an open sheet up to the top of the screen by its grabber.
    @MainActor
    private func pullUpSheet() {
        let grabber = button("Sheet Grabber")
        guard grabber.exists else { return note("No sheet grabber to pull up") }
        drag(from: grabber, by: -500)
        sleep(1)
    }

    /// A quick drag from an element's middle, down for a positive distance.
    @MainActor
    private func drag(from element: XCUIElement, by distance: CGFloat) {
        let frame = element.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: frame.midX, dy: frame.midY))
        let end = origin.withOffset(CGVector(dx: frame.midX, dy: min(max(frame.midY + distance, 60), app.frame.maxY - 6)))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }

    @MainActor
    private func tap(at point: CGPoint) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
    }

    /// Leaves the simulator as the tests after this one expect: nothing saved,
    /// and the reader's look as a new install has it.
    @MainActor
    private func putBackAsFound() {
        app.terminate()
        launch(["-SpineTheme", "auto", "-SpineLens", "skim", "-SpineSize", Self.startingSize], reset: true)
        app.terminate()
    }

    // MARK: Finding things

    @MainActor
    private func button(_ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    @MainActor
    private func lens(_ name: String) -> XCUIElement { button(name) }

    @MainActor
    private func staticText(_ words: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", words)).firstMatch
    }

    @MainActor
    private func element(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// A switch only the reading notes sheet has: the essay's own last lines
    /// also say "Reading ideas", so those words can't mark the sheet.
    @MainActor
    private func notesMarker() -> XCUIElement {
        app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", "Accent the key sentences")).firstMatch
    }

    /// The title row at the top of the contents sheet.
    @MainActor
    private func contentsHeader() -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Contents, ")).firstMatch
    }

    /// The first line of the page below the reader's top buttons.
    @MainActor
    private func firstLineOnScreen() -> String {
        let line = pageElements().first {
            $0.type == .staticText && !$0.label.trimmingCharacters(in: .whitespaces).isEmpty
                && $0.frame.minY > 100 && $0.frame.minY < Self.pageBottom
        }
        guard let line else { return "nothing" }
        return "“\(line.label.prefix(70))” at y \(Int(line.frame.minY))"
    }

    /// The number between the two text-size buttons on the Aa sheet.
    @MainActor
    private func textSize() -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "^[1-3][0-9]$")).firstMatch
    }

    struct Seen {
        let type: XCUIElement.ElementType
        let label: String
        let frame: CGRect
    }

    /// The buttons and text inside the page, from one look at the screen.
    @MainActor
    private func pageElements() -> [Seen] {
        guard let root = try? app.snapshot() else { return [] }
        var seen: [Seen] = []
        func visit(_ node: any XCUIElementSnapshot, inPage: Bool) {
            let page = inPage || node.elementType == .webView
            if page, node.elementType == .button || node.elementType == .staticText {
                seen.append(Seen(type: node.elementType, label: node.label, frame: node.frame))
            }
            for child in node.children { visit(child, inPage: page) }
        }
        visit(root, inPage: false)
        return seen
    }

    /// Each lens's time and the reader's status lines, outside the page.
    @MainActor
    private func glance() -> (lenses: [String: String], summary: String) {
        guard let root = try? app.snapshot() else { return ([:], "no snapshot") }
        var lenses: [String: String] = [:]
        var lines: [String] = []
        let words = ["ChatGPT", "Writing", "Ready", "Let ChatGPT", "Usage limit", "Read with", "A short piece", "Picked up", "Sign in", "Not now", "Spine picks"]
        func visit(_ node: any XCUIElementSnapshot) {
            if node.elementType == .webView { return }
            if node.elementType == .button, Self.lensNames.contains(node.label), lenses[node.label] == nil {
                let value = (node.value as? String) ?? "no value"
                lenses[node.label] = node.isSelected ? "\(value), chosen" : value
            } else if node.elementType == .staticText || node.elementType == .button,
                      words.contains(where: { node.label.hasPrefix($0) }) {
                lines.append(node.label)
            }
            for child in node.children { visit(child) }
        }
        visit(root)
        let bar = Self.lensNames.map { "\($0) \(lenses[$0] ?? "missing")" }.joined(separator: "; ")
        return (lenses, "lenses [\(bar)] status [\(lines.joined(separator: " | "))]")
    }

    /// The sample's notes came with it: every lens has its reading time.
    @MainActor
    private func expectNotes(after moment: String) {
        let view = glance()
        note("After \(moment): \(view.summary)")
        for name in Self.lensNames {
            let value = view.lenses[name] ?? "missing"
            XCTAssertTrue(value.contains("minutes"), "After \(moment), \(name) shows no reading time: \(value)")
        }
    }

    /// Everything on screen outside the page, and the buttons and some text
    /// inside it, printed to ui-tests.log.
    @MainActor
    private func inventory(_ screen: String) {
        guard let root = try? app.snapshot() else {
            print("ANA TREE \(screen): no snapshot")
            return
        }
        let bounds = root.frame
        let controls: [XCUIElement.ElementType] = [.button, .link, .switch, .toggle, .textField, .slider, .stepper, .menuItem, .picker, .cell]
        var lines: [String] = []
        var pageTexts = 0
        func visit(_ node: any XCUIElementSnapshot, depth: Int, inPage: Bool) {
            let type = node.elementType
            let page = inPage || type == .webView
            let frame = node.frame
            let visible = !frame.isEmpty && frame.intersects(bounds)
            let label = node.label.replacingOccurrences(of: "\n", with: " / ")
            var show: Bool
            if page {
                show = visible && (type == .button || type == .link || type == .webView || (type == .staticText && pageTexts < 30))
                if show, type == .staticText { pageTexts += 1 }
            } else {
                show = !label.isEmpty || controls.contains(type)
            }
            if show {
                var extras: [String] = []
                if let value = node.value {
                    let text = "\(value)"
                    if !text.isEmpty, text != label { extras.append("value \(text.prefix(40))") }
                }
                if !node.identifier.isEmpty { extras.append("id \(node.identifier)") }
                if node.isSelected { extras.append("selected") }
                if !node.isEnabled { extras.append("disabled") }
                if !visible { extras.append("off screen") }
                let short = label.count > 110 ? String(label.prefix(110)) + "…" : label
                let place = "\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
                let indent = String(repeating: " ", count: min(depth, 16))
                lines.append("\(indent)\(Self.typeName(type)) “\(short)” \(place)\(extras.isEmpty ? "" : " [" + extras.joined(separator: ", ") + "]")")
            }
            for child in node.children { visit(child, depth: depth + 1, inPage: page) }
        }
        visit(root, depth: 0, inPage: false)
        print("ANA TREE \(screen): \(lines.count) elements")
        print(lines.map { "ANA TREE | \($0)" }.joined(separator: "\n"))
    }

    @MainActor
    private func stuck(_ failure: String, at name: String) {
        shot(name)
        inventory(name)
        XCTFail(failure)
    }

    /// A line in ui-tests.log, with the time, to match the stand-ins' logs.
    private func note(_ text: String) {
        print("ANA \(Date().formatted(.iso8601)): \(text)")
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
        case .textField: "TextField"
        case .menu: "Menu"
        case .menuItem: "MenuItem"
        case .picker: "Picker"
        case .stepper: "Stepper"
        case .slider: "Slider"
        case .toolbar: "Toolbar"
        case .statusBar: "StatusBar"
        case .incrementArrow: "Increment"
        case .decrementArrow: "Decrement"
        default: "Type\(type.rawValue)"
        }
    }
}
