import Foundation
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.4-IOS: a Photo-mode hold the first clip's microphone prompt cancels is a silent cancel, never a failed
/// clip; a hold released once the clip records still opens review.
@MainActor
final class CameraModelHoldCancelTests: XCTestCase {
    private var base: URL?

    override func setUp() async throws {
        base = try makeTemporaryBase()
    }

    override func tearDown() async throws {
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// The first hold's microphone prompt takes the touch, so the press is cancelled and the shutter ends the hold
    /// while the clip is still starting. Such a hold has no meaningful clip — and on a device it is stopped before
    /// any frame arrived, so the writer has nothing to finish — so it is cancelled silently once it started: no review,
    /// no failure line, no "Recording started", and the reserved file is deleted. It never records with no finger down.
    func testAHoldEndedWhileTheMicrophonePromptIsUpCancelsTheClipSilently() async throws {
        let microphone = StubMicrophone(.notDetermined)
        let rig = try CameraRecordingRig(
            base: XCTUnwrap(base), capture: RecordingCapture(firstFrameArrives: false), microphone: microphone
        )
        await rig.model.open()
        let model = rig.model
        microphone.onPrompt {
            XCTAssertEqual(model.recordingPhase, .starting)
            // `holdEnded()` while starting is exactly this, synchronously: the stop is requested, nothing awaited.
            XCTAssertNil(model.beginStop())
        }

        await rig.model.holdBegan()
        await rig.model.recordingStopTask?.value

        XCTAssertEqual(microphone.promptCount, 1)
        XCTAssertFalse(rig.model.isRecording, "the clip kept recording after the cancelled hold")
        XCTAssertFalse(rig.model.isRecordingHeld)
        XCTAssertEqual(rig.model.recordingPhase, .idle)
        XCTAssertNil(rig.model.review, "the cancelled hold opened review")
        XCTAssertFalse(rig.model.captureFailed, "the cancelled hold showed the recording failure line")
        XCTAssertEqual(rig.capture.calls.filter { $0 == .stopRecording }.count, 1)
        XCTAssertEqual(captureFiles(in: rig.store), [], "the cancelled hold's reserved file was left behind")
        XCTAssertFalse(rig.announcements.lines.contains(CameraPresenter.recordingStarted))
        XCTAssertFalse(rig.announcements.lines.contains(CameraPresenter.recordingStopped))
    }

    /// A hold released once the clip is recording (frames exist) still stops it and opens review.
    func testAHoldReleasedWhileRecordingStillOpensReview() async throws {
        let rig = try CameraRecordingRig(base: XCTUnwrap(base), microphone: StubMicrophone(.notDetermined))
        await rig.model.open()

        await rig.model.holdBegan()
        XCTAssertEqual(rig.model.recordingPhase, .recording)
        await rig.model.holdEnded()

        XCTAssertNotNil(rig.model.review, "the released hold's clip did not open review")
        XCTAssertFalse(rig.model.captureFailed)
    }
}
