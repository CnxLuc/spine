import XCTest

/// Drives the app the way a reader would, in the simulator.
final class ReaderUITests: XCTestCase {
    @MainActor
    func testTouchingThePageKeepsTheAppRunning() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SpineOpen", "first", "-SpineOnboarded", "YES"]
        app.launch()
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 10), "No article opened: -SpineOpen first needs an article in the library")
        sleep(2)
        page.tap()
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground)
        page.swipeUp()
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground)
        page.swipeUp(velocity: .fast)
        sleep(2)
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// In Book, flicks turn pages both ways, and a swipe from the screen's edge
    /// still leaves. The swipe back that quick flicks used to set off depends on
    /// their speed: DuoLayoutTests checks that it is held off.
    @MainActor
    func testFlicksTurnPagesAndTheEdgeStillLeaves() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "One page at a time, on a phone")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-SpineOpen", "first", "-SpineOnboarded", "YES", "-SpineLens", "read", "-compactLayout", "book"]
        app.launch()
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 10), "No article opened: -SpineOpen first needs an article in the library")
        let folio = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Page ' AND label CONTAINS ' of '")).firstMatch
        XCTAssertTrue(folio.waitForExistence(timeout: 15), "Book didn’t lay the article out in pages")

        func number() -> Int? { folio.exists ? folio.label.split(separator: " ").dropFirst().first.flatMap { Int($0) } : nil }
        func flick(from start: CGFloat, to end: CGFloat) {
            app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.55))
                .press(forDuration: 0.01, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: end, dy: 0.55)),
                       withVelocity: .fast, thenHoldForDuration: 0)
            sleep(2)
        }
        func shot(_ name: String) {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "Book pages \(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        let first = try XCTUnwrap(number())
        flick(from: 0.85, to: 0.2)
        flick(from: 0.85, to: 0.2)
        shot("two on")
        XCTAssertEqual(number(), first + 2, "Two flicks to the left turn two pages")
        flick(from: 0.3, to: 0.95)
        shot("one back")
        XCTAssertEqual(number(), first + 1, "A flick to the right goes back a page and stays in the article")

        // 2 points in, and held a little longer than a flick: from the very
        // edge for 10 ms, a slow Mac's simulator sometimes misses it. No
        // further in: from 6 points, the page turns back instead (9 of 9 tries).
        func swipeFromEdge(_ start: CGFloat) {
            app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.55))
                .press(forDuration: 0.03, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.55)),
                       withVelocity: .default, thenHoldForDuration: 0)
        }
        swipeFromEdge(0.005)
        // Still there: the swipe was missed. A page it turned instead is a failure.
        if !folio.waitForNonExistence(timeout: 5), number() == first + 1 { swipeFromEdge(0.0025) }
        let left = folio.waitForNonExistence(timeout: 5)
        shot("after the edge")
        XCTAssertTrue(left, "A swipe from the screen’s edge leaves the article")
    }
}
