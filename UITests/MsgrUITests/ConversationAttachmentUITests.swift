import XCTest

/// MSGR-5.5-IOS, on the DEBUG-only seeded launch `-msgr-ui-test-chats conversation-attachments`: Mara's conversation
/// plus
/// an incoming view-once photo and an incoming 42-second voice message whose bytes are sealed into a throwaway
/// encrypted attachment store (the voice bytes are the fixture audio file, a 42 s AAC `.m4a` generated at launch).
/// Messaging is no-op; attachment access is the real local store. Nothing here reaches a server.
final class ConversationAttachmentUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// AC5: opened once, the view-once photo's file is deleted and its bubble reads "View-once photo · opened";
    /// tapping again shows nothing. The file's presence is read through the DEBUG-only `ui-test-view-once-file` probe
    /// (the runner cannot see the app's files).
    @MainActor
    func testAViewOncePhotoOpensOnceThenReadsOpened() {
        let app = Self.openConversation()
        let bubble = Self.element("view-once-bubble", in: app)
        XCTAssertTrue(bubble.waitForExistence(timeout: 10), "no view-once bubble")
        XCTAssertEqual(bubble.label, "View-once photo")
        let fileProbe = Self.element("ui-test-view-once-file", in: app)
        XCTAssertTrue(fileProbe.waitForExistence(timeout: 10), "no view-once file probe")
        XCTAssertEqual(fileProbe.label, "present", "the view-once file is missing before it was opened")

        bubble.tap()
        let viewer = Self.element("view-once-viewer", in: app)
        XCTAssertTrue(viewer.waitForExistence(timeout: 10), "the viewer never opened")
        app.buttons["view-once-close"].tap()
        XCTAssertTrue(viewer.waitForNonExistence(timeout: 10), "the viewer never closed")

        let opened = NSPredicate(format: "label == %@", "View-once photo · opened")
        let consumed = expectation(for: opened, evaluatedWith: bubble)
        let deleted = expectation(for: NSPredicate(format: "label == %@", "absent"), evaluatedWith: fileProbe)
        wait(for: [consumed, deleted], timeout: 10)

        bubble.tap()
        XCTAssertFalse(viewer.waitForExistence(timeout: 2), "an opened view-once photo was shown again")
    }

    /// AC6: the 42-second voice message shows "0:42 · 1x", 24 waveform bars (read as one "24 bars" element), and the
    /// chip cycles 1x → 1.5x → 2x → 1x.
    @MainActor
    func testAVoiceMessageShowsItsDurationBarsAndCyclesSpeed() {
        let app = Self.openConversation()
        let chip = app.buttons["voice-speed-chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "no voice speed chip")
        XCTAssertEqual(chip.label, "0:42 · 1x")
        Self.assertHitTarget(chip.frame.height, "speed chip height")

        // The 24 bars are one VoiceOver element ("Waveform", value "24 bars"), never 24 separate stops.
        let waveform = Self.element("voice-waveform", in: app)
        XCTAssertTrue(waveform.waitForExistence(timeout: 10), "no voice waveform")
        XCTAssertEqual(waveform.value as? String, "24 bars")
        let bars = app.descendants(matching: .any).matching(identifier: "voice-waveform-bar")
        XCTAssertEqual(bars.count, 0, "each waveform bar is its own accessibility element")
        let play = app.buttons["voice-play"]
        XCTAssertTrue(play.exists, "no play button")
        Self.assertHitTarget(play.frame.height, "play button height")
        Self.assertHitTarget(play.frame.width, "play button width")

        for expected in ["0:42 · 1.5x", "0:42 · 2x", "0:42 · 1x"] {
            chip.tap()
            let label = NSPredicate(format: "label == %@", expected)
            wait(for: [expectation(for: label, evaluatedWith: chip)], timeout: 5)
        }
    }

    // MARK: - Helpers

    /// At least the 44 pt minimum. XCUITest reports frames after a screen-space conversion, so a view laid out at
    /// exactly 44 pt can read back as 43.99999999999994; the tolerance is far below one pixel (1/3 pt), so a target
    /// that is really short still fails.
    private static func assertHitTarget(
        _ length: CGFloat,
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertGreaterThanOrEqual(length, 44 - 0.001, what, file: file, line: line)
    }

    @MainActor
    private static func openConversation() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation-attachments",
        ]
        app.launch()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()
        return app
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
