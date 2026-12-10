import XCTest

/// MSGR-5.5-IOS, on the DEBUG-only seeded launch `-msgr-ui-test-chats conversation-attachments`: Mara's conversation
/// plus
/// an incoming view-once photo, an incoming 42-second voice message and (MSGR-5.9-IOS) an incoming ordinary photo
/// whose bytes are sealed into a throwaway
/// encrypted attachment store (the voice bytes are the fixture audio file, a 42 s AAC `.m4a` generated at launch).
/// Messaging is no-op; attachment access is the real local store. Nothing here reaches a server.
final class ConversationAttachmentUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testAnUndecodablePhotoShowsUnavailableAndCanBeClosed() {
        let app = Self.openConversation(extraArguments: ["-msgr-ui-test-image-unavailable"])
        let thumbnail = app.buttons["attachment-photo"]
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10))
        thumbnail.tap()
        XCTAssertTrue(Self.element("image-viewer-unavailable", in: app).waitForExistence(timeout: 10))
        app.buttons["image-viewer-close"].tap()
        XCTAssertTrue(Self.element("image-viewer", in: app).waitForNonExistence(timeout: 10))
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
        // MSGR-5.9-IOS: nor does the generic image viewer reopen it.
        XCTAssertFalse(Self.element("image-viewer", in: app).exists, "a consumed view-once photo reopened")
    }

    /// MSGR-5.9-IOS AC1: tapping the ordinary photo's thumbnail opens it inside the app; double tap zooms in, a drag
    /// pans the zoomed photo, double tap resets; the 44 pt Close returns to the same message at the same position. The
    /// zoom is read from the photo element's accessibility value ("Zoom 250%, moved"), which is what VoiceOver reads.
    @MainActor
    func testAPhotoOpensInAZoomableViewerAndCloseReturnsToTheSameMessage() {
        let app = Self.openConversation()
        let thumbnail = app.buttons["attachment-photo"]
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10), "no photo thumbnail")
        XCTAssertEqual(thumbnail.label, "Photo")
        // Wait until the decrypted thumbnail replaced the 44 pt placeholder, so the frame compared below is final.
        // XCTest evaluates the predicate on the main thread.
        let loaded = NSPredicate { element, _ in
            MainActor.assumeIsolated { ((element as? XCUIElement)?.frame.height ?? 0) > 60 }
        }
        wait(for: [expectation(for: loaded, evaluatedWith: thumbnail)], timeout: 10)
        let before = thumbnail.frame

        thumbnail.tap()
        let viewer = Self.element("image-viewer", in: app)
        XCTAssertTrue(viewer.waitForExistence(timeout: 10), "the image viewer never opened")
        let photo = Self.element("image-viewer-photo", in: app)
        XCTAssertTrue(photo.waitForExistence(timeout: 10), "the photo never loaded in the viewer")
        Self.waitForValue("Zoom 100%", of: photo, self)

        photo.doubleTap()
        Self.waitForValue("Zoom 250%", of: photo, self)
        photo.swipeLeft()
        Self.waitForValue("Zoom 250%, moved", of: photo, self)
        photo.doubleTap()
        Self.waitForValue("Zoom 100%", of: photo, self)

        let close = app.buttons["image-viewer-close"]
        XCTAssertTrue(close.exists, "no Close button")
        XCTAssertEqual(close.label, "Close")
        Self.assertHitTarget(close.frame.height, "close button height")
        Self.assertHitTarget(close.frame.width, "close button width")
        close.tap()
        XCTAssertTrue(viewer.waitForNonExistence(timeout: 10), "the image viewer never closed")

        XCTAssertTrue(thumbnail.isHittable, "the tapped photo is no longer on screen")
        XCTAssertEqual(thumbnail.frame.minY, before.minY, accuracy: 1, "closing the viewer scrolled the list")
        XCTAssertEqual(thumbnail.frame.height, before.height, accuracy: 1)
    }

    /// MSGR-5.9-IOS AC3, the production lock path: with the photo open, the app goes to the background and comes back
    /// past the grace period (`-msgr-ui-test-app-lock relock`), so the REAL app lock replaces the tabs. The viewer and
    /// its photo are gone behind the lock. Unlock may restore the navigation path without restoring the viewer.
    @MainActor
    func testTheAppLockRemovesAnOpenPhoto() {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation-attachments",
            "-msgr-ui-test-app-lock", "relock",
        ])
        let unlock = app.buttons["app-lock-unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 10), "the launch lock screen never appeared")
        unlock.tap()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared after Unlock")
        row.tap()
        let thumbnail = app.buttons["attachment-photo"]
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10), "no photo thumbnail")
        thumbnail.tap()
        let viewer = Self.element("image-viewer", in: app)
        let photo = Self.element("image-viewer-photo", in: app)
        XCTAssertTrue(photo.waitForExistence(timeout: 10), "the photo never loaded in the viewer")

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10), "the app never went to the background")
        app.activate()

        XCTAssertTrue(unlock.waitForExistence(timeout: 10), "returning past the grace period did not lock")
        XCTAssertFalse(viewer.exists, "the image viewer is visible behind the app lock")
        XCTAssertFalse(photo.exists, "the photo is visible behind the app lock")

        unlock.tap()
        XCTAssertTrue(unlock.waitForNonExistence(timeout: 10), "Unlock did not dismiss the lock screen")
        let back = app.buttons["conversation-back"]
        let revealedChats = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            row.isHittable || back.isHittable
        }, object: nil)
        wait(for: [revealedChats], timeout: UIWait.standard)
        XCTAssertFalse(viewer.exists, "the image viewer came back after Unlock")
        if back.isHittable {
            back.tap()
        }
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row is gone after Unlock")
        row.tap()
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10), "the reopened conversation shows no thumbnail")
        XCTAssertFalse(viewer.exists, "reopening the conversation reopened the locked-away photo")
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
            wait(for: [expectation(for: label, evaluatedWith: chip)], timeout: UIWait.standard)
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
    private static func waitForValue(
        _ value: String,
        of element: XCUIElement,
        _ test: XCTestCase,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let matches = NSPredicate(format: "value == %@", value)
        let result = XCTWaiter.wait(
            for: [test.expectation(for: matches, evaluatedWith: element)],
            timeout: UIWait.standard
        )
        XCTAssertEqual(result, .completed, "expected \(value), read \(element.value ?? "nil")", file: file, line: line)
    }

    @MainActor
    private static func openConversation(extraArguments: [String] = []) -> XCUIApplication {
        let app = MsgrLaunch.app(arguments: extraArguments + [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation-attachments",
        ])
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
