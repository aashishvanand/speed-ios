import XCTest

/// Black-box accessibility audit over the Debug demo scenes (no network
/// traffic — demo mode never starts a run). XCUITest's element tree is what
/// VoiceOver reads, so these assertions are the automatable part of the
/// accessibility pass: every element the on-device VoiceOver item
/// (aashishvanand/speed-ios#8) cares about is checked for a readable
/// name and value.
final class AccessibilityUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Launches into a demo scene and waits for the demo state to apply.
    private func launch(_ scene: String, typeSize: String? = nil, extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", scene] + extraArguments
        if let typeSize {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", typeSize]
        }
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        _ = app.staticTexts["Speed Test Result"].waitForExistence(timeout: 10)
        return app
    }

    func testResultSceneReadsCompletely() {
        let app = launch("result")

        // The hero is one element: name, unit and percentile label included.
        let hero = app.otherElements["Download, 90th percentile"]
        XCTAssertTrue(hero.exists)
        XCTAssertEqual(hero.value as? String, "487 Mbps")

        // The chips under it carry their own names and values.
        XCTAssertEqual(app.otherElements["Upload"].value as? String, "92 Mbps")
        XCTAssertEqual(app.otherElements["Idle Latency"].value as? String, "11 ms")
        XCTAssertEqual(app.otherElements["Jitter"].value as? String, "0.9 ms")

        // Info rows combine label and value into one readable line each.
        XCTAssertTrue(app.staticTexts["Video Streaming, Great"].exists)
        XCTAssertTrue(app.staticTexts["Online Gaming, Great"].exists)
        XCTAssertTrue(app.staticTexts["Video Chatting, Great"].exists)
        XCTAssertTrue(app.staticTexts["Server, San Jose (SJC)"].exists)
        XCTAssertTrue(app.staticTexts["Country, United States"].exists)
        XCTAssertTrue(app.staticTexts["Your network, Example Fiber (AS64500)"].exists)

        // The IP is a deliberate reveal: named, but hidden until asked.
        let ip = app.buttons["Your IP"]
        XCTAssertTrue(ip.exists)
        XCTAssertEqual(ip.value as? String, "Hidden")

        // Every control is named. Existence in the tree, not
        // `isHittable`: XCUITest's touch-occlusion heuristic is
        // unreliable under the glass materials, and the swipe-delete
        // test below exercises real touch interaction.
        XCTAssertTrue(app.buttons["Test Again"].exists)
        XCTAssertTrue(app.buttons["History"].exists)
        XCTAssertTrue(app.buttons["Options"].exists)
    }

    /// Speeds from a light or single connection test have to be read
    /// differently, so both say what they are, on the result and in History.
    func testOtherTestTypesAreLabelled() {
        var app = launch("result", extraArguments: ["-demoMode", "light"])
        XCTAssertTrue(app.staticTexts["Light test · Fast connections may read lower"].exists)
        // Its headline can be an average, so it doesn't claim a percentile.
        XCTAssertTrue(app.otherElements["Download"].exists)
        XCTAssertFalse(app.otherElements["Download, 90th percentile"].exists)
        app = launch("result", extraArguments: ["-demoMode", "single_connection"])
        XCTAssertTrue(app.staticTexts["Single connection · Speed of one download or stream"].exists)

        app = launch("history", extraArguments: ["-demoMode", "light"])
        let labelled = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Light test'"))
        XCTAssertTrue(labelled.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(labelled.count, 1)
    }

    func testOptionsOfferEveryTestType() {
        let app = launch("result", extraArguments: ["-testMode", "full"])
        app.buttons["Options"].tap()
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Test Type'")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        for name in ["Full", "Light (up to 25 MB each way)", "Single Connection"] {
            XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 5), name)
        }
    }

    /// A start asked for by the Control Center control goes through the same
    /// checks as the button. The privacy notice, unread here, comes first, so
    /// no test runs.
    func testAStartFromTheControlShowsThePrivacyNotice() {
        let app = XCUIApplication()
        app.launchArguments = ["-requestStartAfter", "0", "-startsAutomatically", "NO", "-acknowledgedSpeedTestPrivacy", "NO"]
        app.launch()
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 10))
        app.buttons["Not Now"].tap()
        XCTAssertTrue(app.buttons["Start Test"].waitForExistence(timeout: 5))
        // Asked once, not again.
        XCTAssertFalse(app.buttons["Continue"].waitForExistence(timeout: 2))
    }

    func testAStartFromTheControlClosesHistoryFirst() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "history", "-requestStartAfter", "10", "-acknowledgedSpeedTestPrivacy", "NO"]
        app.launch()
        XCTAssertTrue(app.buttons["Clear All"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Clear All"].exists)
    }

    func testAStartFromTheControlReplacesTheNoticeOpenedToRead() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "result", "-requestStartAfter", "14", "-acknowledgedSpeedTestPrivacy", "NO"]
        app.launch()
        XCTAssertTrue(app.buttons["Options"].waitForExistence(timeout: 10))
        app.buttons["Options"].tap()
        app.buttons["Privacy and Speed Test"].tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Continue"].exists)
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 20))
    }

    func testBothDirectionsIsAnOptionButNotForLightTests() {
        for (mode, isEnabled) in [("full", true), ("light", false)] {
            let app = launch("result", extraArguments: ["-testMode", mode])
            app.buttons["Options"].tap()
            let toggle = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Also Test Both Directions at Once'")).firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            XCTAssertEqual(toggle.isEnabled, isEnabled, mode)
            keepScreenshot(app, "Options \(mode)")
        }
    }

    func testBothDirectionsResultHasItsOwnRow() {
        func hasRow(_ app: XCUIApplication) -> Bool {
            app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'During both'")).firstMatch.exists
        }
        var app = launch("result", extraArguments: ["-demoBothDirections", "YES"])
        XCTAssertTrue(hasRow(app))
        // Its latency is the worst, so it sets the grade.
        let grade = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Bufferbloat'")).firstMatch
        XCTAssertTrue("\(grade.label) \(grade.value ?? "")".contains("Grade C"), "\(grade.label) \(grade.value ?? "")")

        app = launch("result")
        XCTAssertFalse(hasRow(app))
    }

    func testBothDirectionsWhileRunning() {
        let app = launch("both")
        XCTAssertTrue(app.staticTexts["Testing both directions at once…"].exists)
        XCTAssertEqual(app.otherElements["Loaded Latency"].value as? String, "82 ms")
        // The speeds already measured stay in view.
        XCTAssertTrue((app.otherElements["Download"].value as? String ?? "").hasSuffix("Mbps"))
        XCTAssertTrue((app.otherElements["Upload"].value as? String ?? "").hasSuffix("Mbps"))
        keepScreenshot(app, "Both directions running")
    }

    func testIPVersionsAreShown() {
        for (demo, row) in [
            ("none", "IP version, IPv4"),
            ("both", "Using IPv4, IPv4 11 ms · IPv6 13 ms"),
            ("ipv4", "Using IPv4, IPv4 11 ms · IPv6 not available"),
        ] {
            let app = launch("result", extraArguments: ["-demoIPVersions", demo])
            XCTAssertTrue(app.staticTexts[row].exists, row)
            if demo == "both" {
                app.buttons["Options"].tap()
                let toggle = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Compare IPv4 and IPv6 Latency'")).firstMatch
                XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            } else if demo == "ipv4" {
                app.swipeUp()
                keepScreenshot(app, "IP versions")
            }
        }
    }

    func testMapIsInvisibleToAccessibility() {
        // The colo map is decoration; the rows below it say the same in
        // words. Hidden elements contribute nothing to the tree.
        let app = launch("details")
        XCTAssertEqual(app.descendants(matching: .map).count, 0)
    }

    func testHistoryRowsReadAsOneElementEach() {
        let app = launch("history")
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Clear All"].exists)
        XCTAssertTrue(app.buttons["Export"].exists)

        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wi-Fi,'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        // Connection, date, every metric and the ISP read as one line,
        // with the values as the element's value.
        XCTAssertTrue(row.label.contains("Download, Upload, Latency, Jitter"))
        XCTAssertTrue(row.label.contains("Example Fiber"))
        XCTAssertTrue((row.value as? String ?? "").contains("487 Mbps"))
    }

    private func keepScreenshot(_ app: XCUIApplication, _ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testHistoryChartReadsAsOneSummary() {
        let app = launch("history")
        let chart = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Speed over time'"))
        XCTAssertTrue(chart.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(chart.count, 1)
        let value = chart.firstMatch.value as? String ?? ""
        XCTAssertTrue(value.hasPrefix("9 results, "), value)
        XCTAssertTrue(value.contains("Download between 186 Mbps and 942 Mbps"), value)
        // No point is read by itself.
        let points = app.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS 'varies between'"))
        XCTAssertEqual(points.count, 0)
        keepScreenshot(app, "History speed")

        app.buttons["Loaded Latency"].tap()
        let latency = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Loaded Latency over time'")).firstMatch
        XCTAssertTrue(latency.waitForExistence(timeout: 5))
        XCTAssertTrue((latency.value as? String ?? "").contains(" ms"))
        keepScreenshot(app, "History latency")
    }

    func testHistoryFilterSurvivesClosingHistory() {
        let app = launch("history")
        let filter = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Filter'")).firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 10))
        XCTAssertEqual(filter.label, "Filter, All Results")
        filter.tap()
        let connection = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Connection'")).firstMatch
        XCTAssertTrue(connection.waitForExistence(timeout: 5))
        keepScreenshot(app, "History filter menu")
        connection.tap()
        let cellular = app.buttons["Cellular"]
        XCTAssertTrue(cellular.waitForExistence(timeout: 5))
        cellular.tap()

        let wifi = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wi-Fi,'")).firstMatch
        XCTAssertTrue(wifi.waitForNonExistence(timeout: 5))
        XCTAssertEqual(filter.label, "Filter, Cellular")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Cellular,'")).firstMatch.exists)
        keepScreenshot(app, "History filtered")

        app.buttons["Done"].tap()
        XCTAssertTrue(filter.waitForNonExistence(timeout: 5))
        app.buttons["History"].tap()
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        XCTAssertEqual(filter.label, "Filter, Cellular")

        filter.tap()
        app.buttons["Show All Results"].tap()
        XCTAssertTrue(wifi.waitForExistence(timeout: 5))
    }

    func testAResultCanBeNamed() {
        let app = launch("history")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wi-Fi,'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Living room")
        keepScreenshot(app, "Naming a result")
        // Back without pressing Done on the keyboard: it still saves.
        app.navigationBars["Result"].buttons["BackButton"].tap()
        let named = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Living room, Wi-Fi'")).firstMatch
        XCTAssertTrue(named.waitForExistence(timeout: 5))
        XCTAssertTrue((named.value as? String ?? "").contains("487 Mbps"))
        keepScreenshot(app, "Named row")
    }

    /// Names are cut at 60 characters; the field shows what was kept.
    func testATooLongNameShowsAsStored() {
        let app = launch("history")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wi-Fi,'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(String(repeating: "x", count: 65) + "\n")
        let stored = String(repeating: "x", count: 60)
        XCTAssertTrue(app.textFields.matching(NSPredicate(format: "value == %@", stored)).firstMatch.waitForExistence(timeout: 5))
    }

    func testHistoryAtTheLargestTypeSize() {
        let app = launch("history", typeSize: "UICTContentSizeCategoryAccessibilityXXXL")
        XCTAssertTrue(app.buttons["Filter, All Results"].waitForExistence(timeout: 10))
        keepScreenshot(app, "History largest type")
    }

    func testSwipeDeleteRemovesARowAndUndoRestoresIt() {
        let app = launch("history")
        // The seeded newest row is the only one carrying 487 Mbps.
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wi-Fi,'"))
        let newest = rows.firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 10))
        XCTAssertTrue((newest.value as? String ?? "").contains("487 Mbps"))

        newest.swipeLeft()
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "swipe reveals the Delete action")
        delete.tap()

        // The List is lazy, so counting visible rows is unreliable; the
        // first row must now be a different result instead.
        XCTAssertTrue(newest.waitForExistence(timeout: 5))
        XCTAssertFalse((newest.value as? String ?? "").contains("487 Mbps"), "the deleted row must not still be first")

        // One delete, so the singular form.
        XCTAssertTrue(app.staticTexts["1 result deleted"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Undo banner"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["Undo"].tap()
        let restored = rows.matching(NSPredicate(format: "value CONTAINS '487 Mbps'")).firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 5), "Undo must bring the row back")
        XCTAssertFalse(app.buttons["Undo"].exists)
    }

    func testLandscapeKeepsEverythingReachable() {
        let app = launch("result")
        XCUIDevice.shared.orientation = .landscapeLeft
        // The interface rotates with the device; the window is now wider
        // than it is tall.
        XCTAssertTrue(app.buttons["Test Again"].waitForExistence(timeout: 5))
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertTrue(app.otherElements["Download, 90th percentile"].exists)
        XCTAssertTrue(app.buttons["History"].exists)
        XCUIDevice.shared.orientation = .portrait
    }

    func testLargestTypeSizesStayReadable() {
        // At accessibility sizes the metric chips stack; nothing important
        // may disappear or become untappable.
        let app = launch("result", typeSize: "UICTContentSizeCategoryAccessibilityXXXL")
        XCTAssertTrue(app.otherElements["Download, 90th percentile"].exists)
        XCTAssertTrue(app.buttons["Test Again"].exists)
        XCTAssertTrue(app.buttons["History"].exists)
    }
}
