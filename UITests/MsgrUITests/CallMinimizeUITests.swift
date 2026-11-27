import XCTest

/// MSGR-8.6-IOS: Minimize call, the green active-call banner and the way back, on a simulator, over the DEBUG-only call
/// fixture (`-msgr-ui-test-call relay`: the REAL coordinator, presentation and call-history recorder over scripted
/// signaling and a scripted peer connection). Every call is launched from its PRODUCTION conversation action (Voice
/// call / Video call in Mara Okafor's chat). Minimize returns to the chat under a measured banner on every surface
/// (the conversation, Chats, Calls); the banner's tap returns to the SAME session — the relayed line at once, the
/// duration not restarted, mute and camera as they were; ending — locally after returning, or by the PEER's hangup
/// while minimized (`ui-test-remote-hangup`: the coordinator's receive entry) — clears the banner everywhere and puts
/// exactly ONE completed row for the call on the Calls tab. The fixture's peer-connection count
/// (`ui-test-peer-connections`, the coordinator's media factory) reads 1 throughout. CallMinimizeTests pins the same
/// flows under `swift test` over the production receive path; CallStyleTests pins the banner's green (XCUITest cannot
/// read a color).
final class CallMinimizeUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: AC1 / AC2 — voice

    @MainActor
    func testVoiceCallMinimizesToTheBannerReturnsToTheSameSessionAndEndsLocally() {
        let app = Self.openCall(video: false)
        let mute = app.buttons["call-mute"]
        mute.tap()
        Self.wait(for: mute, value: "Microphone off")
        let before = Self.elapsedSeconds(app)

        Self.minimize(app)
        Self.assertBannerOnEverySurface(app)

        Self.restore(app)
        Self.wait(for: Self.element("call-status", in: app), label: "Encrypted · relayed")
        XCTAssertEqual(app.buttons["call-mute"].value as? String, "Microphone off", "returning lost the mute")
        XCTAssertGreaterThanOrEqual(Self.elapsedSeconds(app), before, "returning restarted the call")
        Self.assertPeerConnections(app, 1)

        app.buttons["call-end"].tap()
        Self.waitGone(Self.element("call-peer-name", in: app), "End did not close the call screen")
        Self.assertBannerGoneOnEverySurface(app)
        Self.assertOneCompletedRow(app, kind: "voice")
        Self.assertPeerConnections(app, 1)
    }

    // MARK: AC2 — video keeps its track

    @MainActor
    func testVideoCallMinimizesAndReturnsWithItsCameraStillOn() {
        let app = Self.openCall(video: true)
        let camera = app.buttons["call-camera"]
        Self.wait(for: camera, value: "Camera on")
        let before = Self.elapsedSeconds(app)

        Self.minimize(app)
        Self.assertBanner(app)
        Self.restore(app)

        // No re-tap: a preserved track still reads on; a rebuilt session would start from Camera off.
        Self.wait(for: Self.element("call-status", in: app), label: "Encrypted · relayed")
        XCTAssertEqual(app.buttons["call-camera"].value as? String, "Camera on", "returning lost the video track")
        XCTAssertTrue(Self.element("call-self-tile", in: app).exists, "no self-view after returning")
        XCTAssertGreaterThanOrEqual(Self.elapsedSeconds(app), before, "returning restarted the call")
        Self.assertPeerConnections(app, 1)

        app.buttons["call-end"].tap()
        Self.waitGone(Self.element("call-peer-name", in: app), "End did not close the call screen")
        Self.assertBannerGoneOnEverySurface(app)
        Self.assertOneCompletedRow(app, kind: "video")
    }

    // MARK: AC2 / AC3 — the peer hangs up while minimized

    @MainActor
    func testThePeersHangupWhileAVoiceCallIsMinimizedClearsTheBannerEverywhere() {
        assertRemoteHangupWhileMinimized(video: false)
    }

    @MainActor
    func testThePeersHangupWhileAVideoCallIsMinimizedClearsTheBannerEverywhere() {
        assertRemoteHangupWhileMinimized(video: true)
    }

    @MainActor
    private func assertRemoteHangupWhileMinimized(video: Bool) {
        let app = Self.openCall(video: video)
        Self.minimize(app)
        Self.assertBanner(app)
        // Move to the Calls tab with the banner still up, then let the peer hang up there.
        Self.element("conversation-back", in: app).tap()
        app.tabBars.buttons["tab-calls"].tap()
        Self.assertBanner(app)

        let hangup = app.buttons["ui-test-remote-hangup"]
        XCTAssertTrue(hangup.waitForExistence(timeout: UIWait.standard), "no scripted remote hangup")
        hangup.tap()
        Self.waitGone(Self.element("active-call-banner", in: app), "the peer's hangup left the banner up")
        XCTAssertFalse(Self.element("call-peer-name", in: app).exists, "the peer's hangup re-presented the call")

        Self.assertBannerGoneOnEverySurface(app)
        Self.assertOneCompletedRow(app, kind: video ? "video" : "voice")
        Self.assertPeerConnections(app, 1)
    }

    // MARK: Block screenshots covers the banner

    /// The banner names the peer and shows the call's state above the tabs, outside every sensitive screen, so it
    /// carries its own protection. Block screenshots defaults on (MSGR-4.8-IOS): once the banner is up and measured, a
    /// screenshot is black over its call glyph, its middle and its trailing state — none of which is drawn black.
    /// MSGR-25.4-IOS: the app follows the system appearance, and a capture shows the window's backdrop where the secure
    /// container is (white in light, black in dark), so the system appearance is pinned dark — the one where the
    /// banner's lime fill and its ink both differ from that backdrop, so an unprotected banner cannot pass.
    @MainActor
    func testTheMinimizedCallsBannerIsBlackInAScreenshot() throws {
        let device = XCUIDevice.shared
        let original = device.appearance
        defer { device.appearance = original }
        device.appearance = .dark
        let app = Self.openCall(video: false)
        Self.minimize(app)
        Self.assertBanner(app)
        let frame = Self.element("active-call-banner", in: app).frame

        let screenshot = try XCTUnwrap(
            CallScreenshot(XCUIScreen.main.screenshot().image),
            "screenshot not decodable"
        )
        let probes = [
            ("call glyph", CGPoint(x: frame.minX + 24, y: frame.midY)),
            ("middle", CGPoint(x: frame.midX, y: frame.midY)),
            ("state", CGPoint(x: frame.maxX - 30, y: frame.midY)),
        ]
        for (what, point) in probes {
            let rgb = try XCTUnwrap(screenshot.pixel(at: point), "\(what): no pixel at \(point)")
            XCTAssertTrue(
                rgb.allSatisfy { $0 <= 4 },
                "the banner's \(what) is visible in a screenshot (\(rgb)): the banner is not protected"
            )
        }
    }

    // MARK: - Steps

    /// Launches over the call fixture and places the call from the conversation's production action.
    @MainActor
    private static func openCall(video: Bool) -> XCUIApplication {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-call", "relay", "-msgr-ui-test-camera", "granted",
        ])
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()
        let identifier = video ? "conversation-video-call" : "conversation-voice-call"
        let button = app.buttons[identifier]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no \(identifier) button")
        button.tap()
        XCTAssertTrue(element("call-peer-name", in: app).waitForExistence(timeout: 10), "the call screen never opened")
        XCTAssertEqual(element("call-peer-name", in: app).label, "Mara Okafor")
        wait(for: element("call-status", in: app), label: "Encrypted · relayed")
        assertPeerConnections(app, 1)
        return app
    }

    /// Minimize call: the call screen goes, the conversation is back and usable under the banner.
    @MainActor
    private static func minimize(_ app: XCUIApplication) {
        let minimize = app.buttons["call-minimize"]
        XCTAssertTrue(minimize.waitForExistence(timeout: UIWait.standard), "no Minimize call on the call screen")
        XCTAssertEqual(minimize.label, "Minimize call")
        XCTAssertGreaterThanOrEqual(minimize.frame.height, 44)
        XCTAssertGreaterThanOrEqual(minimize.frame.width, 44)
        minimize.tap()
        waitGone(element("call-peer-name", in: app), "Minimize did not close the call screen")
        let title = element("conversation-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard), "Minimize did not return to the chat")
        XCTAssertTrue(title.isHittable, "the chat under the banner is not usable")
    }

    /// The banner's tap: the call screen is back.
    @MainActor
    private static func restore(_ app: XCUIApplication) {
        let banner = element("active-call-banner", in: app)
        XCTAssertTrue(banner.waitForExistence(timeout: UIWait.standard), "no banner to return with")
        banner.tap()
        XCTAssertTrue(
            element("call-peer-name", in: app).waitForExistence(timeout: UIWait.standard),
            "the banner did not return"
        )
        waitGone(banner, "the banner stayed up over the returned call")
    }

    /// The banner is up — measured, not just present: at least 44 pt tall, full width, in the top band of the
    /// screen — and names the trusted peer.
    @MainActor
    private static func assertBanner(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let banner = element("active-call-banner", in: app)
        XCTAssertTrue(
            banner.waitForExistence(timeout: UIWait.standard),
            "no active-call banner",
            file: file,
            line: line
        )
        let frame = banner.frame
        let screen = app.windows.firstMatch.frame
        // Rounded to the pixel grid: the measured frame of a 44 pt bar reads 43.99999999999997.
        XCTAssertGreaterThanOrEqual(frame.height.rounded(), 44, "the banner is under 44 pt", file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.width, screen.width * 0.9, "the banner is not a bar", file: file, line: line)
        XCTAssertLessThan(frame.minY, screen.height * 0.2, "the banner is not at the top", file: file, line: line)
        XCTAssertTrue(banner.isHittable, "the banner cannot be tapped", file: file, line: line)
        XCTAssertTrue(banner.label.contains("Mara Okafor"), "banner label: \(banner.label)", file: file, line: line)
        // MSGR-11.46-IOS: VoiceOver hears that this is a call, not just a name.
        XCTAssertTrue(
            banner.label.contains("Active call"),
            "the banner's label never says it is a call: \(banner.label)",
            file: file,
            line: line
        )
    }

    /// From the open conversation: the banner there, on Chats and on Calls; then back into the conversation.
    @MainActor
    private static func assertBannerOnEverySurface(_ app: XCUIApplication) {
        assertBanner(app)
        element("conversation-back", in: app).tap()
        XCTAssertTrue(app.buttons["chat-row-mara-okafor"].waitForExistence(timeout: UIWait.standard))
        assertBanner(app)
        app.tabBars.buttons["tab-calls"].tap()
        XCTAssertTrue(
            app.staticTexts["title-calls"].waitForExistence(timeout: UIWait.standard),
            "the Calls tab never opened"
        )
        assertBanner(app)
        app.tabBars.buttons["tab-chats"].tap()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard))
        row.tap()
        XCTAssertTrue(element("conversation-title", in: app).waitForExistence(timeout: UIWait.standard))
        assertBanner(app)
    }

    /// After the call ended: no banner where it was (whatever surface is showing), on Chats or on Calls.
    @MainActor
    private static func assertBannerGoneOnEverySurface(_ app: XCUIApplication) {
        let banner = element("active-call-banner", in: app)
        waitGone(banner, "the banner outlived its call")
        let back = element("conversation-back", in: app)
        if back.exists {
            back.tap()
        }
        app.tabBars.buttons["tab-chats"].tap()
        XCTAssertTrue(app.buttons["chat-row-mara-okafor"].waitForExistence(timeout: UIWait.standard))
        XCTAssertFalse(banner.exists, "the banner is still on Chats")
        app.tabBars.buttons["tab-calls"].tap()
        XCTAssertTrue(
            app.staticTexts["title-calls"].waitForExistence(timeout: UIWait.standard),
            "the Calls tab never opened"
        )
        XCTAssertFalse(banner.exists, "the banner is still on Calls")
    }

    /// The Calls tab (already open) holds exactly ONE row for Mara, and it is the completed outgoing call — a duration
    /// after the kind, never Missed / No answer / a second row.
    @MainActor
    private static func assertOneCompletedRow(_ app: XCUIApplication, kind: String) {
        let completed = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'call-row-' AND label MATCHES %@",
            "Mara Okafor, Outgoing \(kind) call · [0-9]+:[0-9]{2}, .*"
        ))
        XCTAssertTrue(completed.firstMatch.waitForExistence(timeout: 10), "no completed \(kind) call on the Calls tab")
        let rows = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'call-row-' AND label BEGINSWITH %@",
            "Mara Okafor"
        ))
        XCTAssertEqual(rows.count, 1, "not exactly one Calls-tab row for the call")
        XCTAssertEqual(completed.count, 1)
    }

    /// The fixture's count of peer connections built by the coordinator's media factory.
    @MainActor
    private static func assertPeerConnections(_ app: XCUIApplication, _ count: Int) {
        let probe = element("ui-test-peer-connections", in: app)
        XCTAssertTrue(probe.waitForExistence(timeout: UIWait.standard), "no peer-connection probe")
        wait(for: probe, label: String(count))
    }

    /// The connected call's duration in seconds, from the call screen's state line ("0:07", "1:02:05").
    @MainActor
    private static func elapsedSeconds(_ app: XCUIApplication) -> Int {
        let state = element("call-state", in: app)
        let predicate = NSPredicate(format: "label CONTAINS ':'")
        let connected = XCTNSPredicateExpectation(predicate: predicate, object: state)
        XCTAssertEqual(
            XCTWaiter.wait(for: [connected], timeout: UIWait.standard),
            .completed,
            "the call never showed a duration"
        )
        return state.label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
    }

    // MARK: - Waits

    /// Waits on the element's own disappearance. Bounded at 15 s, not 5: the gate runs three simulator clones
    /// in parallel, and on a loaded host the full-screen cover's dismissal took longer than 5 s.
    /// `testVideoCallMinimizesAndReturnsWithItsCameraStillOn` failed "Minimize did not close the call screen" on
    /// Clone 3 and then passed on its own with the same build.
    @MainActor
    private static func waitGone(_ element: XCUIElement, _ message: String) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 15), .completed, message)
    }

    @MainActor
    private static func wait(for element: XCUIElement, label: String) {
        let predicate = NSPredicate(format: "label == %@", label)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, "never read \(label)")
    }

    @MainActor
    private static func wait(for element: XCUIElement, value: String) {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, "never read \(value)")
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
