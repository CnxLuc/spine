import XCTest

/// End-to-end journey for Spine MCP screen context:
/// pairs with a local test server, opens a long synced article, scrolls to a chart,
/// verifies the MCP receives the live screen + chart image and adds a highlight & margin note,
/// then verifies the highlight and note appear live in Spine without tapping Sync.
/// Skips automatically unless SPINE_MCP_E2E_SERVER and SPINE_MCP_E2E_CODE are provided.
final class McpScreenJourney: Journey {
    @MainActor
    func testChartToHighlightAndNoteLiveFlow() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["SPINE_MCP_E2E_SERVER"], !server.isEmpty,
              let code = env["SPINE_MCP_E2E_CODE"], !code.isEmpty else {
            throw XCTSkip("Run locally with SPINE_MCP_E2E_SERVER and SPINE_MCP_E2E_CODE.")
        }

        launch(["-SpineOnboarded", "YES", "-SpineShareServer", server, "-SpineMemorySyncVault", "YES"])

        // 1. Open Settings and pair Library sync with the real pairing code
        UIPasteboard.general.string = code
        tapButton("Settings")
        let paste = app.buttons["Paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 10), "Missing Paste button")
        let field = app.secureTextFields["Private pairing code"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "Missing Private pairing code field")
        field.tap()
        field.typeText(code)
        tapButton("Pair this iPhone")

        // Wait for pairing & initial sync to complete
        let synced = app.staticTexts["Sync is on"]
        XCTAssertTrue(synced.waitForExistence(timeout: 15), "Sync did not connect")
        // Scroll down to Assistant (MCP) section and verify live connected controls
        let copyAddress = app.buttons["Copy MCP address"]
        for _ in 0..<5 {
            if copyAddress.exists && copyAddress.isHittable { break }
            app.swipeUp(velocity: .default)
        }
        XCTAssertTrue(copyAddress.waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["Share open screen"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Copy pairing code"].waitForExistence(timeout: 5))
        shot("Settings Assistant MCP connected")

        tapButton("Done")

        // 2. Open the synced long article (~4,800 words) from the Library
        let articleCell = waitFor("The Clean Energy Inflection of 2026", timeout: 15)
        articleCell.tap()

        // Wait for reader content to render and dismiss the first-run ChatGPT prompt if shown
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 15), "Reader webView did not appear")
        try await Task.sleep(for: .seconds(1.2))
        let notNow = app.buttons["Not now"]
        if notNow.waitForExistence(timeout: 3) {
            notNow.tap()
            try await Task.sleep(for: .milliseconds(600))
        }

        // 3. Jump to "Capacity Additions" via More → Contents so the heading, chart, and prose sit on screen
        tapButton("More")
        let contents = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Contents")).firstMatch
        XCTAssertTrue(contents.waitForExistence(timeout: 5), "More menu has no Contents")
        contents.tap()
        let sectionRow = waitFor("Capacity Additions", timeout: 10)
        sectionRow.tap()
        try await Task.sleep(for: .seconds(2.2))
        shot("Long article scrolled to chart")

        // 4. Ask the real MCP server to verify live screen + chart image + add highlight & margin note!
        let endpoint = URL(string: "\(server)/_e2e/verify-and-highlight")!
        let (data, response) = try await URLSession.shared.data(from: endpoint)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200, "MCP E2E failed: \(String(data: data, encoding: .utf8) ?? "")")

        // 5. Wait ~6.5s WITHOUT tapping Sync for live 4s polling to paint the highlight & note!
        try await Task.sleep(for: .seconds(6.5))
        shot("Live highlight painted on screen")

        // 6. Nudge the highlighted sentence clear of the bottom lens bar, then tap it to open the note!
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
            .press(forDuration: 0.05, thenDragTo: web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        try await Task.sleep(for: .milliseconds(700))
        let highlightedText = web.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] %@", "Notice the sharp inflection between 2022 and 2024")
        ).firstMatch
        XCTAssertTrue(highlightedText.waitForExistence(timeout: 6), "Highlighted text did not appear")
        highlightedText.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35)).tap()
        try await Task.sleep(for: .milliseconds(900))
        shot("Highlight bar tapped")
        let noteBtn = web.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "note")).firstMatch
        XCTAssertTrue(noteBtn.waitForExistence(timeout: 5), "Highlight bar Note button did not appear")
        noteBtn.tap()
        try await Task.sleep(for: .milliseconds(900))
        let noteField = web.textViews.firstMatch
        XCTAssertTrue(noteField.waitForExistence(timeout: 5), "Margin note editor did not open")
        let noteText = (noteField.value as? String ?? "") + " " + noteField.label
        let hasNote = noteText.contains("Huge jump after 2022")
            || web.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS[c] %@ OR label CONTAINS[c] %@", "Huge jump after 2022", "Huge jump after 2022")).firstMatch.exists
        XCTAssertTrue(hasNote, "Expected margin note text, got: \(noteText)")
        shot("Margin note visible in Spine")
    }
}
