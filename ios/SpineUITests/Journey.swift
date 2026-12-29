import XCTest

/// A reader's journey through Spine, the way a person would take it, with a
/// screenshot at each step. The screenshots stay in the result bundle that CI
/// keeps: `gh run download <run id>`, then
/// `xcrun xcresulttool export attachments --path Spine.xcresult --output-path shots`.
///
/// Debug builds read a stand-in for OpenAI instead of the real one. CI starts
/// four of them before the tests:
///   8765  signs in and reads normally
///   8766  answers every read with ChatGPT's usage limit
///   8767  hands out sign-ins that run out after 20 seconds
///   8768  says the person's plan can't be used in other apps
///
/// With something else on those ports, start them on others and say where they
/// begin: `TEST_RUNNER_SPINE_STANDIN_PORT_BASE=8865 xcodebuild test …`.
class Journey: XCTestCase {
    enum StandIn: Int {
        case normal, limit, shortLived, ineligible
        /// The share server, which ShareLinkJourney reads from.
        case share

        var address: String {
            let base = ProcessInfo.processInfo.environment["SPINE_STANDIN_PORT_BASE"].flatMap(Int.init) ?? 8765
            return "http://127.0.0.1:\(base + rawValue)"
        }
    }

    var app: XCUIApplication!
    private var step = 0

    @MainActor var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    /// Starts Spine from nothing: no library, no sign-in, no settings.
    @MainActor
    func launch(_ arguments: [String] = [], standIn: StandIn = .normal, reset: Bool = true) {
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        let server = standIn.address
        app.launchArguments = (reset ? ["-SpineReset", "YES"] : [])
            + ["-SpineOpenAIIssuer", server, "-SpineOpenAIAPI", "\(server)/v1"]
            + arguments
        app.launch()
    }

    /// Spine as a friend first sees it after installing: a reset empties the
    /// library for that launch only, and the next launch adds the sample essay,
    /// as a fresh install does.
    @MainActor
    func launchAsNewInstall(_ arguments: [String] = [], standIn: StandIn = .normal) {
        launch(standIn: standIn)
        app.terminate()
        launch(arguments, standIn: standIn, reset: false)
    }

    /// A screenshot of the whole screen, numbered in the order taken.
    @MainActor
    func shot(_ name: String) {
        step += 1
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = String(format: "%@ %02d %@", String(describing: type(of: self)), step, name)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// iOS asks before an app opens a sign-in sheet; a person taps Continue. On
    /// a busy Mac it has taken over 20 seconds to ask.
    @MainActor
    func allowSignInSheet(timeout: TimeInterval = 60) {
        let alert = springboard.alerts.firstMatch
        guard alert.waitForExistence(timeout: timeout) else { return }
        shot("iOS asks to sign in")
        let continueButton = alert.buttons["Continue"]
        if continueButton.exists { continueButton.tap() } else { alert.buttons.element(boundBy: alert.buttons.count - 1).tap() }
    }

    /// Waits for any element whose label contains the text.
    @MainActor
    @discardableResult
    func waitFor(_ text: String, timeout: TimeInterval = 15) -> XCUIElement {
        let match = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: timeout), "Never saw “\(text)”")
        return match
    }

    /// Scrolls a form until this shows. A form makes rows only as they come into
    /// view, and a swipe coasts past them, so this drags and holds.
    @MainActor
    func scrollDown(to element: XCUIElement) {
        for _ in 0..<14 where !(element.exists && element.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.8))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.4)),
                       withVelocity: .default, thenHoldForDuration: 0.2)
        }
    }

    /// Taps the first button whose label contains the text.
    @MainActor
    func tapButton(_ text: String, timeout: TimeInterval = 10) {
        let button = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: timeout), "No button “\(text)”")
        if button.exists { button.tap() }
    }

    /// Every button on screen has a name VoiceOver can read.
    @MainActor
    func checkButtonsHaveNames(_ screen: String) {
        for button in app.buttons.allElementsBoundByIndex where button.exists && button.isHittable {
            XCTAssertFalse(button.label.trimmingCharacters(in: .whitespaces).isEmpty, "A button on \(screen) has no name: \(button.debugDescription)")
        }
    }
}
