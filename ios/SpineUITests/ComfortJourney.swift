import XCTest

/// Eve reads with the largest text size iOS offers, in dark mode, and relies
/// on VoiceOver. She goes through the first-run pages, the library, the sample
/// essay in each lens, the reader's sheets and Settings, looking for words cut
/// off or running into each other, text too faint on the dark page, buttons
/// too small to tap and buttons VoiceOver can't name.
///
/// Besides the screenshots, each screen is looked at in ways a person can't,
/// printed to ui-tests.log on lines that start with EVE:
///   LOOK   every element in one snapshot of the app, with its frame, flagged
///          when it hangs off the screen, overlaps another, or is a control
///          under 44 points or without a name
///   NAMES  Journey's check that every button on screen has a name
///   AUDIT  Apple's accessibility audit: contrast, Dynamic Type, clipped text,
///          hit regions, descriptions and traits
final class ComfortJourney: Journey {
    /// The last of the accessibility text sizes, the largest there is.
    private static let largestText = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
    private static let onboarded = ["-SpineOnboarded", "YES"]
    /// Where a new reader starts, whichever lens an earlier journey left.
    private static let inSkim = ["-SpineLens", "skim"]
    /// A new install's theme, which follows the phone between light and dark.
    private static let autoTheme = ["-SpineTheme", "auto"]
    /// The theme Auto picks in dark mode. On CI, XCUIDevice's dark mode leaves
    /// the phone light, so the journeys that don't turn the phone dark in iOS's
    /// Settings choose this theme, as Eve could in the appearance sheet.
    private static let dusk = ["-SpineTheme", "dusk"]

    // MARK: Journeys

    /// The three first-run pages, then the library they lead to.
    @MainActor
    func test1FirstRunPages() throws {
        inDarkMode()
        addTeardownBlock { @MainActor in ComfortJourney.choosePhoneLook("Light")?.terminate() }
        turnThePhone("Dark")
        launchAsNewInstall(Self.largestText + Self.autoTheme)

        let start = button("Continue")
        XCTAssertTrue(start.waitForExistence(timeout: 20), "The first page never showed Continue")
        sleep(3) // The demo fades in and starts changing lenses.
        shot("first run, page 1, what Spine does")
        look("first-run page 1")
        guard reach(start, on: "first-run page 1") else { return }
        start.tap()

        let notNow = button("Not now")
        XCTAssertTrue(notNow.waitForExistence(timeout: 10), "The ChatGPT page never showed")
        sleep(2)
        shot("first run, page 2, ChatGPT")
        look("first-run page 2")
        guard reach(notNow, on: "first-run page 2") else { return }
        notNow.tap()

        let startReading = button("Start reading")
        XCTAssertTrue(startReading.waitForExistence(timeout: 10), "The page about sending articles never showed")
        sleep(2)
        shot("first run, page 3, sending Spine an article")
        look("first-run page 3")
        guard reach(startReading, on: "first-run page 3") else { return }
        startReading.tap()

        let sample = text("Self-Reliance")
        XCTAssertTrue(sample.waitForExistence(timeout: 15), "The library never showed after the first-run pages")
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
        launchAsNewInstall(Self.largestText + Self.onboarded + Self.dusk)

        let sample = text("Self-Reliance")
        XCTAssertTrue(sample.waitForExistence(timeout: 20), "The library has no sample essay")
        sleep(2)
        shot("library")
        look("library")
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
        pageDown("Settings", most: 18)
        look("Settings, at the bottom")

        let done = button("Done")
        if done.exists, reach(done, on: "Settings") {
            done.tap()
            sleep(1)
        }
        backToLight()
    }

    /// The sample essay in each of the four lenses, at the top and a little
    /// way down.
    @MainActor
    func test3SampleInEachLens() throws {
        inDarkMode()
        launchAsNewInstall(Self.largestText + Self.onboarded + Self.inSkim + Self.dusk)
        guard openSample() else { return }

        shot("sample in Skim, where a new reader starts")
        look("reader in Skim")
        readDown("sample in Skim")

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
            readDown("sample in \(lens)")
        }

        // Back to Skim, so the journeys after this one start where a new reader does.
        let skim = button("Skim")
        if skim.exists, skim.isHittable {
            skim.tap()
            sleep(1)
        }
        backToLight()
    }

    /// The reader's appearance sheet, then its reading notes.
    @MainActor
    func test4AppearanceAndNotes() throws {
        inDarkMode()
        launchAsNewInstall(Self.largestText + Self.onboarded + Self.inSkim + Self.dusk)
        guard openSample() else { return }

        let appearance = button("Appearance")
        if appearance.waitForExistence(timeout: 10), reach(appearance, on: "the reader's top bar") {
            appearance.tap()
            let auto = button("Auto theme")
            if auto.waitForExistence(timeout: 10) {
                sleep(2)
                shot("appearance sheet")
                look("appearance sheet")
                // Closed the way a person does, by pulling it down from its top edge.
                pullDown(above: auto)
                if auto.exists { pullDown(above: auto) }
                XCTAssertTrue(auto.waitForNonExistence(timeout: 5), "The appearance sheet didn't close when pulled down")
                shot("appearance sheet closed")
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
            let ideas = waitFor("Reading ideas")
            sleep(2)
            shot("reading notes")
            look("reading notes")
            drag(from: 0.7, to: 0.15) // Pulls the sheet up to its full height.
            sleep(2)
            shot("reading notes, pulled up")
            pageDown("reading notes", most: 5)
            inspect("reading notes, at the end")
            names("reading notes, at the end")
            closeSheet(showing: ideas, called: "The reading notes")
            shot("reading notes closed")
        } else {
            print("EVE STEP no Reading notes button:\n\(app.debugDescription)")
        }
        backToLight()
    }

    /// The contents, opened from the reader's More menu.
    @MainActor
    func test5Contents() throws {
        inDarkMode()
        // The last of Eve's journeys puts the theme back to Auto, as a new
        // install has it, for the tests that run after hers.
        addTeardownBlock { @MainActor in
            let spine = XCUIApplication()
            spine.launchArguments = ComfortJourney.autoTheme
            spine.launch()
            spine.terminate()
        }
        launchAsNewInstall(Self.largestText + Self.onboarded + Self.inSkim + Self.dusk)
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
        guard reach(contents, on: "the More menu") else { return }
        contents.tap()
        sleep(3)
        shot("contents sheet")
        look("contents sheet")
        drag(from: 0.7, to: 0.15) // Pulls the sheet up to its full height.
        sleep(2)
        shot("contents sheet, pulled up")
        pageDown("contents sheet", most: 8)
        inspect("contents sheet, at the end")
        names("contents sheet, at the end")
        backToLight()
    }

    /// Eve's phone turns dark in the evening while she reads. Spine, on Auto,
    /// should turn dark with it, in the reader, in the library and when it
    /// opens next.
    @MainActor
    func test6AutoFollowsThePhone() throws {
        addTeardownBlock { @MainActor in ComfortJourney.choosePhoneLook("Light")?.terminate() }
        launchAsNewInstall(Self.largestText + Self.onboarded + Self.inSkim + Self.autoTheme)
        guard openSample() else { return }
        shot("sample on Auto, the phone light")

        guard turnThePhone("Dark") else { return }
        app.activate()
        sleep(3)
        shot("sample on Auto, back after the phone turned dark")

        let back = button("Back")
        if back.waitForExistence(timeout: 5), reach(back, on: "the reader's top bar") {
            back.tap()
            sleep(2)
        }
        shot("library on Auto, the phone dark")

        app.terminate()
        launch(Self.largestText + Self.onboarded + Self.autoTheme, reset: false)
        _ = text("Self-Reliance").waitForExistence(timeout: 15)
        sleep(2)
        shot("library on Auto, opened with the phone dark")
    }

    // MARK: Steps

    /// Dark mode for this journey, and light again after it even if it stops
    /// early, for the journeys that follow.
    @MainActor
    private func inDarkMode() {
        XCUIDevice.shared.appearance = .dark
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
        sleep(2)
    }

    /// Light or dark for the whole phone, chosen the way a person does it, in
    /// iOS's Settings under Display & Brightness, with a screenshot of
    /// Settings afterwards to show the phone changed.
    @MainActor
    @discardableResult
    private func turnThePhone(_ look: String) -> Bool {
        guard let settings = Self.choosePhoneLook(look) else { return false }
        shot("iOS Settings, the phone set to \(look)")
        settings.terminate()
        return true
    }

    /// iOS's Settings, left open at Display & Brightness after choosing Light
    /// or Dark, or nil when it couldn't be done. Without a screenshot, so a
    /// teardown can use it.
    @MainActor
    private static func choosePhoneLook(_ look: String) -> XCUIApplication? {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        let option = settings.descendants(matching: .any).matching(NSPredicate(format: "label == %@", look)).firstMatch
        // Settings can reopen where it was left, at Display & Brightness.
        if !option.waitForExistence(timeout: 3) {
            let row = settings.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Display & Brightness")).firstMatch
            for _ in 0..<8 where !(row.exists && row.isHittable) {
                settings.swipeUp()
            }
            guard row.exists, row.isHittable else {
                print("EVE STEP iOS Settings shows no Display & Brightness:\n\(settings.debugDescription)")
                settings.terminate()
                return nil
            }
            row.tap()
        }
        guard option.waitForExistence(timeout: 5) else {
            print("EVE STEP Display & Brightness has no \(look):\n\(settings.debugDescription)")
            settings.terminate()
            return nil
        }
        option.tap()
        sleep(2)
        return settings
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

    /// Down a screen at a time, with a screenshot of each, until the screen
    /// stops moving.
    @MainActor
    private func pageDown(_ screen: String, most: Int) {
        var before = XCUIScreen.main.screenshot().pngRepresentation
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
        }
        print("EVE STEP \(screen): still more after \(most) screens down")
    }

    /// About half a screen down the page and a look, then most of the way back
    /// up, which shows the lenses again. Never back past the top: pulling down
    /// there takes the reader away, back to the library.
    @MainActor
    private func readDown(_ name: String) {
        let before = XCUIScreen.main.screenshot().pngRepresentation
        drag(from: 0.68, to: 0.22)
        sleep(2)
        shot("\(name), half a screen down")
        guard XCUIScreen.main.screenshot().pngRepresentation != before else {
            print("EVE STEP \(name): the page didn't move")
            return
        }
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

    /// Swipes a sheet down, from inside it, until the element in it has gone,
    /// with a look after each swipe. It waits for the sheet to go before
    /// swiping again: a swipe down on the page at its top leaves the reader.
    @MainActor
    private func closeSheet(showing element: XCUIElement, called name: String) {
        for swipe in 1...3 where element.exists {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
            _ = element.waitForNonExistence(timeout: 4)
            shot("\(name.lowercased()), after swipe \(swipe) down")
        }
        XCTAssertFalse(element.exists, "\(name) didn't close when swiped down")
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

        // A control inside a named control is part of it, as a switch is of
        // its row: VoiceOver reads the outer one.
        func visit(_ node: any XCUIElementSnapshot, depth: Int, inPage: Bool, insideNamedControl: Bool) {
            let type = node.elementType
            let frame = node.frame
            let page = inPage || type == .webView
            let label = node.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let control = controls.contains(type)
            let visible = !frame.isEmpty && frame.intersects(bounds)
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
            let named = control && !label.isEmpty
            for child in node.children {
                visit(child, depth: depth + 1, inPage: page, insideNamedControl: insideNamedControl || named)
            }
        }
        visit(root, depth: 0, inPage: false, insideNamedControl: false)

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
    }

    /// Journey's own check, unless the page holds so many buttons (the
    /// supercut's pills) that checking them one by one would take minutes.
    /// The snapshot above has already looked at every button on screen.
    @MainActor
    private func names(_ screen: String) {
        let started = Date()
        let count = app.buttons.count
        if count > 100 {
            print("EVE NAMES \(screen): \(count) buttons, too many to check one at a time; LOOK flagged any on screen without a name")
            return
        }
        checkButtonsHaveNames(screen)
        print("EVE NAMES \(screen): \(count) buttons checked, \(seconds(since: started))")
    }

    /// Apple's accessibility audit of what's on screen. Issues are printed,
    /// not recorded as failures, so the journey's own failures stay readable.
    /// The first issues of each screen are located from a snapshot of their
    /// element; the rest are counted.
    @MainActor
    private func audit(_ screen: String, _ types: XCUIAccessibilityAuditType) {
        let started = Date()
        var count = 0
        var kinds: [String: Int] = [:]
        var explained: Set<String> = []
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
                if !explained.contains(kind) {
                    explained.insert(kind)
                    print("EVE AUDIT \(screen) about \(kind): \(issue.detailedDescription)")
                }
                return true
            }
        } catch {
            print("EVE AUDIT \(screen): the audit couldn't run, \(error)")
        }
        let summary = kinds.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        print("EVE AUDIT \(screen): \(count) issues\(summary.isEmpty ? "" : " (\(summary))"), \(seconds(since: started))")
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
