import XCTest

/// MSGR-31.8-IOS AC5 on the DEBUG scripted camera with two scripted faces: a photo with all four edits (Crop Square, a
/// stroke, the text "Hi", Blur faces) sends — the review closes to the chat list, no "Couldn't send photo" is shown and
/// the capture directory reads 0 afterwards (a successful send discards the capture; a failed flatten would keep it, so
/// this measures send success, not just the dismissal) — and the same edits then Retake show the camera with the
/// directory empty. A UI-test launch never sends to a network, so the sent bytes are pinned by
/// CameraSendBlurRoundTripTests (the decrypted stubbed-relay payload).
final class PhotoEditSendUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testAFourEditPhotoSendsAndTheTemporaryDirectoryIsEmptied() {
        let app = PhotoEditUITestSupport.review(faces: true)
        PhotoEditUITestSupport.applyFourEdits(in: app)
        CameraUITests.element("camera-send-row-0", in: app).tap()

        app.buttons["camera-send-button"].tap()

        XCTAssertTrue(
            app.buttons["chats-camera"].waitForExistence(timeout: UIWait.standard),
            "Send did not close to the chat list"
        )
        let status = CameraUITests.element("camera-media-send-status", in: app)
        if status.exists {
            XCTAssertNotEqual(status.label, "Couldn't send photo", "the four-edit photo could not be flattened")
        }
        // The probe lives on the camera sheet: Camera opens the media-source chooser first, then the sheet.
        CameraUITests.tapCamera(in: app)
        let store = CameraUITests.element("ui-test-camera-store", in: app)
        XCTAssertTrue(store.waitForExistence(timeout: UIWait.standard), "the camera store probe is missing")
        PhotoEditUITestSupport.wait(for: store, value: "0", "the sent capture was not discarded")
    }

    @MainActor
    func testTheSameEditsThenRetakeShowTheCameraWithAnEmptyTemporaryDirectory() {
        let app = PhotoEditUITestSupport.review(faces: true)
        let store = CameraUITests.element("ui-test-camera-store", in: app)
        XCTAssertTrue(store.waitForExistence(timeout: UIWait.standard), "the camera store probe is missing")
        PhotoEditUITestSupport.wait(for: store, value: "1", "the capture is not in the temporary directory")
        PhotoEditUITestSupport.applyFourEdits(in: app)
        PhotoEditUITestSupport.wait(for: store, value: "1", "an edit was written to the temporary directory")

        app.buttons["camera-review-back"].tap()

        XCTAssertTrue(
            app.buttons["camera-shutter"].waitForExistence(timeout: UIWait.standard), "the camera is not shown"
        )
        PhotoEditUITestSupport.wait(for: store, value: "0", "the temporary directory is not empty after Retake")
    }
}
