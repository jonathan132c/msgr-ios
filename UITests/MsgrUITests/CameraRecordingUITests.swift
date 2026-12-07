import XCTest

/// MSGR-31.4-IOS: video recording end to end against the DEBUG scripted capture device (`-msgr-ui-test-camera
/// fixture`; the simulator has no camera) — the production chat list, sheet, model, store, shutter gestures and screens
/// are all real. `-msgr-ui-test-camera-clock <n>` steps the recording clock to exactly `n` s and holds it there, so the
/// timer is read without racing real time.
final class CameraRecordingUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: AC1

    /// Video mode: the first tap starts recording (the shutter reads Stop recording), the second stops it and review
    /// opens with the clip.
    @MainActor
    func testTwoTapsInVideoModeRecordAndOpenReview() {
        let app = CameraUITests.openCamera(fixture: "fixture")
        let video = app.buttons["camera-mode-video"]
        XCTAssertTrue(video.waitForExistence(timeout: UIWait.standard))
        video.tap()
        XCTAssertTrue(video.isSelected, "the Video pill did not select")
        let shutter = app.buttons["camera-shutter"]
        XCTAssertEqual(shutter.label, "Start recording")

        shutter.tap()
        XCTAssertTrue(
            app.buttons["Stop recording"].waitForExistence(timeout: UIWait.standard),
            "the first tap did not start recording"
        )
        shutter.tap()

        let clip = CameraUITests.element("camera-review-video", in: app)
        XCTAssertTrue(clip.waitForExistence(timeout: UIWait.standard), "the second tap did not open review with a clip")
        // MSGR-31.14-IOS: review is the review-and-send screen, which labels the clip "Captured video".
        XCTAssertEqual(clip.label, "Captured video")
        XCTAssertFalse(CameraUITests.element("camera-review-image", in: app).exists, "review showed a photo")
    }

    // MARK: AC2

    /// At 7 s on the stepped clock the status line reads exactly 00:07 / 01:00 and the hint the recording hint.
    @MainActor
    func testAtSevenSecondsTheStatusLineAndHintReadTheRecordingState() {
        let app = CameraUITests.openCamera(fixture: "fixture", extra: ["-msgr-ui-test-camera-clock", "7"])
        let video = app.buttons["camera-mode-video"]
        XCTAssertTrue(video.waitForExistence(timeout: UIWait.standard))
        video.tap()
        let hint = app.staticTexts["camera-hint"]
        XCTAssertEqual(hint.label, "Tap to record")

        app.buttons["camera-shutter"].tap()

        let status = CameraUITests.element("camera-status", in: app)
        let timer = NSPredicate(format: "label == %@", "00:07 / 01:00")
        let reached = expectation(for: timer, evaluatedWith: status)
        wait(for: [reached], timeout: UIWait.standard)
        XCTAssertEqual(status.label, "00:07 / 01:00")
        XCTAssertEqual(hint.label, "Tap to stop. Up to 1 minute.")
        XCTAssertEqual(app.buttons["camera-shutter"].label, "Stop recording")
    }

    // MARK: AC3

    /// Photo mode: holding the shutter records for the hold, and the release opens review with the clip — not a photo.
    @MainActor
    func testHoldingTheShutterInPhotoModeRecordsAClip() {
        let app = CameraUITests.openCamera(fixture: "fixture")
        let shutter = app.buttons["camera-shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: UIWait.standard))
        XCTAssertTrue(app.buttons["camera-mode-photo"].isSelected)

        shutter.press(forDuration: 2)

        let clip = CameraUITests.element("camera-review-video", in: app)
        XCTAssertTrue(clip.waitForExistence(timeout: UIWait.standard), "the hold did not open review with a clip")
        XCTAssertFalse(CameraUITests.element("camera-review-image", in: app).exists, "the hold took a photo")
    }
}
