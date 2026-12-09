import XCTest

/// Ana got Spine's TestFlight link from Luc. She has an iPhone and ChatGPT
/// Free, doesn't know what Plus is, and wants to see what Spine is before she
/// gives it anything. She goes through the first screens without signing in,
/// opens the sample essay, tries each lens, changes how the page looks, finds
/// the contents and the reading notes, and reads Settings. Last, still without
/// an account, she tries to have ChatGPT read the sample again.
///
/// The tests run in order, each from a new install, as one first evening.
/// Lines in ui-tests.log that start with ANA are this journey's notes; ANA TREE
/// lines list what was on screen where the journey needed to learn a label.
/// ANA CHECK lines say whether a problem the first testers found on
/// 8 December is gone, or whether something that should now be true holds.
/// Those marked “logged only” are known problems or small things to report:
/// they never fail the test.
final class FirstRunJourney: Journey {
    static let lensNames = ["Read", "Skim", "Supercut", "Outline"]
    /// The size a new reader starts at, at iOS's usual text size.
    static let usualSize = "19"
    /// The reader's text size before Ana changes it, put back at the end.
    @MainActor static var startingSize = usualSize
    /// The reader's look as a new install has it. A reset empties the library
    /// but keeps the look, and ChapterThenLensJourney, which runs before this
    /// journey, leaves Night, size 21 and Supercut behind: in run 48197104041
    /// Ana's first evening opened the sample in Supercut, at 21, in Night.
    static let newLook = ["-SpineLens", "skim", "-SpineTheme", "auto", "-SpineSize", usualSize]
    /// Between the reader's top buttons and its lenses: where a finger can
    /// reach the page.
    static let pageTop: CGFloat = 130
    static let pageBottom: CGFloat = 760
    /// Where the page starts below the reader's top buttons.
    static let topLine: CGFloat = 100
    /// Where the reader takes its bearings when the lens changes: the first
    /// thing it finds from about 24 points below its top buttons down
    /// (reader.js captureAnchor).
    static let bearing: CGFloat = topLine + 30

    /// One of the sample's chapters, as its notes name it: the first words of
    /// its text, and of its note in Outline.
    struct Chapter: Sendable {
        let title: String
        let starts: String
        let note: String
    }

    static let chapters = [
        Chapter(title: "Believe your own thought", starts: "I read the other day some verses", note: "To believe that what is true for you"),
        Chapter(title: "Whoso would be a man", starts: "These are the voices which we hear in solitude", note: "Society everywhere conspires against"),
        Chapter(title: "A foolish consistency", starts: "The other terror that scares us from self-trust", note: "The other terror is consistency."),
        Chapter(title: "Who is the Trustee?", starts: "The magnetism which all original action exerts", note: "Self-trust rests on Spontaneity"),
        Chapter(title: "We must go alone", starts: "But now we are a mob.", note: "Now we are a mob, begging"),
        Chapter(title: "Prayers, regrets and creeds", starts: "It is easy to see that a greater self-reliance", note: "Greater self-reliance must work"),
        Chapter(title: "Insist on yourself; never imitate", starts: "It is for want of self-culture", note: "Travelling is a fool’s paradise"),
        Chapter(title: "Society is a wave", starts: "As our Religion, our Education, our Art look abroad", note: "Society never advances"),
    ]

    /// The sample's text as one line, read from this checkout's
    /// self-reliance-article.json, to tell which chapter a line is in.
    nonisolated(unsafe) static let sample: NSString? = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent("ios/Spine/Sample/self-reliance-article.json")
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let html = json["html"] as? String else { return nil }
        let spaced = html.replacingOccurrences(of: "<br[^>]*>|</p>|</li>|</blockquote>", with: " ", options: .regularExpression)
        return plain(spaced.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)) as NSString
    }()

    /// Where each chapter starts in the sample's text.
    static let chapterStarts: [Int] = {
        guard let sample else { return [] }
        return chapters.map { sample.range(of: $0.starts).location }
    }()

    // MARK: Journeys

    /// The three first screens, without signing in, then the library and the
    /// sample essay in Skim, where a new reader starts.
    @MainActor
    func test1_MeetsSpineWithoutSigningIn() throws {
        launchAsNewInstall(Self.newLook)
        note("A new install's look: Skim, the Auto theme, text size \(Self.usualSize)")

        // What Spine does.
        let next = button("Continue")
        guard next.waitForExistence(timeout: 30) else {
            return stuck("The first screen never showed Continue", at: "no first screen")
        }
        sleep(2)
        shot("first screen")
        inventory("first screen")
        checkPictureNames("the first screen")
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
        checkPictureNames("the ChatGPT screen")
        checkButtonsHaveNames("the ChatGPT screen")
        // Before she's asked to sign in: Free can't be used, and the sample needs no account.
        let free = staticText("ChatGPT Free can").exists
        let sampleFree = staticText("sample essay works without signing in").exists
        check("Nothing tells a ChatGPT Free user where she stands, on the ChatGPT screen", gone: free && sampleFree,
              "Says ChatGPT Free can’t be used: \(free). Says the sample essay works without signing in: \(sampleFree).")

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
        checkPictureNames("the share screen")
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
    /// note opened in Outline. Then back to the library, after lens changes
    /// alone. Last, still at the usual size, a chapter near the end chosen
    /// from the contents in Read, then Outline and back to Read.
    @MainActor
    func test2_TriesEachLensOnTheSample() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES"] + Self.newLook)
        note("A new install's look: Skim, the Auto theme, text size \(Self.usualSize)")
        guard openSample() else { return }

        // Everything, as written.
        changeLens(to: "Read")
        shot("Read")

        // Only the key sentences; the rest folds into pills.
        changeLens(to: "Supercut")
        shot("Supercut")
        inventory("Supercut")
        openPill()

        // A note for each section.
        changeLens(to: "Outline")
        shot("Outline")
        inventory("Outline")
        checkFoldedTextHidden("at the top of the essay")
        scrollPage(by: 0.4)
        shot("Outline, scrolled down")
        checkFoldedTextHidden("scrolled down")
        openSectionNote()

        changeLens(to: "Skim")
        shot("Skim again")
        expectNotes(after: "trying every lens")

        // Flicks down at the usual text size until she's in the fourth chapter
        // or past it, then Outline to see where she is, and back to Skim.
        // Three flicks took her only 7% of the way. Straight back, Skim puts
        // the chapter's first words at the top, not her passage: known.
        var reached = topChapter(pageElements())
        for _ in 1...20 {
            if let at = Self.chapters.firstIndex(where: { $0.title == reached.chapter }), at >= 3 { break }
            app.swipeUp(velocity: .fast)
            app.swipeUp(velocity: .fast)
            reached = topChapter(pageElements())
        }
        sleep(2)
        bringBackChrome()
        sleep(1)
        shot("Skim, partway down")
        note("Partway down in Skim, the first line on screen: \(firstLineOnScreen()). After the flicks, at the top: \(reached.said). The top bar says \(topBarTime().map { "“\($0)”" } ?? "nothing").")
        let into = changeLens(to: "Outline")
        shot("Outline, from partway down in Skim")
        let back = changeLens(to: "Skim")
        shot("Skim, back from Outline")
        checkStraightBack(to: "Skim", left: into.before, back: back.after)

        // Lens changes alone: the sample isn't finished.
        closeArticle()
        guard button("Settings").waitForExistence(timeout: 10) else {
            return stuck("Closing the essay didn't lead back to the library", at: "no library after the lenses")
        }
        sleep(1)
        shot("library after trying every lens")
        inventory("library after trying every lens")
        checkLibraryStillToRead(after: "lens changes alone")

        // The same evening, at the usual size: a chapter near the end from the
        // contents, in Read, then Outline and back. Test3 does this at 21 in
        // Night. ChapterThenLensJourney's own check can't see the page in
        // Outline here (known-final.txt line 14), so this journey judges it.
        guard openSample() else { return }
        shot("the sample, opened again at the usual size")
        changeLens(to: "Read")
        shot("Read, partway, at the usual size")
        let insist = "Insist on yourself; never imitate"
        let chosen = chooseChapter(insist, landsOn: "It is for want of self-culture", in: "Read, at the usual size")
        changeLens(to: "Outline", in: chosen == true ? insist : nil)
        shot("Outline, from Read in \(insist), at the usual size")
        let inRead = changeLens(to: "Read")
        shot("Read, back from Outline in \(insist), at the usual size")
        verify("At the usual size, Read to Outline to Read comes back in “\(insist)”, not the last chapter",
               holds: chosen == true ? inRead.top.chapter == insist : nil,
               "Back in Read, at the top: \(inRead.top.said). The top bar says \(inRead.time.map { "“\($0)”" } ?? "nothing").")
        closeArticle()
        guard button("Settings").waitForExistence(timeout: 10) else {
            return stuck("Closing the essay didn't lead back to the library", at: "no library after a chapter at the usual size")
        }
        sleep(1)
        shot("library after a chapter at the usual size")
        checkLibraryStillToRead(after: "a chapter chosen at the usual size and lens changes")
    }

    /// The appearance sheet, the contents, the reading notes, then Settings.
    @MainActor
    func test3_ChangesTheLookAndFindsHerWayAround() throws {
        launchAsNewInstall(["-SpineOnboarded", "YES"] + Self.newLook)
        note("A new install's look: Skim, the Auto theme, text size \(Self.usualSize)")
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
        inventory("library after reading")
        checkLibraryStillToRead(after: "lens changes and chapters chosen short of the last")
        settings.tap()
        guard staticText("Who reads").waitForExistence(timeout: 10) else {
            return stuck("Settings never opened", at: "no Settings")
        }
        sleep(1)
        shot("Settings")
        inventory("Settings")
        checkButtonsHaveNames("Settings")
        let free = staticText("ChatGPT Free can").exists
        check("Nothing tells a ChatGPT Free user where she stands, in Settings", gone: free,
              "Settings says ChatGPT Free can’t be used: \(free).")
        // Signed out, one sentence says what goes to ChatGPT once she signs
        // in, above the button that signs her in.
        let once = staticText("Once you sign in, Spine sends")
        let signIn = button("Continue with ChatGPT")
        let above = once.exists && signIn.exists && once.frame.maxY <= signIn.frame.minY + 2
        let onceSaid = once.exists
            ? "“\(once.label)” at y \(Int(once.frame.minY)) to \(Int(once.frame.maxY)); Continue with ChatGPT at y \(signIn.exists ? String(Int(signIn.frame.minY)) : "nowhere")"
            : "No “Once you sign in, Spine sends…”"
        var sayings = sendingLines()
        let switches = readSwitches()
        // Under the switches, one sentence says what goes to ChatGPT.
        let sending = staticText("Nothing goes to ChatGPT until you sign in")
        var saidSending = sending.exists
        let last = element("Source code")
        for page in 1...6 {
            app.swipeUp(velocity: .slow)
            sleep(1)
            shot("Settings, further down \(page)")
            saidSending = saidSending || sending.exists
            for line in sendingLines() where !sayings.contains(line) { sayings.append(line) }
            if last.exists, last.isHittable { break }
        }
        check("Two Settings switches seem to contradict each other", gone: switches.clear && saidSending,
              "\(switches.said) Settings says “Nothing goes to ChatGPT until you sign in”: \(saidSending).")
        let whatGoes = sayings.filter { $0.contains("text of") }
        verify("Signed out, Settings says once what goes to ChatGPT, above Continue with ChatGPT", holds: above && whatGoes.count == 1,
               "\(onceSaid). Lines on what goes to ChatGPT, top to bottom: \(sayings.map { "“\($0)”" }.joined(separator: " ")). Lines saying what goes: \(whatGoes.count).")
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

    /// Without an account, she looks in the reading notes for a way to have
    /// ChatGPT read the sample again, and says not now if one asks her to sign
    /// in. Then Supercut, and the sample opened once more.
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
        checkCredit()
        // For the sample, the button says "Ask ChatGPT to read it".
        let again = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Ask ChatGPT to read")).firstMatch
        if again.waitForExistence(timeout: 3), !again.isHittable {
            pullUpSheet()
        }
        let offered = again.exists && again.isHittable
        check("Ask ChatGPT to read again is offered to a signed-out reader", gone: !offered,
              offered ? "The reading notes offer “\(again.label)”." : "The reading notes offer no Ask ChatGPT to read it or read again.")
        let kept: Bool
        if offered {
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
            kept = expectNotes(after: "asking ChatGPT to read again while signed out")
        } else {
            note("No Ask ChatGPT to read again for a signed-out reader")
            shot("reading notes, no read again")
            inventory("reading notes, no read again")
            closeSheet(marker, name: "the reading notes")
            kept = expectNotes(after: "closing the reading notes, signed out")
        }
        check("The sample loses its lenses after the reading notes, signed out", gone: kept,
              "After the reading notes: \(glance().summary)")

        // Supercut, now: does it still work, or does it ask?
        tapLens("Supercut")
        shot(offered ? "Supercut after asking" : "Supercut after the reading notes")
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
        let others = loaded && safari.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Claude Code")).firstMatch.exists
        observe("The privacy policy Safari shows names only ChatGPT as Spine for iPhone's reader (known: the site serves main's copy until pull request #7 merges)",
                holds: loaded ? !others : nil,
                loaded ? "The page in Safari names Claude Code: \(others)." : "The policy's words never showed in Safari.")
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
        readBranchPolicy()
    }

    /// The policy as this branch has it. The link opens the site, which shows
    /// main's copy until this branch merges, so the journey reads the file in
    /// the checkout too.
    private func readBranchPolicy() {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent("docs/privacy.html")
        guard let html = try? String(contentsOf: file, encoding: .utf8) else {
            return note("Couldn't read this branch's docs/privacy.html at \(file.path)")
        }
        // The iPhone app's part: from its heading to the next one.
        guard let start = html.range(of: "id=\"iphone\"") else {
            return check("The privacy policy names readers the iPhone app doesn't offer, in this branch's docs/privacy.html", gone: false,
                         "It has no part for Spine for iPhone.")
        }
        let rest = html[start.upperBound...]
        let part = String(rest[..<(rest.range(of: "<h2")?.lowerBound ?? rest.endIndex)])
        let others = ["Claude", "Codex", "Anthropic", "connector"].filter { part.contains($0) }
        let onlyChatGPT = part.contains("It reads only with ChatGPT")
        check("The privacy policy names readers the iPhone app doesn't offer, in this branch's docs/privacy.html", gone: onlyChatGPT && others.isEmpty,
              "Its Spine for iPhone part says “It reads only with ChatGPT”: \(onlyChatGPT). It names \(others.isEmpty ? "no other reader" : others.joined(separator: ", ")).")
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
        // An open section's words are the page's again: the check that folded
        // words are hidden can see words when they're there.
        let words = essayLines(pageElements())
        note("With a section open, lines of the essay's text VoiceOver can reach: \(words.count)\(words.first.map { ", the first “\($0.label.prefix(50))…” at y \(Int($0.frame.minY))" } ?? "")")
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
    /// another in Outline, where chapters show their headings; then the next
    /// ones in Supercut and Read, which hide those headings as Skim does. Each
    /// change of lens comes just after a chapter was chosen, so she knows where
    /// she is. Last, from Read to Outline and back, near the end of Outline,
    /// which should bring her back to her chapter, not the last one.
    @MainActor
    private func useContents() {
        scrollPage(by: 0.5)
        scrollPage(by: 0.5)
        bringBackChrome()
        sleep(1)
        shot("partway down, before the contents")
        note("Partway down in Skim, the first line on screen: \(firstLineOnScreen())")
        let trustee = "Who is the Trustee?", alone = "We must go alone", prayers = "Prayers, regrets and creeds", insist = "Insist on yourself; never imitate"
        guard let first = chooseChapter(trustee, landsOn: "The magnetism", in: "Skim") else { return }
        changeLens(to: "Outline", in: first ? trustee : nil)
        shot("Outline, from Skim in \(trustee)")
        let second = chooseChapter(alone, landsOn: alone, in: "Outline")
        changeLens(to: "Supercut", in: second == true ? alone : nil)
        shot("Supercut, from Outline in \(alone)")
        let third = chooseChapter(prayers, landsOn: "It is easy to see", in: "Supercut")
        changeLens(to: "Read", in: third == true ? prayers : nil)
        shot("Read, from Supercut in \(prayers)")
        let fourth = chooseChapter(insist, landsOn: "It is for want of self-culture", in: "Read")
        // Outline is the shortest lens: near its end, the page may not scroll
        // far enough to put the chapter at the top.
        changeLens(to: "Outline", in: fourth == true ? insist : nil)
        shot("Outline, from Read in \(insist)")
        // Back to Read from wherever Outline put her: judged against Outline's top.
        let back = changeLens(to: "Read")
        shot("Read, back from Outline in \(insist)")
        // And against where she was before Outline. On 8 December, Read came
        // back in the last chapter, 5 minutes short of the end.
        verify("Read to Outline to Read comes back in “\(insist)”, not the last chapter",
               holds: fourth == true ? back.top.chapter == insist : nil,
               "Back in Read, at the top: \(back.top.said). The top bar says \(back.time.map { "“\($0)”" } ?? "nothing").")
    }

    /// The contents, from the More menu, and a chapter chosen there. Says
    /// whether they open at the chapter being read, and whether the chosen
    /// chapter's first words then show near the top of the page. Nil when she
    /// couldn't choose it; otherwise whether the page went there.
    @MainActor
    @discardableResult
    private func chooseChapter(_ title: String, landsOn words: String, in lensName: String) -> Bool? {
        bringBackChrome()
        let page = pageElements()
        let top = topChapter(page)
        let mark = markChapter(page)
        note("In \(lensName), before the contents, the first line on screen: \(firstLineOnScreen()). At the top: \(top.said). At the reading line: \(mark.said)")
        let more = button("More")
        guard more.waitForExistence(timeout: 10) else {
            stuck("The reader has no More button", at: "no More button")
            return nil
        }
        more.tap()
        let item = element("Contents")
        guard item.waitForExistence(timeout: 5) else {
            stuck("More has no Contents", at: "More without Contents")
            return nil
        }
        sleep(1)
        shot("More menu, in \(lensName)")
        item.tap()
        let chapter = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch
        guard chapter.waitForExistence(timeout: 10) else {
            stuck("The contents never listed “\(title)”", at: "contents without chapters")
            closeSheet(contentsHeader(), name: "the contents")
            return nil
        }
        sleep(1)
        shot("contents, in \(lensName)")
        let opened = lookAtContents()
        note("In \(lensName), the contents open with the chapter she's in: \(opened.current)")
        observe("When the contents open, in \(lensName), the sheet's top edge cuts through no row (cosmetic)",
                holds: opened.cut.map { $0.isEmpty }, opened.said)
        // The chapter they mark is the one being read, in view as they open.
        let marked = markedChapter()
        let shown = marked.exists && marked.isHittable
        let markedTitle = Self.chapters.first { marked.exists && (marked.label.hasPrefix("Suggested chapter, \($0.title),") || marked.label.hasPrefix("\($0.title),")) }?.title
        let reading = [top.chapter, mark.chapter].compactMap { $0 }.filter { $0 != "the title" }
        verify("The contents open at the chapter being read, in \(lensName)",
               holds: reading.isEmpty ? nil : markedTitle.map { reading.contains($0) && shown } ?? false,
               "On the page, at the top: \(top.said); at the reading line: \(mark.said). The contents mark \(markedTitle.map { "“\($0)”" } ?? "no chapter"), in view as they open: \(shown).")
        // VoiceOver reads the whole row. The first testers heard “Chapter ChatGPT suggested”.
        check("The contents tell VoiceOver that ChatGPT suggested the sample's chapters", gone: !chapter.label.contains("ChatGPT suggested"),
              "VoiceOver reads “\(title)” as “\(chapter.label.prefix(70))…”.")
        if !chapter.isHittable {
            pullUpSheet()
            shot("contents, pulled up, in \(lensName)")
        }
        // The list can open with the chapter out of view: a person scrolls it to find the chapter.
        for _ in 1...3 where !chapter.isHittable {
            let grabber = button("Sheet Grabber")
            let up = grabber.exists && chapter.frame.midY < grabber.frame.maxY
            scrollPage(by: up ? -0.35 : 0.35)
            shot("contents, scrolled, in \(lensName)")
        }
        guard chapter.isHittable else {
            XCTFail("“\(title)” can't be tapped in the contents")
            closeSheet(contentsHeader(), name: "the contents")
            return nil
        }
        chapter.tap()
        sleep(3)
        shot("\(lensName), after choosing \(title)")
        let landed = pageElements().contains {
            $0.type == .staticText && $0.label.hasPrefix(words) && $0.frame.minY > 60 && $0.frame.minY < 420
        }
        note("In \(lensName), after choosing “\(title)” in the contents, the first line on screen: \(firstLineOnScreen()); “\(words)” near the top: \(landed)")
        check("Choosing a chapter in Contents doesn't go to it, in \(lensName)", gone: landed,
              "After choosing “\(title)”, “\(words)” near the top: \(landed).")
        // A chapter short of the last is not the end: the minutes left, not Finished.
        let time = topBarTime()
        verify("After choosing “\(title)” in the contents, in \(lensName), the top bar shows the minutes left, not Finished",
               holds: time.map { !$0.hasPrefix("Finished") && $0.contains("left") },
               "The top bar says \(time.map { "“\($0)”" } ?? "nothing").")
        return landed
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
        checkCredit()
        pullUpSheet()
        shot("reading notes, pulled up")
        let again = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Ask ChatGPT to read")).firstMatch
        verify("Signed out, the reading notes don't offer Ask ChatGPT to read, at full height", holds: !again.exists,
               again.exists ? "They offer “\(again.label)” at y \(Int(again.frame.minY))." : "They offer no Ask ChatGPT to read it or read again.")
        closeSheet(marker, name: "the reading notes")
        shot("after closing the reading notes")
        note("After closing the reading notes: \(glance().summary)")
    }

    // MARK: Checks

    /// No picture on this screen is read out by its file's or its symbol's
    /// name. The first re-testers heard “ChatGPTLogo” and
    /// “gauge.with.dots.needle.33percent” on the ChatGPT screen.
    @MainActor
    private func checkPictureNames(_ screen: String) {
        let names = ["ChatGPTLogo", "gauge.with.dots.needle.33percent", "Plain Text Document", "Lock"]
        let point = "VoiceOver meets no “ChatGPTLogo”, “gauge.with.dots.needle.33percent”, “Plain Text Document” or “Lock” on \(screen)"
        guard let root = try? app.snapshot() else { return verify(point, holds: nil, "No snapshot of the screen.") }
        var pictures: [String] = []
        var named: [String] = []
        func visit(_ node: any XCUIElementSnapshot) {
            let image = node.elementType == .image
            if image { pictures.append(node.label.isEmpty ? "one with no name" : "“\(node.label)”") }
            if names.contains(where: { node.label == $0 || (image && node.label.contains($0)) }) {
                named.append("\(Self.typeName(node.elementType)) “\(node.label)”")
            }
            for child in node.children { visit(child) }
        }
        visit(root)
        verify(point, holds: named.isEmpty,
               named.isEmpty ? "Pictures on the screen: \(pictures.isEmpty ? "none" : pictures.joined(separator: ", "))." : "It meets \(named.joined(separator: ", ")).")
    }

    /// In Outline, before a section opens, the words folded under each note:
    /// VoiceOver shouldn't find them. The first re-testers found the first
    /// section's sentences in the tree, over its note.
    @MainActor
    private func checkFoldedTextHidden(_ moment: String) {
        let point = "In Outline, \(moment), the text folded under a note isn't in the page's accessibility tree"
        guard Self.sample != nil else { return verify(point, holds: nil, "The journey couldn't read the sample's text from this checkout.") }
        let page = pageElements()
        let notes = page.filter { $0.type == .button && $0.label.contains("Read the full section") }
        let headings = page.filter { item in item.type == .staticText && Self.chapters.contains { $0.title == item.label } }
        guard !notes.isEmpty else { return verify(point, holds: nil, "The page shows no section note to fold text under.") }
        let folded = essayLines(page)
        let onScreen = folded.filter { $0.frame.maxY > 0 && $0.frame.minY < app.frame.maxY }
        let examples = onScreen.prefix(3).map { "“\($0.label.prefix(50))…” at y \(Int($0.frame.minY))" }.joined(separator: ", ")
        verify(point, holds: folded.isEmpty,
               "The tree has \(notes.count) notes and \(headings.count) chapter headings, and \(folded.count) lines of the essay's text, \(onScreen.count) of them on screen\(examples.isEmpty ? "" : ": " + examples).")
    }

    /// The library, back from the essay: the sample is still there to read.
    /// The first re-testers found “All read” after lens changes alone. The
    /// line under the title counts it: “1 piece to read”, with “· 1 under way”
    /// once she has started. “All read. Share an article…”, or since 326e204
    /// “All read, as far as the previews go…”, would mean it was counted read.
    @MainActor
    private func checkLibraryStillToRead(after moment: String) {
        let texts = textsOutsidePage()
        let header = texts.first { $0.hasPrefix("Spine, ") }
        let allRead = texts.contains { $0.contains("All read") }
        let toRead = header.map { $0.contains("piece to read") || $0.contains("pieces to read") } ?? false
        let finished = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Finished ·")).firstMatch.exists
        verify("After \(moment), the library still lists the sample to read: it doesn't say All read or put the sample under Finished",
               holds: toRead && !allRead && !finished,
               "Under the title: \(header.map { "“\($0)”" } ?? "nothing"). It counts a piece to read: \(toRead). It says All read: \(allRead). A Finished heading: \(finished).")
    }

    /// What a change of lens left: the page before and after it, the chapter
    /// at the top afterwards, and what the top bar said then.
    struct Change {
        let before: [Seen]
        let after: [Seen]
        let top: (chapter: String?, said: String)
        let time: String?
    }

    /// A lens chosen from the bar, as a person does, and whether the passage
    /// at the top of the screen stays there and the sample stays unfinished.
    /// `known` is the chapter she's in, when she has just chosen it.
    @MainActor
    @discardableResult
    private func changeLens(to name: String, in known: String? = nil) -> Change {
        bringBackChrome()
        let from = Self.lensNames.first { lens($0).isSelected } ?? "her lens"
        let before = pageElements()
        let line = firstWords(before)
        let thing = firstThing(before)
        let was = topChapter(before)
        tapLens(name)
        let after = pageElements()
        let now = topChapter(after)
        let chapter = known ?? was.chapter
        note("From \(from) to \(name). Before, the top of the page: \(topLines(before)). After: \(topLines(after)).")
        let lineSaid = line.map { "“\($0.label.prefix(60))” at y \(Int($0.frame.minY))" } ?? "no line of words"
        // A chapter's heading has no same words to find: Skim hides the
        // headings, and its sentence “Who is the Trustee?” isn't the heading.
        let same = line.flatMap { Self.isHeading($0) ? nil : sameLine($0, in: after) }
        let moved: Int? = line.flatMap { line in same.map { Int($0.frame.minY - line.frame.minY) } }
        // Words are what was at the top, unless a pill, a note or a heading sat
        // above them, or a long sentence ran down across the top from above:
        // then the reader holds that sentence, and the chapter is the measure.
        let crossing = across(before)
        let wordsOnTop = crossing == nil && line != nil && thing.map { $0.type == .staticText && !Self.isHeading($0) } ?? false
        // The essay's opening still on screen, not just somewhere in the page's tree.
        let openingShows = now.chapter == "the title" || same.map { $0.frame.minY > 0 && $0.frame.minY < Self.pageBottom } ?? false
        var holds: Bool?
        var said: String
        if chapter == "the title", openingShows {
            holds = true
            said = "At the top of the essay, its opening stays on screen: \(lineSaid) before\(same.map { ", at y \(Int($0.frame.minY)) after" } ?? ""), and \(now.said) after."
        } else if name == "Outline", let chapter, let heading = after.first(where: { $0.type == .staticText && $0.label == chapter }),
                  heading.frame.minY >= Self.topLine, heading.frame.minY < Self.pageBottom {
            // Outline folds the words under the chapter's note: its heading comes to the top.
            holds = heading.frame.minY < 320 ? true : nil
            said = "Before, \(lineSaid), in “\(chapter)”. In Outline, its heading “\(chapter)” is at y \(Int(heading.frame.minY))\(heading.frame.minY < 320 ? "" : ", below the top: the journey can't tell whether the page ends there"). At the top: \(now.said)."
        } else if wordsOnTop, from != "Outline", name != "Outline", let same, let line {
            // The same words, where they were. Not from Outline, whose top is a
            // heading, a note or the few lines above one: there, the chapter.
            holds = abs(same.frame.minY - line.frame.minY) <= 24
            said = "The words at the top, \(lineSaid) before, are at y \(Int(same.frame.minY)) after: moved \(moved ?? 0) points. At the top after: \(now.said)."
        } else if let chapter, let then = now.chapter {
            holds = then == chapter
            let top = crossing.map { "the top was \(Self.typeName($0.type).lowercased()) “\($0.label.prefix(50))…”, from y \(Int($0.frame.minY)) down to y \(Int($0.frame.maxY))" }
                ?? thing.map { "the top was \(Self.typeName($0.type).lowercased()) “\($0.label.prefix(50))…” at y \(Int($0.frame.minY))" } ?? "nothing was at the top"
            said = "Before, \(top), in “\(chapter)”. After, the top is in “\(then)”: \(now.said)\(moved.map { ". The line \(lineSaid) moved \($0) points" } ?? "")."
        } else {
            said = "Before: \(was.said). After: \(now.said). The journey can't place one of them in a chapter."
        }
        verify("Changing lens from \(from) to \(name) keeps the passage at the top of the screen", holds: holds, said)
        if was.chapter == "the title" { checkSiteName(from: from, to: name, before: before, after: after) }
        let time = topBarTime()
        verify("Changing lens from \(from) to \(name) doesn't mark the sample finished", holds: !(time?.hasPrefix("Finished") ?? false),
               "The top bar says \(time.map { "“\($0)”" } ?? "nothing, as the essay's title is still in view").")
        return Change(before: before, after: after, top: now, time: time)
    }

    /// At the top of the essay, the site's name above the title: whether a
    /// change of lens slides it under the reader's top buttons. On 8 December,
    /// Supercut to Outline moved it 53 points up, from y 138 to y 85.
    private func checkSiteName(from: String, to name: String, before: [Seen], after: [Seen]) {
        func site(_ seen: [Seen]) -> Seen? {
            seen.first { $0.type == .staticText && Self.plain($0.label).uppercased() == "STANDARD EBOOKS" }
        }
        guard let was = site(before), was.frame.minY >= Self.topLine else { return }
        let now = site(after)
        observe("At the top of the essay, changing lens from \(from) to \(name) keeps “STANDARD EBOOKS” below the top bar",
                holds: now.map { $0.frame.minY >= Self.topLine } ?? false,
                "“STANDARD EBOOKS” at y \(Int(was.frame.minY)) before\(now.map { ", at y \(Int($0.frame.minY)) after: moved \(Int($0.frame.minY - was.frame.minY)) points" } ?? ", and not on the page after"). The top bar's buttons end at about y \(Int(Self.topLine)).")
    }

    /// Known, left for later: Outline and straight back, without scrolling,
    /// puts the chapter's first words at the top, not the passage she left.
    private func checkStraightBack(to lensName: String, left: [Seen], back: [Seen]) {
        let point = "Going to Outline and straight back to \(lensName) without scrolling puts back the passage she left at the top (known, left for later)"
        // The sentence across the top, when a long one runs down from above.
        let crossing = across(left).flatMap { $0.type == .staticText ? $0 : nil }
        guard let passage = crossing ?? firstWords(left), !Self.isHeading(passage) else {
            return observe(point, holds: nil, "No line of words was at the top before Outline.")
        }
        let same = sameLine(passage, in: back)
        let moved = same.map { Int($0.frame.minY - passage.frame.minY) }
        let first = firstWords(back)
        func at(_ line: Seen) -> String { "from y \(Int(line.frame.minY)) to \(Int(line.frame.maxY))" }
        observe(point, holds: moved.map { abs($0) <= 24 } ?? false,
                "Before Outline, at the top: “\(passage.label.prefix(60))”, \(at(passage)). Back in \(lensName), \(same.map { "it runs \(at($0)): moved \(Int($0.frame.minY - passage.frame.minY)) points" } ?? "it isn't on the page"), and the first line below the top bar is \(first.map { "“\($0.label.prefix(60))” at y \(Int($0.frame.minY))" } ?? "nothing").")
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
        let tapped = Date()
        sample.tap()
        // On a slow runner the app once stayed busy for a minute after this
        // tap, and one look at the screen then took 19 seconds: 20 seconds
        // for the lenses weren't enough, though they showed. A person waits.
        guard lens("Skim").waitForExistence(timeout: 90) else {
            stuck("The sample essay never showed its lenses, \(Int(Date().timeIntervalSince(tapped))) seconds after the tap", at: "the sample never opened")
            return false
        }
        note("The sample's lenses showed \(Int(Date().timeIntervalSince(tapped))) seconds after she tapped it")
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

    /// The row the open contents mark as the chapter being read.
    @MainActor
    private func markedChapter() -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "selected == true AND label CONTAINS %@", " min, ")).firstMatch
    }

    /// How long is left, as the reader's top bar says it to VoiceOver, once the
    /// essay's title has scrolled away: “9 minutes left. Contents” or
    /// “Finished. Contents”. Nil while the title shows.
    @MainActor
    private func topBarTime() -> String? {
        let time = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", ". Contents")).firstMatch
        return time.exists ? time.label : nil
    }

    /// The open contents, from one look: the row marked as the chapter she's
    /// in and whether it's on screen, and the rows the sheet's top edge cuts
    /// through. On 8 December the contents opened scrolled so far that the
    /// sheet's top sliced the row above hers, under the grabber, and hid the
    /// sheet's own title row. `cut` is nil when there's no grabber to find
    /// the sheet's top by.
    @MainActor
    private func lookAtContents() -> (current: String, cut: [String]?, said: String) {
        guard let root = try? app.snapshot() else { return ("no snapshot", nil, "No snapshot of the screen.") }
        var marked: (label: String, frame: CGRect)?
        var rows: [(label: String, frame: CGRect)] = []
        var title: CGRect?
        var grabber: CGRect?
        func visit(_ node: any XCUIElementSnapshot) {
            if node.elementType == .webView { return }
            if node.elementType == .button {
                if node.label == "Sheet Grabber" {
                    grabber = node.frame
                } else if node.label.hasPrefix("Contents, ") {
                    title = node.frame
                } else if node.label.contains(" min, ") {
                    rows.append((node.label, node.frame))
                    if marked == nil, node.isSelected { marked = (node.label, node.frame) }
                }
            }
            for child in node.children { visit(child) }
        }
        visit(root)
        let current = marked.map { "“\($0.label.prefix(50))…”, on screen: \($0.frame.midY > 0 && $0.frame.midY < root.frame.maxY)" } ?? "none marked"
        guard let grabber else { return (current, nil, "The contents have no grabber to find the sheet's top by.") }
        // The sheet's top edge runs about 5 points below the top of its grabber's frame.
        let top = grabber.minY + 5
        let cut = rows.filter { $0.frame.minY < top - 2 && $0.frame.maxY > top + 4 }
            .map { "“\($0.label.prefix(60))…” from y \(Int($0.frame.minY)) to \(Int($0.frame.maxY))" }
        let titleSaid = title.map { $0.minY >= top - 2 ? "in view at y \(Int($0.minY))" : "above the sheet's top, out of view (y \(Int($0.minY)))" } ?? "not in the tree"
        return (current, cut, "The sheet's top is at about y \(Int(top)). Rows it cuts through: \(cut.isEmpty ? "none" : cut.joined(separator: "; ")). The sheet's title row is \(titleSaid).")
    }

    /// The first line of the page below the reader's top buttons.
    @MainActor
    private func firstLineOnScreen() -> String {
        let line = pageElements().first {
            $0.type == .staticText && !$0.label.trimmingCharacters(in: .whitespaces).isEmpty
                && $0.frame.minY > Self.topLine && $0.frame.minY < Self.pageBottom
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

    /// What's on the page below the reader's top buttons, top first.
    private func belowTop(_ seen: [Seen]) -> [Seen] {
        seen.filter { !$0.label.trimmingCharacters(in: .whitespaces).isEmpty && $0.frame.minY >= Self.topLine && $0.frame.minY < Self.pageBottom }
            .sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
    }

    /// The first thing below the reader's top buttons: words, a pill, a note or a heading.
    private func firstThing(_ seen: [Seen]) -> Seen? { belowTop(seen).first }

    /// The first line of words below the reader's top buttons.
    private func firstWords(_ seen: [Seen]) -> Seen? {
        belowTop(seen).first { $0.type == .staticText && $0.label.count >= 12 }
    }

    /// The first three things below the reader's top buttons, for the log,
    /// after the one that runs down across them, if any.
    private func topLines(_ seen: [Seen]) -> String {
        let crossing = across(seen).map { "\(Self.typeName($0.type).lowercased()) “\($0.label.prefix(45))…” from y \(Int($0.frame.minY)) down to y \(Int($0.frame.maxY))" }
        let lines = belowTop(seen).prefix(3).map { "\(Self.typeName($0.type).lowercased()) “\($0.label.prefix(45))…” at y \(Int($0.frame.minY))" }
        let all = (crossing.map { [$0] } ?? []) + lines
        return all.isEmpty ? "nothing" : all.joined(separator: "; ")
    }

    /// A line of the essay, a heading or a section's note that starts above
    /// the reader's top buttons and runs down across its bearing: a long
    /// sentence whose start has scrolled away. The reader holds on to it, so
    /// it's what was at the top. Run 48197104041 judged a change by the
    /// first line starting below the buttons, 330 points further down.
    private func across(_ seen: [Seen]) -> Seen? {
        seen.first { $0.frame.minY < Self.topLine && $0.frame.maxY > Self.bearing && Self.place($0) != nil }
    }

    /// The same words on the page after a change, nearest to where they were.
    private func sameLine(_ line: Seen, in seen: [Seen]) -> Seen? {
        let words = Self.plain(line.label)
        return seen.filter { $0.type == .staticText && Self.plain($0.label) == words }
            .min { abs($0.frame.minY - line.frame.minY) < abs($1.frame.minY - line.frame.minY) }
    }

    /// The chapter at the top of the screen: the first thing below the
    /// reader's top buttons that names one. “the title” while the essay's
    /// title shows.
    private func topChapter(_ seen: [Seen]) -> (chapter: String?, said: String) {
        if let title = seen.first(where: { $0.type == .staticText && $0.label == "Self-Reliance" && $0.frame.height >= 30 }),
           title.frame.minY > 40, title.frame.minY < 400 {
            return ("the title", "the essay's title at y \(Int(title.frame.minY))")
        }
        if let crossing = across(seen), let placed = Self.place(crossing) {
            return (placed.chapter, "\(placed.said), running down to y \(Int(crossing.frame.maxY))")
        }
        for item in belowTop(seen) {
            if let placed = Self.place(item) { return placed }
        }
        return (nil, "nothing on screen the journey can place in a chapter")
    }

    /// The chapter being read, as the reader counts it: the last to start
    /// above a line 30% of the way down the screen.
    @MainActor
    private func markChapter(_ seen: [Seen]) -> (chapter: String?, said: String) {
        let mark = app.frame.height * 0.3
        let above = seen.filter { $0.frame.minY <= mark && !$0.label.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { ($0.frame.minY, $0.frame.minX) > ($1.frame.minY, $1.frame.minX) }
        for item in above {
            if let placed = Self.place(item) { return placed }
        }
        return (nil, "nothing above the reading line the journey can place in a chapter")
    }

    /// The lines of the essay's own text in the page's tree, not its headings.
    private func essayLines(_ seen: [Seen]) -> [Seen] {
        seen.filter { item in
            item.type == .staticText && !Self.chapters.contains { $0.title == item.label } && Self.chapter(of: item.label) != nil
        }
    }

    /// The chapter one thing on the page is in: a heading by its words, a note
    /// by its first words, a line of the essay by where it falls in the text.
    static func place(_ item: Seen) -> (chapter: String?, said: String)? {
        let at = "at y \(Int(item.frame.minY))"
        if item.type == .staticText, let chapter = chapters.first(where: { $0.title == item.label }) {
            return (chapter.title, "the heading “\(item.label)” \(at)")
        }
        if item.type == .button, item.label.contains("Read the full section"),
           let chapter = chapters.first(where: { item.label.hasPrefix($0.note) }) {
            return (chapter.title, "the note of “\(chapter.title)” \(at)")
        }
        if item.type == .staticText, let chapter = chapter(of: item.label) {
            return (chapter, "“\(item.label.prefix(50))…” \(at), in “\(chapter)”")
        }
        return nil
    }

    /// A line with the very words of a chapter's heading: the heading Outline
    /// shows, or Skim's sentence “Who is the Trustee?”. Either way not a line
    /// of words to follow through a change of lens.
    static func isHeading(_ item: Seen) -> Bool {
        item.type == .staticText && chapters.contains { $0.title == plain(item.label) }
    }

    /// The chapter a line of the essay is in, by where its words fall in the
    /// sample's text. Nil for a line too short to place, or not in the text.
    static func chapter(of line: String) -> String? {
        guard let sample, chapterStarts.count == chapters.count else { return nil }
        let words = plain(line)
        guard words.count >= 20 else { return nil }
        let at = sample.range(of: String(words.prefix(40))).location
        guard at != NSNotFound else { return nil }
        return Array(zip(chapters, chapterStarts)).last { $0.1 != NSNotFound && $0.1 <= at }?.0.title
    }

    /// Text as the page's lines say it: no word joiners or soft hyphens, and
    /// single spaces.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{2060}", with: "")
            .replacingOccurrences(of: "\u{00AD}", with: "")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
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

    /// The sample's notes came with it: every lens has its reading time, said
    /// as “1 minute” or “15 minutes”.
    @MainActor
    @discardableResult
    private func expectNotes(after moment: String) -> Bool {
        let view = glance()
        note("After \(moment): \(view.summary)")
        var all = true
        for name in Self.lensNames {
            let value = view.lenses[name] ?? "missing"
            let timed = value.contains("minute")
            XCTAssertTrue(timed, "After \(moment), \(name) shows no reading time: \(value)")
            all = all && timed
        }
        return all
    }

    /// The words on screen outside the page: sheets, cards and bars.
    @MainActor
    private func textsOutsidePage() -> [String] {
        guard let root = try? app.snapshot() else { return [] }
        var texts: [String] = []
        func visit(_ node: any XCUIElementSnapshot) {
            if node.elementType == .webView { return }
            if node.elementType == .staticText, !node.label.isEmpty { texts.append(node.label) }
            for child in node.children { visit(child) }
        }
        visit(root)
        return texts
    }

    /// The lines in Settings that say what goes to ChatGPT.
    @MainActor
    private func sendingLines() -> [String] {
        var lines: [String] = []
        for text in textsOutsidePage() where text.contains("ChatGPT") && (text.contains("sends") || text.contains("goes to") || text.contains("text of")) {
            if !lines.contains(text) { lines.append(text) }
        }
        return lines
    }

    /// Who the open reading notes say wrote the sample's notes. The first
    /// testers read “Read by Claude Opus 5.5” in an app where ChatGPT reads.
    @MainActor
    private func checkCredit() {
        let lines = textsOutsidePage()
        let credit = lines.filter { $0.hasPrefix("Notes") || $0.hasPrefix("Read by") || $0.hasPrefix("This essay") }
        let claude = lines.filter { $0.localizedCaseInsensitiveContains("Claude") }
        check("The reading notes credit the sample's notes to Claude, not ChatGPT", gone: claude.isEmpty,
              "The notes say \(credit.isEmpty ? "nothing about who wrote them" : credit.map { "“\($0)”" }.joined(separator: " ")). Lines naming Claude: \(claude.isEmpty ? "none" : claude.joined(separator: " | ")).")
    }

    /// The two ChatGPT switches in Settings, in the order they show. They're
    /// clear when sending comes first and reading can't be on while sending
    /// is off.
    @MainActor
    private func readSwitches() -> (clear: Bool, said: String) {
        let send = app.switches.matching(NSPredicate(format: "label == %@", "Send articles to ChatGPT")).firstMatch
        let read = app.switches.matching(NSPredicate(format: "label == %@", "Read with ChatGPT when I open an article")).firstMatch
        guard send.waitForExistence(timeout: 5), read.exists else {
            return (false, "Settings is missing a ChatGPT switch: Send articles \(send.exists), Read with ChatGPT \(read.exists).")
        }
        func isOn(_ toggle: XCUIElement) -> Bool { String(describing: toggle.value ?? "") == "1" }
        func state(_ toggle: XCUIElement) -> String {
            "\(isOn(toggle) ? "on" : "off")\(toggle.isEnabled ? "" : " and greyed out") at y \(Int(toggle.frame.minY))"
        }
        let clear = send.frame.minY < read.frame.minY && (isOn(send) || !isOn(read) || !read.isEnabled)
        return (clear, "“Send articles to ChatGPT” is \(state(send)). “Read with ChatGPT when I open an article” is \(state(read)).")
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

    /// A problem the first testers found on 8 December, looked at again. Its
    /// ANA CHECK line says plainly whether it's gone, and the test fails if not.
    private func check(_ problem: String, gone: Bool, _ evidence: String) {
        print("ANA CHECK \(problem): \(gone ? "gone" : "still there"). \(evidence)")
        XCTAssertTrue(gone, "\(problem): still there. \(evidence)")
    }

    /// Something that should now be true, looked at. Its ANA CHECK line says
    /// whether it holds, fails, or the journey can't tell; the test fails only
    /// when it fails.
    private func verify(_ point: String, holds: Bool?, _ evidence: String) {
        let verdict = holds.map { $0 ? "holds" : "fails" } ?? "cannot tell"
        print("ANA CHECK \(point): \(verdict). \(evidence)")
        if holds == false { XCTFail("\(point): fails. \(evidence)") }
    }

    /// A known problem left for later, or a small thing to report, looked at.
    /// Its ANA CHECK line says whether it holds, and says it's logged only:
    /// the test never fails on it.
    private func observe(_ point: String, holds: Bool?, _ evidence: String) {
        let verdict = holds.map { $0 ? "holds" : "fails" } ?? "cannot tell"
        print("ANA CHECK \(point): \(verdict), logged only. \(evidence)")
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
