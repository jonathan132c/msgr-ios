import XCTest

/// MSGR-7.3-IOS: Linked devices on the DEBUG-only seeded launch (`-msgr-ui-test-keychain registered`,
/// `-msgr-ui-test-chats empty`), whose device service is the fixture's five devices (this phone + four linked) and
/// never reaches a server.
final class LinkedDevicesUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// AC3: five devices — the Privacy row reads Linked devices 5 of 5, the list shows the four non-primary rows, and
    /// Link new device is disabled with the limit copy.
    @MainActor
    func testFiveDevicesReadFiveOfFiveListFourRowsAndDisableLinking() {
        let app = Self.openPrivacy()
        let row = Self.element("privacy-row-linked-devices", in: app)
        XCTAssertEqual(row.label, "Linked devices")
        XCTAssertTrue(Self.waitForValue(row, "5 of 5"), "the Privacy row did not read 5 of 5")

        row.tap()
        XCTAssertTrue(
            app.staticTexts["title-linked-devices"].waitForExistence(timeout: UIWait.standard),
            "Linked devices never opened"
        )
        for id in 2 ... 5 {
            XCTAssertTrue(
                Self.element("linked-device-row-\(id)", in: app).waitForExistence(timeout: UIWait.standard),
                "device \(id) is not listed"
            )
        }
        XCTAssertTrue(Self.isAbsent("linked-device-row-1", in: app), "this phone is listed")
        let link = app.buttons["linked-devices-link"]
        XCTAssertTrue(link.exists)
        XCTAssertFalse(link.isEnabled, "Link new device is enabled at 5 devices")
        XCTAssertGreaterThanOrEqual(link.frame.height, 44)
        XCTAssertEqual(app.staticTexts["linked-devices-limit"].label, "You've reached the limit of 5 devices")
        XCTAssertEqual(app.staticTexts["linked-devices-count"].label, "5 of 5")
    }

    /// AC4: swiping device 3's row offers Unlink; after the confirmation the row is gone and the count follows.
    @MainActor
    func testUnlinkingDevice3AfterTheConfirmationRemovesItsRow() {
        let app = Self.openPrivacy()
        Self.element("privacy-row-linked-devices", in: app).tap()
        let device3 = Self.element("linked-device-row-3", in: app)
        XCTAssertTrue(device3.waitForExistence(timeout: UIWait.standard), "device 3 is not listed")

        device3.swipeLeft()
        let unlink = app.buttons["Unlink"].firstMatch
        XCTAssertTrue(unlink.waitForExistence(timeout: UIWait.standard), "the swipe offered no Unlink")
        unlink.tap()
        // The iOS 26 confirmation dialog exposes its action twice in the accessibility tree (as it does the swipe's
        // Unlink above), so an exact-one query cannot be tapped: take the first match.
        let confirm = app.buttons["linked-devices-unlink-confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: UIWait.standard), "no confirmation before unlinking")
        XCTAssertFalse(Self.isAbsent("linked-device-row-3", in: app), "the row went before the confirmation")
        confirm.tap()

        let gone = NSPredicate(format: "exists == false")
        expectation(
            for: gone,
            evaluatedWith: app.descendants(matching: .any).matching(identifier: "linked-device-row-3").firstMatch
        )
        waitForExpectations(timeout: UIWait.standard)
        XCTAssertTrue(Self.element("linked-device-row-2", in: app).exists)
        XCTAssertEqual(app.staticTexts["linked-devices-count"].label, "4 of 5")
        XCTAssertTrue(app.buttons["linked-devices-link"].isEnabled, "a free slot re-enables Link new device")

        app.buttons["linked-devices-back"].tap()
        XCTAssertTrue(
            app.staticTexts["title-privacy"].waitForExistence(timeout: UIWait.standard),
            "Back did not return"
        )
        XCTAssertTrue(
            Self.waitForValue(Self.element("privacy-row-linked-devices", in: app), "4 of 5"),
            "the Privacy row did not follow the unlink"
        )
    }

    // MARK: - Helpers

    @MainActor
    private static func openPrivacy() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "empty"]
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
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "privacy-row-username").firstMatch
                .waitForExistence(timeout: UIWait.standard),
            "the Privacy rows never loaded"
        )
        return app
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

    /// The element with `identifier`, whatever its type: waited for (bounded, on its own existence) and scrolled
    /// into view, at most three swipes, so its frame is on screen and clear of the tab bar. One that never appears is
    /// returned as it is, so an absence can be asserted.
    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let element = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        guard element.waitForExistence(timeout: UIWait.standard) else { return element }
        var swipes = 0
        while !isClear(element, in: app), swipes < 3 {
            app.swipeUp()
            swipes += 1
        }
        XCTAssertTrue(isClear(element, in: app), "\(identifier) is not fully visible for interaction")
        return element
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

    /// Whether `identifier` is absent right now (no wait: the screen already settled on what it lists).
    @MainActor
    private static func isAbsent(_ identifier: String, in app: XCUIApplication) -> Bool {
        !app.descendants(matching: .any).matching(identifier: identifier).firstMatch.exists
    }
}
