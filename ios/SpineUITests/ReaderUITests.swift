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
}
