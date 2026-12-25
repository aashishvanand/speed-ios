import XCTest

/// The tvOS hands-on checks, automated with the simulated remote: a whole
/// result must fit on one screen, History must open full screen, a long
/// press on a history row must open its Delete menu, and the History and
/// Options buttons must keep their names. Demo scenes keep all of this
/// off the network.
final class TVRemoteUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ scene: String, extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", scene] + extraArguments
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        _ = app.staticTexts["Speed Test Result"].waitForExistence(timeout: 10)
        return app
    }

    /// True when the element's frame intersects the visible screen — tvOS
    /// lists elements beyond the fold with frames outside the window, so
    /// this is how scrolled-into-view shows up in the tree.
    private func isOnScreen(_ element: XCUIElement, of app: XCUIApplication) -> Bool {
        element.exists && element.frame.maxY > 0 && element.frame.minY < app.frame.height
    }

    /// True when the element's whole frame lies inside the screen.
    private func isFullyOnScreen(_ element: XCUIElement, of app: XCUIApplication) -> Bool {
        element.exists && element.frame.minY >= 0 && element.frame.maxY <= app.frame.height
    }

    func testToolbarButtonsAreNamed() {
        let app = launch("result")
        // In the page rather than the nav bar, which truncated them to
        // "Hi…ry" and "O…ns"; titled, so VoiceOver reads the names.
        XCTAssertTrue(app.buttons["History"].exists)
        XCTAssertTrue(app.buttons["Options"].exists)
    }

    func testResultFitsOnOneScreen() {
        // With a plan set, both directions tested, IP versions compared and a note under the title,
        // so everything optional is on screen too.
        let app = launch("result", extraArguments: ["-planDownloadMbps", "500", "-planUploadMbps", "100", "-demoMode", "single_connection", "-demoBothDirections", "YES", "-demoIPVersions", "ipv4"])
        XCTAssertTrue(app.staticTexts["Single connection · Speed of one download or stream"].exists)

        // Three columns: the numbers, the network cards, then latency, with
        // nothing below the fold.
        // The whole card, not just its heading: a card that grew past the
        // fold would keep its title in view while clipping its rows.
        for card in ["Network Quality", "Server Location", "Latency Measurements", "Your Plan"] {
            let element = app.descendants(matching: .any)["ResultCard.\(card)"]
            XCTAssertTrue(element.waitForExistence(timeout: 5), "\(card) card must exist")
            XCTAssertTrue(isFullyOnScreen(element, of: app), "\(card) must fit on screen without scrolling (frame \(element.frame))")
        }
        XCTAssertTrue(isOnScreen(app.buttons["Test Again"], of: app))
        XCTAssertTrue(app.staticTexts["Using IPv4, IPv4 11 ms · IPv6 not available"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Full result"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testHistoryOpensFullScreen() {
        let app = launch("history")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wi-Fi,'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        // A tvOS sheet is a ~620 pt card; full screen, rows get room for
        // every number side by side.
        XCTAssertGreaterThan(row.frame.width, 1000)

        // Both charts, above the rows, each read as one summary.
        for name in ["Speed over time", "Loaded Latency over time"] {
            let chart = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
            XCTAssertTrue(chart.exists, name)
            XCTAssertTrue(isFullyOnScreen(chart, of: app), name)
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "History"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testLongPressDeletesARow() {
        let app = launch("history")
        let remote = XCUIRemote.shared
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 10))

        let newest = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wi-Fi,'")).firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 10))
        XCTAssertTrue((newest.value as? String ?? "").contains("487 Mbps"))

        // Initial focus lands on the first row; holding select opens its
        // context menu. The action surfaces as an other-typed element,
        // not a button.
        remote.press(.select, forDuration: 1.2)
        let delete = app.otherElements["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "holding select on a row must open its Delete menu")

        // The menu's first item takes focus, so select confirms it.
        remote.press(.select)

        XCTAssertTrue(newest.waitForExistence(timeout: 5))
        XCTAssertFalse((newest.value as? String ?? "").contains("487 Mbps"), "the deleted row must be gone")
    }
}
