import XCTest

/// MSGR-7.3-IOS: Linked devices on the DEBUG-only seeded launch (`-msgr-ui-test-keychain registered`,
/// `-msgr-ui-test-chats empty`), whose device service is the fixture's five devices (this phone + four linked) and
/// never reaches a server.
final class LinkedDevicesUITests: XCTestCase, PressTraceReading {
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
    func testUnlinkingDevice3AfterTheConfirmationRemovesItsRow() throws {
        let app = Self.openPrivacy(extra: ["-msgr-ui-test-press-probe"])
        Self.element("privacy-row-linked-devices", in: app).tap()
        let device3 = Self.element("linked-device-row-3", in: app)
        XCTAssertTrue(device3.waitForExistence(timeout: UIWait.standard), "device 3 is not listed")

        device3.swipeLeft()
        let unlink = app.buttons["linked-device-unlink-3"]
        XCTAssertTrue(unlink.waitForExistence(timeout: UIWait.standard), "the swipe offered no Unlink")
        XCTAssertGreaterThan(unlink.frame.midX, device3.frame.midX, "Unlink appears on the trailing side")
        unlink.tap()
        let confirm = app.buttons["linked-devices-unlink-confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: UIWait.standard), "no confirmation before unlinking")
        XCTAssertFalse(Self.isAbsent("linked-device-row-3", in: app), "the row went before the confirmation")
        let confirmFrame = confirm.frame
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists {
            let frame = cancel.frame
            XCTAssertFalse(frame.intersects(confirmFrame.insetBy(dx: 1, dy: 1)))
            try pressNativeAction(cancel, traceID: "msgr-alert-cancel", in: app)
        } else {
            // iOS 26 uses the area outside its native confirmation to cancel.
            app.cancelDialog()
        }
        XCTAssertTrue(confirm.waitForNonExistence(timeout: UIWait.standard))
        XCTAssertTrue(device3.waitForExistence(timeout: UIWait.standard), "cancel removed the device")
        device3.swipeLeft()
        XCTAssertTrue(unlink.waitForExistence(timeout: UIWait.standard))
        unlink.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(confirm.frame, confirmFrame)
        try pressNativeAction(confirm, traceID: "linked-devices-unlink-confirm", in: app)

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

    @MainActor
    func testDeviceRowMovesBeforeTheSwipeEnds() throws {
        let app = Self.openPrivacy(extra: ["-msgr-ui-test-device-swipe"])
        Self.element("privacy-row-linked-devices", in: app).tap()
        let row = Self.element("linked-device-row-3", in: app)
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        start.press(
            forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: -40, dy: 0)),
            withVelocity: .slow, thenHoldForDuration: 0.4
        )
        let unlink = app.buttons["linked-device-unlink-3"]
        XCTAssertTrue(unlink.waitForExistence(timeout: UIWait.standard))
        let offset = try XCTUnwrap((row.value as? String).flatMap(Double.init))
        XCTAssertGreaterThan(offset, 0)
        XCTAssertLessThan(offset, unlink.frame.width)
    }

    @MainActor
    func testUnlinkFillsTheEntireRowAtLargeTextSizes() throws {
        let app = Self.openPrivacy(extra: [
            "-msgr-ui-test-press-probe",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
        ])
        Self.element("privacy-row-linked-devices", in: app).tap()
        let device = Self.element("linked-device-row-2", in: app)
        device.swipeLeft()

        let unlink = app.buttons["linked-device-unlink-2"]
        XCTAssertTrue(unlink.waitForExistence(timeout: UIWait.standard))
        let row = device.frame
        XCTAssertGreaterThan(row.height, 52, "the fixture must exceed the minimum row height")
        XCTAssertEqual(unlink.frame.minY, row.minY, accuracy: 0.5)
        XCTAssertEqual(unlink.frame.maxY, row.maxY, accuracy: 0.5)

        let frame = unlink.frame
        holdAndDragOff(
            from: unlink.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
            offset: CGVector(dx: -180, dy: 0)
        )
        let trace = try waitForRelease("linked-device-unlink-2", in: app)
        XCTAssertTrue(trace.contains { $0.paint.pressed && $0.paint.isExpanded })
        let held = try capture("linked-device-unlink-2-held", in: app)
        let restored = try capture("linked-device-unlink-2-restored", in: app)
        let tint = try XCTUnwrap(restored.pixel(at: CGPoint(x: 7, y: 2 + frame.height / 2)))
        // Both crops include a 2 pt margin. Compare the first exterior pixel on each side with the
        // action's interior, allowing for resampling the simulator's display into the 2x window crop.
        let edges = [
            CGPoint(x: -0.25, y: frame.height / 2), CGPoint(x: frame.width + 0.25, y: frame.height / 2),
            CGPoint(x: frame.width / 2, y: -0.25), CGPoint(x: frame.width / 2, y: frame.height + 0.25),
        ]
        for edge in edges {
            let position = CGPoint(x: 2 + edge.x, y: 2 + edge.y)
            let releasedPixel = try XCTUnwrap(restored.pixel(at: position))
            let pressedPixel = try XCTUnwrap(held.pixel(at: position))
            let releasedDistance = zip(releasedPixel, tint).map { abs($0 - $1) }.reduce(0, +)
            let pressedDistance = zip(pressedPixel, tint).map { abs($0 - $1) }.reduce(0, +)
            XCTAssertLessThan(pressedDistance * 2, releasedDistance, "Unlink edge \(edge)")
        }
    }

    @MainActor
    func testRightToLeftSwipeRevealsUnlinkOnTheLeft() {
        let app = Self.openPrivacy(extra: [
            "-AppleLanguages", "(ar)", "-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES",
        ])
        Self.element("privacy-row-linked-devices", in: app).tap()
        let device = Self.element("linked-device-row-3", in: app)
        let unlink = app.buttons["linked-device-unlink-3"]
        device.swipeLeft()
        XCTAssertFalse(unlink.exists, "Swiping toward trailing should keep Unlink closed")
        device.swipeRight()
        XCTAssertTrue(unlink.waitForExistence(timeout: UIWait.standard), "Swiping toward leading should reveal Unlink")
        XCTAssertLessThan(unlink.frame.midX, device.frame.midX)
        unlink.tap()
        XCTAssertTrue(app.buttons["linked-devices-unlink-confirm"].waitForExistence(timeout: UIWait.standard))
    }

    // MARK: - Helpers

    @MainActor
    private func pressNativeAction(_ button: XCUIElement, traceID: String, in app: XCUIApplication) throws {
        let frame = button.frame
        // Activate the native row through its padding, away from the action label.
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).press(forDuration: 0.8)
        let trace = try waitForRelease(traceID, in: app)
        let held = try XCTUnwrap(trace.last { $0.paint.pressed && $0.paint.isExpanded })
        XCTAssertEqual(held.paint.nominal.width, frame.width, accuracy: 1)
        XCTAssertEqual(held.paint.nominal.height, frame.height, accuracy: 1)
    }

    @MainActor
    private static func openPrivacy(extra: [String] = []) -> XCUIApplication {
        let app = MsgrLaunch
            .app(arguments: ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "empty"] + extra)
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
