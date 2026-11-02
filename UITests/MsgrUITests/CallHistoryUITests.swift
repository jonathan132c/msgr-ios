import XCTest

/// MSGR-8.8-IOS: the Calls tab and the conversation's missed-call rows on a simulator. The DEBUG-only
/// `-msgr-ui-test-calls history` launch seeds Mara Okafor's conversation (`-msgr-ui-test-chats conversation`) with a
/// missed voice call, a missed video call and a completed outgoing voice call, written through the same
/// `MessageStore.recordCall` the production recorder uses; `testAPlacedAndEndedCallAppearsOnTheCallsTab` records one
/// through the fixture's REAL coordinator and recorder. Rows are found by accessibility identifier (presence); the
/// 44 pt minimum is measured separately from each row's frame. Every name is the conversation title — the seeded
/// peer's aci is never anywhere in the hierarchy.
final class CallHistoryUITests: XCTestCase {
    /// The seeded peer's (made-up) aci, `ConversationFixture.peerAci`: it must never reach the screen.
    private static let peerAci = "8b0f5a7e-3c2d-4e61-9f8a-1d2c3b4a5e6f"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testMissedVoiceAndVideoRowsOnTheCallsTabWithTheTrustedName() {
        let app = Self.launch(history: true)
        app.tabBars.buttons["tab-calls"].tap()
        XCTAssertTrue(
            app.staticTexts["title-calls"].waitForExistence(timeout: UIWait.standard),
            "the Calls tab never opened"
        )

        let voice = Self.element("call-row-fixture-call-missed-voice", in: app)
        let video = Self.element("call-row-fixture-call-missed-video", in: app)
        XCTAssertTrue(voice.waitForExistence(timeout: 10), "no missed voice call row")
        XCTAssertTrue(video.waitForExistence(timeout: UIWait.standard), "no missed video call row")
        XCTAssertTrue(voice.label.hasPrefix("Mara Okafor, Missed voice call"), voice.label)
        XCTAssertTrue(video.label.hasPrefix("Mara Okafor, Missed video call"), video.label)
        // Newest first: video (13:37) above voice (13:07).
        XCTAssertLessThan(video.frame.minY, voice.frame.minY)

        // Measured layout, separately from presence: every row is at least 44 pt tall.
        for row in [voice, video] {
            XCTAssertGreaterThanOrEqual(row.frame.height, 44, row.identifier)
        }
        Self.assertNoAci(in: app)
    }

    @MainActor
    func testACompletedCallRowShowsPeerDirectionDurationAndTime() {
        let app = Self.launch(history: true)
        app.tabBars.buttons["tab-calls"].tap()

        let completed = Self.element("call-row-fixture-call-completed", in: app)
        XCTAssertTrue(completed.waitForExistence(timeout: 10), "no completed call row")
        XCTAssertTrue(
            completed.label.hasPrefix("Mara Okafor, Outgoing voice call · 2:26, "),
            "the row lacks its peer, direction or duration: \(completed.label)"
        )
        XCTAssertTrue(completed.label.contains(":"), "the row lacks its time: \(completed.label)")
        XCTAssertGreaterThanOrEqual(completed.frame.height, 44)
        Self.assertNoAci(in: app)
    }

    @MainActor
    func testMissedRowsInTheConversationNameThePeer() {
        let app = Self.launch(history: true)
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()
        XCTAssertTrue(Self.element("conversation-title", in: app).waitForExistence(timeout: 10))

        for text in ["Missed voice call from Mara Okafor", "Missed video call from Mara Okafor"] {
            let missed = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
            XCTAssertTrue(missed.waitForExistence(timeout: UIWait.standard), "no conversation row \"\(text)\"")
        }
        Self.assertNoAci(in: app)
    }

    /// The recording itself on a simulator: Voice call placed through the fixture's real coordinator, ended, then
    /// shown on the Calls tab by the recorder registered on that coordinator.
    @MainActor
    func testAPlacedAndEndedCallAppearsOnTheCallsTab() {
        let app = Self.launch(history: false, call: true)
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()
        let voice = app.buttons["conversation-voice-call"]
        XCTAssertTrue(voice.waitForExistence(timeout: 10), "no Voice call button")
        voice.tap()
        let end = app.buttons["call-end"]
        XCTAssertTrue(end.waitForExistence(timeout: 10), "the call screen never opened")
        end.tap()
        XCTAssertTrue(Self.element("conversation-title", in: app).waitForExistence(timeout: UIWait.standard))
        Self.element("conversation-back", in: app).tap()

        app.tabBars.buttons["tab-calls"].tap()
        let predicate = NSPredicate(
            format: "identifier BEGINSWITH 'call-row-' AND label BEGINSWITH %@",
            "Mara Okafor, Outgoing voice call · "
        )
        let recorded = app.descendants(matching: .any).matching(predicate).firstMatch
        XCTAssertTrue(recorded.waitForExistence(timeout: 10), "the ended call never reached the Calls tab")
        Self.assertNoAci(in: app)
    }

    @MainActor
    func testTheCallsTabWithoutHistoryShowsItsEmptyState() {
        let app = Self.launch(history: false)
        app.tabBars.buttons["tab-calls"].tap()
        XCTAssertTrue(Self.element("calls-empty", in: app).waitForExistence(timeout: 10), "no empty state")
        XCTAssertEqual(Self.element("calls-empty", in: app).label, "No calls yet")
    }

    // MARK: - Helpers

    @MainActor
    private static func launch(history: Bool, call: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation"]
        if history {
            app.launchArguments += ["-msgr-ui-test-calls", "history"]
        }
        if call {
            app.launchArguments += ["-msgr-ui-test-call", "relay"]
        }
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10), "the tabs never appeared")
        return app
    }

    /// No element's label, value or identifier carries the peer's aci.
    @MainActor
    private static func assertNoAci(in app: XCUIApplication) {
        let leaked = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS[c] %@ OR identifier CONTAINS[c] %@",
            peerAci,
            peerAci
        ))
        XCTAssertEqual(leaked.count, 0, "the peer's aci is on screen")
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
