import Foundation
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.14-IOS AC2 through the production close path: Send hands the capture to the send
/// (`CameraModel.handOffReview`) and closes the sheet, whose disappearance runs `CameraModel.close()` while the upload
/// is still in flight. That close must not delete the file the send reads, nor the file a failed upload keeps.
@MainActor
final class CameraSendCloseTests: XCTestCase {
    private var base: URL?

    override func setUp() async throws {
        base = try makeTemporaryBase()
    }

    override func tearDown() async throws {
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    private struct Rig {
        let camera: CameraModel
        let send: CameraSendModel
        let store: CameraCaptureStore
        let capture: CameraCapture
    }

    /// A camera with a capture under review and its send model wired as `CameraSendReviewHost` wires it; the send waits
    /// on `gate`, then succeeds or throws.
    private func rig(gate: ManualSleeper, failing: Bool) async throws -> Rig {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let camera = CameraModel(
            capture: RecordingCapture(), authorization: StubAuthorization(.authorized), settings: nil, store: store
        )
        await camera.open()
        await camera.shutterTapped()
        let capture = try XCTUnwrap(camera.review, "the shutter opened no review")
        let recipients = [CameraSendRecipient(id: "c-mara", title: "Mara Okafor")]
        let send = CameraSendModel(
            capture: capture,
            seams: CameraSendSeams(
                recipients: { recipients },
                send: { _ in
                    await gate.sleep(.zero)
                    if failing {
                        throw CameraCaptureError.unavailable
                    }
                    return CameraSendResult()
                }
            ),
            store: store,
            onBack: { camera.backFromReview() },
            onClose: {},
            onSend: { camera.handOffReview() }
        )
        await send.start()
        send.toggle(recipients[0])
        return Rig(camera: camera, send: send, store: store, capture: capture)
    }

    func testAFailedUploadKeepsTheCaptureFileAfterTheSheetCloses() async throws {
        let gate = ManualSleeper()
        let rig = try await rig(gate: gate, failing: true)

        rig.send.send()
        await waitUntilSending(gate)
        await rig.camera.close()
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: rig.capture.fileURL.path),
            "closing the sheet deleted the capture while its upload was in flight"
        )
        gate.elapse()
        await rig.send.sendTask?.value

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: rig.capture.fileURL.path),
            "the capture file is gone although its upload failed"
        )
    }

    func testASuccessfulSendDeletesTheCaptureFileAfterTheSheetCloses() async throws {
        let gate = ManualSleeper()
        let rig = try await rig(gate: gate, failing: false)

        rig.send.send()
        await waitUntilSending(gate)
        await rig.camera.close()
        gate.elapse()
        await rig.send.sendTask?.value

        XCTAssertEqual(captureFiles(in: rig.store), [], "the capture outlived its finished send")
    }

    func testClosingWithoutSendingStillDiscardsTheCapture() async throws {
        let rig = try await rig(gate: ManualSleeper(), failing: false)

        await rig.camera.close()

        XCTAssertEqual(captureFiles(in: rig.store), [], "a close without Send kept the capture")
    }

    /// Returns once the send is waiting on its gate (bounded).
    private func waitUntilSending(_ gate: ManualSleeper) async {
        let arrived = expectation(description: "the send is in flight")
        Task {
            await gate.untilSleeping()
            arrived.fulfill()
        }
        await fulfillment(of: [arrived], timeout: 5)
    }
}
