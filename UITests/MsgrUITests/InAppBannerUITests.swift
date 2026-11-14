import XCTest

/// MSGR-19.2-IOS. Every receive goes through the opt-in encrypted relay and the production coordinator callback.
/// Negative assertions follow its terminal completion signal. The hand clock is independent of wall time.
@MainActor
final class InAppBannerUITests: XCTestCase {
    static let text = "Are you still up for coffee at 4?"
    /// The app `launch` started, read by `wait`'s failure message.
    private var launched: XCUIApplication?

    override func setUp() {
        continueAfterFailure = false
    }

    func testRelayArrivalShowsMaraWithin500msAndTapOpens() {
        let app = launch(reduced: false)
        send("mara", in: app)
        assertBanner(app, name: "Mara Okafor", body: Self.text)
        let latency = element("banner-layout-latency", in: app)
        wait(latency, predicate: NSPredicate(format: "label.doubleValue > 0"))
        XCTAssertLessThanOrEqual(Double(latency.label) ?? .infinity, 0.500, "first observed onscreen frame was late")
        XCTAssertEqual(element("banner-notification-attempts", in: app).label, "0")
        let measurement = XCTAttachment(string: "relay ingress to display-link frame: \(latency.label) seconds")
        measurement.lifetime = .keepAlways
        add(measurement)
        attachScreen("mara-banner")
        app.buttons["in-app-banner-open"].tap()
        wait(element("conversation-title", in: app), label: "Mara Okafor")
        XCTAssertTrue(message(Self.text, in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(element("in-app-banner", in: app).exists)
    }

    func testMaraOpenReceivesIntoTranscriptWithoutBanner() {
        let app = launch()
        openConversation("mara-okafor", name: "Mara Okafor", in: app)
        send("mara", in: app)
        XCTAssertTrue(message(Self.text, in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(element("in-app-banner", in: app).exists)
    }

    func testDadOpenStillShowsMaraBanner() {
        let app = launch()
        openConversation("banner-dad", name: "Dad", in: app)
        send("mara", in: app)
        assertBanner(app, name: "Mara Okafor", body: Self.text)
    }

    func testOtherTabsAndPushedScreensStillShowBanner() {
        let app = launch()
        for tab in ["calls", "stories", "settings"] {
            app.tabBars.buttons["tab-\(tab)"].tap()
            send("mara", in: app)
            XCTAssertTrue(app.buttons["in-app-banner-open"].exists)
            app.buttons["in-app-banner-dismiss"].tap()
        }
        app.tabBars.buttons["tab-chats"].tap()
        openConversation("mara-okafor", name: "Mara Okafor", in: app)
        // Contact profile is a different screen in the same retained chat stack.
        element("conversation-contact-profile", in: app).tap()
        XCTAssertTrue(element("contact-profile-name", in: app).waitForExistence(timeout: 10))
        send("mara", in: app)
        assertBanner(app, name: "Mara Okafor", body: Self.text)
    }

    func testMutedDirectIsSuppressed() {
        let app = launch()
        openConversation("mara-okafor", name: "Mara Okafor", in: app)
        element("conversation-contact-profile", in: app).tap()
        let mute = element("contact-profile-mute", in: app)
        XCTAssertTrue(mute.waitForExistence(timeout: 10))
        mute.tap()
        wait(mute, predicate: NSPredicate(format: "value == 'On'"))
        app.buttons["contact-profile-back"].tap()
        app.buttons["conversation-back"].tap()
        send("mara", in: app)
        XCTAssertFalse(element("in-app-banner", in: app).exists)
    }

    func testMutedGroupOnlyShowsOwnMention() {
        let app = launch()
        app.buttons["banner-mute-group"].tap()
        send("group", in: app)
        XCTAssertFalse(element("in-app-banner", in: app).exists)
        send("mention", in: app)
        assertBanner(app, name: "Tenants Union", body: "@rOwAn can you open the lobby?")
    }

    func testSameConversationUpdatesAndDadReplaces() {
        let app = launch()
        send("mara", in: app)
        send("second", in: app)
        assertBanner(app, name: "Mara Okafor", body: "2 new messages · I can bring the draft")
        XCTAssertEqual(app.buttons.matching(identifier: "in-app-banner-open").count, 1)
        send("dad", in: app)
        assertBanner(app, name: "Dad", body: "Call when you can")
        XCTAssertEqual(app.buttons.matching(identifier: "in-app-banner-open").count, 1)
        app.buttons["in-app-banner-open"].tap()
        wait(element("conversation-title", in: app), label: "Dad")
        XCTAssertTrue(message("Call when you can", in: app).waitForExistence(timeout: 10))
    }

    func testExpiresFourSecondsAfterLastUpdate() {
        let app = launch()
        send("mara", in: app)
        advance("3999", in: app)
        XCTAssertTrue(element("in-app-banner", in: app).exists)
        send("second", in: app)
        advance("1", in: app)
        XCTAssertTrue(element("in-app-banner", in: app).exists, "the old deadline removed the update")
        advance("3999", in: app)
        XCTAssertTrue(element("in-app-banner", in: app).waitForNonExistence(timeout: 5))
    }

    func testPreviewsOffRedactsSingleAndGroupedAccessibilityContent() {
        let app = launch(extra: ["-msgr-ui-test-banner-previews-off"])
        send("mara", in: app)
        assertBanner(app, name: "Mara Okafor", body: "New message")
        assertNoSecret(in: app)
        send("second", in: app)
        assertBanner(app, name: "Mara Okafor", body: "2 new messages")
        assertNoSecret(in: app)
    }

    func testLockedLaunchProcessesRelayWithoutShowingBanner() {
        let app = launch(extra: ["-msgr-ui-test-app-lock", "locked"])
        XCTAssertTrue(app.buttons["app-lock-unlock"].exists)
        send("mara", in: app)
        XCTAssertTrue(app.buttons["app-lock-unlock"].exists)
        XCTAssertFalse(element("in-app-banner", in: app).exists)
        app.buttons["app-lock-unlock"].tap()
        XCTAssertTrue(app.buttons["chat-row-mara-okafor"].waitForExistence(timeout: 10))
        XCTAssertFalse(element("in-app-banner", in: app).exists, "unlock replayed suppressed content")
    }

    func testCloseDismissesWithoutRouting() {
        let app = launch()
        send("mara", in: app)
        app.buttons["in-app-banner-dismiss"].tap()
        XCTAssertTrue(element("in-app-banner", in: app).waitForNonExistence(timeout: 5))
        XCTAssertFalse(element("conversation-title", in: app).exists)
        XCTAssertEqual(element("banner-route", in: app).label, "")
    }

    func testSwipeUpDismissesWithoutRouting() {
        let app = launch()
        send("mara", in: app)
        app.buttons["in-app-banner-open"].swipeUp()
        XCTAssertTrue(element("in-app-banner", in: app).waitForNonExistence(timeout: 5))
        XCTAssertFalse(element("conversation-title", in: app).exists)
        XCTAssertEqual(element("banner-route", in: app).label, "")
    }

    func testAccessibilityLabelsAndTargets() {
        let app = launch()
        send("mara", in: app)
        let open = app.buttons["in-app-banner-open"]
        let dismiss = app.buttons["in-app-banner-dismiss"]
        XCTAssertEqual(open.label, "Open Mara Okafor")
        XCTAssertEqual(dismiss.label, "Dismiss")
        for target in [open, dismiss] {
            XCTAssertGreaterThanOrEqual(target.frame.height.rounded(), 44)
            XCTAssertTrue(target.isHittable)
        }
        attachScreen("banner-accessibility-targets")
    }

    func testBackgroundClearsBannerWithoutReplay() {
        let app = launch()
        send("mara", in: app)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()
        XCTAssertTrue(app.buttons["chat-row-mara-okafor"].waitForExistence(timeout: 10))
        XCTAssertFalse(element("in-app-banner", in: app).exists)
    }

    func launch(extra: [String] = [], reduced: Bool = true) -> XCUIApplication {
        var arguments = [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-in-app-banner", "-msgr-ui-test-banner-clock",
            "-msgr-ui-test-banner-screenshots-off",
        ] + extra
        if reduced {
            arguments.append("-msgr-ui-test-reduce-motion")
        }
        // MSGR-24.2-IOS: every launch goes through MsgrLaunch, which carries the logging mitigation.
        let app = MsgrLaunch.app(arguments: arguments)
        launched = app
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == 'ready'"), object: element("banner-relay-state", in: app)
        )
        let state = element("banner-relay-state", in: app)
        let failure = element("banner-relay-failure", in: app)
        XCTAssertEqual(
            XCTWaiter.wait(for: [ready], timeout: 15), .completed,
            "relay never ready: state '\(state.label)', '\(failure.exists ? failure.label : "<missing>")'"
        )
        return app
    }

    func send(_ kind: String, in app: XCUIApplication) {
        let before = Int(element("banner-relay-completed", in: app).label) ?? 0
        app.buttons["banner-relay-\(kind)"].tap()
        wait(element("banner-relay-completed", in: app), label: "\(before + 1)")
        wait(element("banner-relay-state", in: app), label: "complete")
    }

    func openConversation(_ id: String, name: String, in app: XCUIApplication) {
        let row = app.buttons["chat-row-\(id)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        wait(element("conversation-title", in: app), label: name)
    }

    func advance(_ amount: String, in app: XCUIApplication) {
        let before = Int(element("banner-relay-completed", in: app).label) ?? 0
        app.buttons["banner-clock-\(amount)"].tap()
        wait(element("banner-relay-completed", in: app), label: "\(before + 1)")
    }

    func assertBanner(_ app: XCUIApplication, name: String, body: String) {
        let open = app.buttons["in-app-banner-open"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertEqual(open.label, "Open \(name)")
        XCTAssertEqual(open.value as? String, body)
    }

    func assertNoSecret(in app: XCUIApplication) {
        let banner = element("in-app-banner", in: app)
        // Attached first, so a failing assertion below still leaves the exposed tree as evidence.
        let attachment = XCTAttachment(string: banner.debugDescription)
        attachment.lifetime = .keepAlways
        add(attachment)
        // Only the banner's own attributes and subtree: the description's query chain lists every element of the
        // app, including the chat list row that legitimately previews the same text below the banner.
        let exposedTree = banner.debugDescription.components(separatedBy: "Path to element:").first ?? ""
        XCTAssertTrue(exposedTree.contains("in-app-banner-open"), "the banner's subtree was not described")
        XCTAssertFalse(exposedTree.contains(Self.text))
        XCTAssertFalse(exposedTree.contains("I can bring the draft"))
        let announcement = element("banner-announcement", in: app).label
        XCTAssertFalse(announcement.contains(Self.text))
        XCTAssertFalse(announcement.contains("I can bring the draft"))
        for node in [banner] + banner.descendants(matching: .any).allElementsBoundByIndex {
            let exposed = node.label + (node.value as? String ?? "")
            XCTAssertFalse(exposed.contains(Self.text))
            XCTAssertFalse(exposed.contains("I can bring the draft"))
        }
    }

    func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func message(_ body: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", body)).firstMatch
    }

    func wait(_ element: XCUIElement, label: String) {
        wait(element, predicate: NSPredicate(format: "label == %@", label))
    }

    func wait(_ target: XCUIElement, predicate: NSPredicate) {
        let signal = XCTNSPredicateExpectation(predicate: predicate, object: target)
        guard XCTWaiter.wait(for: [signal], timeout: 15) != .completed else { return }
        let observed = target.exists ? target.label : "<missing>"
        guard let app = launched else {
            XCTFail("\(predicate) never held; observed '\(observed)'")
            return
        }
        let state = element("banner-relay-state", in: app).label
        let failure = element("banner-relay-failure", in: app).label
        XCTFail("\(predicate) never held; observed '\(observed)'; relay \(state) '\(failure)'")
    }

    func attachScreen(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
