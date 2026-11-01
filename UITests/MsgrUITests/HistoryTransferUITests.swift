import XCTest

/// MSGR-7.6-IOS: the "Transfer message history?" decision on the DEBUG-only seeded launch with the history fixture
/// (`-msgr-ui-test-history fixture`): the device service starts at three devices and its link adds "iPad"; the
/// invisible probe (`ui-test-history-scan`) stands in for the camera, and the fixture's decision holds until
/// `ui-test-history-finish` releases it. Nothing reaches a server.
final class HistoryTransferUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// The dialog offers Transfer history / Start fresh (and Cancel where the runtime draws it); Transfer history
    /// shows the progress line and keeps Link new device disabled until the transfer ended, then reports it.
    @MainActor
    func testTransferHistoryShowsProgressAndBlocksASecondLinkUntilItEnds() {
        let app = Self.openLinkedDevicesAndLink()
        XCTAssertTrue(app.staticTexts["Transfer message history?"].exists, "the dialog has no title")
        XCTAssertTrue(app.buttons["linked-devices-history-start-fresh"].firstMatch.exists, "no Start fresh")

        app.buttons["linked-devices-history-transfer"].firstMatch.tap()

        let progress = app.descendants(matching: .any).matching(identifier: "linked-devices-history").firstMatch
        XCTAssertTrue(
            progress.waitForExistence(timeout: UIWait.standard),
            "no progress line while history is being sent"
        )
        let link = app.buttons["linked-devices-link"]
        XCTAssertFalse(link.isEnabled, "Link new device is enabled while history is being sent")

        app.buttons["ui-test-history-finish"].tap()
        XCTAssertTrue(
            Self.waitForLabel(app.staticTexts["linked-devices-notice"], "Message history sent to your new device"),
            "the transfer's result was never shown"
        )
        XCTAssertFalse(progress.exists, "the progress line outlived the transfer")
        XCTAssertTrue(link.isEnabled, "Link new device did not come back after the transfer")
    }

    /// Cancel sends nothing: no progress line, and the notice still reports only the link.
    @MainActor
    func testCancelSendsNothing() {
        let app = Self.openLinkedDevicesAndLink()

        app.cancelDialog()

        let dialogGone = NSPredicate(format: "exists == false")
        expectation(for: dialogGone, evaluatedWith: app.buttons["linked-devices-history-transfer"].firstMatch)
        waitForExpectations(timeout: UIWait.standard)
        XCTAssertFalse(
            app.descendants(matching: .any).matching(identifier: "linked-devices-history").firstMatch.exists,
            "Cancel started a transfer"
        )
        XCTAssertEqual(app.staticTexts["linked-devices-notice"].label, "Linked: iPad")
        XCTAssertTrue(app.buttons["linked-devices-link"].isEnabled)
    }

    // MARK: - Helpers

    /// Launches with the history fixture, opens Linked devices (3 of 5), scans the fixture code through the probe,
    /// accepts "Link this device?" and waits for the history decision to come up.
    @MainActor
    private static func openLinkedDevicesAndLink() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "empty", "-msgr-ui-test-history", "fixture",
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Chats never appeared")
        app.tabBars.buttons["tab-settings"].tap()
        let privacy = app.buttons["settings-row-privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout: UIWait.standard), "Privacy row never appeared")
        privacy.tap()
        XCTAssertTrue(
            app.staticTexts["title-privacy"].waitForExistence(timeout: UIWait.standard),
            "Privacy never opened"
        )
        let row = app.descendants(matching: .any).matching(identifier: "privacy-row-linked-devices").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the Linked devices row never appeared")
        XCTAssertTrue(waitForValue(row, "3 of 5"), "the Privacy row did not read the fixture's 3 of 5")
        // The row sits low on Privacy: it can read hittable while it is under the floating tab bar, and a tap there
        // lands on the bar (Settings again), so scroll until it is clear of the bar first.
        var swipes = 0
        while !isClear(row, in: app), swipes < 3 {
            app.swipeUp()
            swipes += 1
        }
        XCTAssertTrue(isClear(row, in: app), "the Linked devices row is not fully visible for interaction")
        row.tap()
        XCTAssertTrue(
            app.staticTexts["title-linked-devices"].waitForExistence(timeout: UIWait.standard),
            "Linked devices never opened"
        )
        XCTAssertTrue(
            waitForLabel(app.staticTexts["linked-devices-count"], "3 of 5"),
            "Linked devices did not open on the fixture's three devices"
        )

        app.buttons["ui-test-history-scan"].tap()
        let confirm = app.buttons["linked-devices-link-confirm"].firstMatch
        XCTAssertTrue(
            confirm.waitForExistence(timeout: UIWait.standard),
            "the scanned code raised no link confirmation"
        )
        confirm.tap()

        // The screen polls GET /devices every 2 s after the link, so the decision follows the first poll.
        XCTAssertTrue(
            app.buttons["linked-devices-history-transfer"].firstMatch.waitForExistence(timeout: 15),
            "no history decision after the link"
        )
        return app
    }

    /// Waits (bounded, on the element's own label) until `element` reads `label`.
    @MainActor
    private static func waitForLabel(_ element: XCUIElement, _ label: String) -> Bool {
        let predicate = NSPredicate(format: "label == %@", label)
        return XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: element)],
            timeout: 10
        ) == .completed
    }

    /// Waits (bounded, on the element's own value) until `element` reads `value`.
    @MainActor
    private static func waitForValue(_ element: XCUIElement, _ value: String) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        return XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: element)],
            timeout: UIWait.standard
        ) == .completed
    }

    /// Whether `element` can take a tap: hittable AND not under the floating tab bar, which content scrolls beneath
    /// (a row there still reads hittable, but a tap on it lands on the bar).
    @MainActor
    private static func isClear(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.isHittable else { return false }
        let scrollView = app.scrollViews.firstMatch
        let viewport = scrollView.exists ? scrollView.frame.intersection(app.frame) : app.frame
        guard !viewport.isEmpty, viewport.contains(element.frame) else { return false }
        let tabBar = app.tabBars.firstMatch
        guard tabBar.exists else { return true }
        return element.frame.maxY <= tabBar.frame.minY
    }
}
