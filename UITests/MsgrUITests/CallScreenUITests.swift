import XCTest

/// MSGR-8.3-IOS AC-f: the foreground voice call over the DEBUG-only call fixture (`-msgr-ui-test-call relay|direct`,
/// `UITestCallFixture`): the REAL call coordinator and presentation over scripted signaling and a scripted peer
/// connection — no network, no TURN, no WebRTC. Voice call in the seeded conversation opens the sensitive call screen;
/// Mute updates the screen; End terminates the call and returns to the conversation; and the scripted selected
/// candidate pair decides the relayed / direct line. CallWiringTests records the matching media mute/unmute actions.
final class CallScreenUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testVoiceCallOpensTheCallScreenMuteTogglesTheTrackAndEndReturnsToTheChat() {
        let app = Self.openCall(pair: "relay")

        let name = Self.element("call-peer-name", in: app)
        XCTAssertEqual(name.label, "Mara Okafor")
        let status = Self.element("call-status", in: app)
        Self.wait(for: status, label: "Encrypted · relayed")
        XCTAssertFalse(app.buttons["conversation-voice-call"].isHittable, "the call screen does not cover the chat")

        let mute = app.buttons["call-mute"]
        XCTAssertGreaterThanOrEqual(mute.frame.height, 44)
        XCTAssertGreaterThanOrEqual(mute.frame.width, 44)
        XCTAssertEqual(mute.value as? String, "Microphone on")
        mute.tap()
        Self.wait(for: mute, value: "Microphone off")
        XCTAssertTrue(Self.element("call-self-tile", in: app).label.contains("muted"))
        mute.tap()
        Self.wait(for: mute, value: "Microphone on")

        let end = app.buttons["call-end"]
        XCTAssertGreaterThanOrEqual(end.frame.height, 44)
        end.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: name)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, "End did not close the call screen")
        XCTAssertTrue(Self.element("conversation-title", in: app).waitForExistence(timeout: 5))
    }

    @MainActor
    func testADirectPairReadsDirect() {
        let app = Self.openCall(pair: "direct")

        Self.wait(for: Self.element("call-status", in: app), label: "Encrypted · direct")
        let state = Self.element("call-state", in: app)
        XCTAssertTrue(state.label.contains(":"), "a connected call shows its duration, got \(state.label)")
    }

    // MARK: - Helpers

    @MainActor
    private static func openCall(pair: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation", "-msgr-ui-test-call", pair,
        ]
        app.launch()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()
        let voice = app.buttons["conversation-voice-call"]
        XCTAssertTrue(voice.waitForExistence(timeout: 10), "no Voice call button")
        XCTAssertTrue(voice.isEnabled, "Voice call is disabled in an accepted 1:1 chat")
        voice.tap()
        XCTAssertTrue(element("call-peer-name", in: app).waitForExistence(timeout: 10), "the call screen never opened")
        return app
    }

    @MainActor
    private static func wait(for element: XCUIElement, label: String) {
        let predicate = NSPredicate(format: "label == %@", label)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, "never read \(label)")
    }

    @MainActor
    private static func wait(for element: XCUIElement, value: String) {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, "never read \(value)")
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
