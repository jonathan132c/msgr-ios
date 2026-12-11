import XCTest

/// MSGR-32.9-IOS AC3, the iPad UI pass (`make uitest-ipad`): at regular width the call shows the artboard's layout
/// (design/msgr/iPadCall.dc.html) — "Back to chat", the peer's name, "End-to-end encrypted · <duration>", the floating
/// "Call controls" bar with "Leave call" — and Back to chat minimizes the call into the return-to-call bar ABOVE the
/// split view, where it returns to the same session and Leave call ends it. Launched over the DEBUG call fixture
/// (`-msgr-ui-test-call relay`: the real coordinator and presentation over scripted signaling) from the conversation's
/// production Video call action.
///
/// A full-screen iPad is always horizontally regular. On an iPhone destination (the focused iPhone pass may select this
/// file) the call is compact by design, so the suite skips there; CallScreenUITests and CallMinimizeUITests keep the
/// compact screen. The device check lives only in this test target: app code decides by the size class alone.
final class IPadCallUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testBackToChatMinimizesIntoTheReturnToCallBarInTheSplitView() throws {
        let app = try Self.openRegularCall()
        let window = app.windows.firstMatch.frame

        let back = Self.element("call-back-to-chat", in: app)
        XCTAssertEqual(back.label, "Back to chat")
        XCTAssertGreaterThanOrEqual(back.frame.width, 44)
        XCTAssertGreaterThanOrEqual(back.frame.height, 44)
        XCTAssertEqual(Self.element("call-peer-name", in: app).label, "Mara Okafor")
        let status = Self.element("call-status", in: app)
        XCTAssertTrue(status.label.hasPrefix("End-to-end encrypted · "), "status line: \(status.label)")
        Self.wait(for: status, value: "Encrypted · relayed")
        XCTAssertEqual(Self.element("call-controls", in: app).label, "Call controls")
        let leave = Self.element("call-leave", in: app)
        XCTAssertEqual(leave.label, "Leave call")
        XCTAssertEqual(leave.frame.width, 88, accuracy: 1)
        XCTAssertFalse(Self.element("call-minimize", in: app).exists, "the compact call screen drew on the iPad")
        Self.assertPeerConnections(app, 1)

        back.tap()
        Self.waitGone(Self.element("call-peer-name", in: app), "Back to chat did not close the call screen")
        let banner = Self.element("active-call-banner", in: app)
        XCTAssertTrue(banner.waitForExistence(timeout: UIWait.standard), "no return-to-call bar")
        let frame = banner.frame
        XCTAssertGreaterThanOrEqual(frame.height.rounded(), 44, "the bar is under 44 pt")
        XCTAssertGreaterThanOrEqual(frame.width, window.width * 0.9, "the bar is not a bar")
        XCTAssertLessThan(frame.minY, window.height * 0.2, "the bar is not at the top")
        XCTAssertTrue(banner.isHittable, "the bar cannot be tapped")
        XCTAssertTrue(banner.label.contains("Active call with Mara Okafor"), "bar label: \(banner.label)")

        // The split view is up under it: the sidebar below the bar, the chat list and the open conversation usable.
        let sidebar = Self.element("sidebar-chats", in: app)
        XCTAssertTrue(sidebar.waitForExistence(timeout: UIWait.standard), "no sidebar under the bar")
        XCTAssertLessThanOrEqual(frame.maxY, sidebar.frame.minY + 0.5, "the bar is not above the split view")
        XCTAssertTrue(app.buttons["chat-row-mara-okafor"].isHittable, "the chat list is not usable under the bar")
        XCTAssertTrue(Self.element("conversation-title", in: app).exists, "the conversation left the detail column")
    }

    @MainActor
    func testTheBarReturnsToTheSameCallAndLeaveCallEndsIt() throws {
        let app = try Self.openRegularCall()
        let camera = Self.element("call-camera", in: app)
        Self.wait(for: camera, value: "Camera on")
        Self.element("call-back-to-chat", in: app).tap()

        let banner = Self.element("active-call-banner", in: app)
        XCTAssertTrue(banner.waitForExistence(timeout: UIWait.standard), "no return-to-call bar")
        banner.tap()
        XCTAssertTrue(
            Self.element("call-back-to-chat", in: app).waitForExistence(timeout: UIWait.standard),
            "the bar did not return to the regular call screen"
        )
        Self.waitGone(banner, "the bar stayed up over the returned call")
        // No re-tap: a preserved session still reads on, and no second peer connection was built.
        Self.wait(for: Self.element("call-status", in: app), value: "Encrypted · relayed")
        XCTAssertEqual(camera.value as? String, "Camera on", "returning lost the video track")
        Self.assertPeerConnections(app, 1)

        Self.element("call-leave", in: app).tap()
        Self.waitGone(Self.element("call-peer-name", in: app), "Leave call did not close the call screen")
        Self.waitGone(banner, "Leave call left the return-to-call bar up")
    }

    // MARK: - Steps

    /// Launches over the call fixture on an iPad destination (skipped anywhere else) and places a video call from the
    /// conversation opened in the split view's detail column.
    @MainActor
    private static func openRegularCall() throws -> XCUIApplication {
        try XCTSkipUnless(
            UIDevice.current.userInterfaceIdiom == .pad,
            "the regular-width call is asserted on the iPad pass only"
        )
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-call", "relay", "-msgr-ui-test-camera", "granted",
        ])
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()
        let button = app.buttons["conversation-video-call"]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no conversation-video-call button")
        button.tap()
        XCTAssertTrue(element("call-back-to-chat", in: app).waitForExistence(timeout: 10), "no regular call screen")
        return app
    }

    @MainActor
    private static func assertPeerConnections(_ app: XCUIApplication, _ count: Int) {
        let probe = element("ui-test-peer-connections", in: app)
        XCTAssertTrue(probe.waitForExistence(timeout: UIWait.standard), "no peer-connection probe")
        let reads = NSPredicate(format: "label == %@", String(count))
        let expectation = XCTNSPredicateExpectation(predicate: reads, object: probe)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, "peer connections")
    }

    /// Waits on the element's own disappearance, bounded at 15 s for a loaded parallel gate.
    @MainActor
    private static func waitGone(_ element: XCUIElement, _ message: String) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 15), .completed, message)
    }

    @MainActor
    private static func wait(for element: XCUIElement, value: String) {
        let reads = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: reads, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, "never read \(value)")
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
