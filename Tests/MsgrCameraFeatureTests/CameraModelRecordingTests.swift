import Foundation
@testable import MsgrCameraFeature
import MsgrDesign
import XCTest

/// MSGR-31.4-IOS: the recording controller over a recording capture device, a scripted microphone and an injected
/// recording clock — Video mode's two taps, the one-minute limit, Photo mode's hold, the denied microphone, the kept
/// segment on an interruption and one file across a flip.
@MainActor
final class CameraModelRecordingTests: XCTestCase {
    private var base: URL?

    override func setUp() async throws {
        base = try makeTemporaryBase()
    }

    override func tearDown() async throws {
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    private func rig(
        capture: RecordingCapture = RecordingCapture(),
        microphone: StubMicrophone = StubMicrophone(.authorized),
        flash: CameraFlash = .auto
    ) throws -> CameraRecordingRig {
        try CameraRecordingRig(base: XCTUnwrap(base), capture: capture, microphone: microphone, flash: flash)
    }

    // MARK: AC1

    /// Video mode: the first tap starts a clip, the second stops it, and review opens with the clip's file in the
    /// protected store — the stop came from the tap (the clock never reached the limit).
    func testTwoTapsInVideoModeRecordAndOpenReviewWithTheClip() async throws {
        let rig = try rig()
        await rig.openAndRecord()
        XCTAssertTrue(rig.model.isRecording, "the first tap did not start recording")
        XCTAssertNil(rig.model.review)

        await rig.advance(seconds: 3, test: self)
        await rig.model.shutterTapped()

        XCTAssertFalse(rig.model.isRecording)
        let review = try XCTUnwrap(rig.model.review, "the second tap did not open review")
        XCTAssertEqual(review.kind, .video(seconds: 3))
        XCTAssertEqual(rig.capture.calls.filter { $0 == .stopRecording }.count, 1)
        XCTAssertEqual(captureFiles(in: rig.store), [review.fileURL.lastPathComponent], "the clip is not in the store")
        XCTAssertEqual(
            review.fileURL.deletingLastPathComponent().standardizedFileURL, rig.store.directory.standardizedFileURL
        )
        XCTAssertLessThan(rig.clock.durations.count, CameraRecording.limitSeconds, "the clock ran to the limit")
    }

    /// With the clock advanced to 60 s the clip stops by itself — no second tap — and review opens.
    func testTheClockStopsTheClipByItselfAtOneMinute() async throws {
        let rig = try rig()
        await rig.openAndRecord()
        await rig.advance(seconds: CameraRecording.limitSeconds - 1, test: self)
        XCTAssertTrue(rig.model.isRecording, "the clip stopped before the limit")
        XCTAssertEqual(rig.model.recordingElapsed, 59)
        let ticker = try XCTUnwrap(rig.model.recordingTask)

        rig.clock.elapse()
        await ticker.value
        await rig.model.recordingStopTask?.value

        XCTAssertFalse(rig.model.isRecording)
        XCTAssertEqual(rig.model.review?.kind, .video(seconds: 60), "the limit did not open review")
        XCTAssertEqual(rig.capture.calls.filter { $0 == .stopRecording }.count, 1)
        XCTAssertTrue(rig.clock.durations.allSatisfy { $0 == CameraRecording.tick })
        XCTAssertEqual(rig.clock.durations.count, CameraRecording.limitSeconds)
    }

    /// A refused stop (no finished file) opens nothing, shows the clip's own failure line and deletes the partly
    /// written file at once.
    func testAFailedClipOpensNothingAndSaysSo() async throws {
        let rig = try rig(capture: RecordingCapture(recordingFails: true))
        await rig.openAndRecord()
        XCTAssertEqual(captureFiles(in: rig.store).count, 1, "the writer wrote nothing to the reserved file")

        await rig.model.shutterTapped()

        XCTAssertNil(rig.model.review)
        XCTAssertTrue(rig.model.captureFailed)
        XCTAssertEqual(captureFiles(in: rig.store), [], "the failed clip's partial file was left behind")
        XCTAssertEqual(
            CameraPresenter.status(captureFailed: true, video: rig.model.failureWasRecording),
            "Couldn't record the video. Try again."
        )
    }

    // MARK: AC2

    /// At 7 s on the clock the status line's timer reads 00:07 / 01:00 and the hint reads the recording hint.
    func testAtSevenSecondsTheTimerAndHintReadTheRecordingState() async throws {
        let rig = try rig()
        await rig.openAndRecord()
        XCTAssertEqual(
            CameraPresenter.hint(mode: rig.model.mode, recording: rig.model.isRecording), "Tap to stop. Up to 1 minute."
        )

        await rig.advance(seconds: 7, test: self)

        XCTAssertEqual(rig.model.recordingElapsed, 7)
        XCTAssertEqual(CameraPresenter.timerText(elapsed: rig.model.recordingElapsed), "00:07 / 01:00")
        XCTAssertEqual(
            CameraPresenter.shutterLabel(mode: rig.model.mode, recording: rig.model.isRecording), "Stop recording"
        )
    }

    // MARK: AC3

    /// Photo mode: a hold records for as long as it is held, and its release opens review with the clip.
    func testAHoldInPhotoModeRecordsForTheHold() async throws {
        let rig = try rig()
        await rig.model.open()
        XCTAssertEqual(rig.model.mode, .photo)

        await rig.model.holdBegan()
        XCTAssertTrue(rig.model.isRecording, "a hold did not record")
        XCTAssertEqual(
            CameraPresenter.hint(
                mode: rig.model.mode, recording: rig.model.isRecording, held: rig.model.isRecordingHeld
            ),
            "Release to stop. Up to 1 minute.",
            "the held clip's hint named a tap"
        )
        await rig.advance(seconds: 2, test: self)
        await rig.model.holdEnded()
        XCTAssertFalse(rig.model.isRecordingHeld)

        XCTAssertEqual(rig.model.review?.kind, .video(seconds: 2), "the release did not open the held clip")
        XCTAssertFalse(rig.capture.calls.contains(.capture(.auto)), "the hold also took a photo")
    }

    /// A drag up while holding zooms in (the pills' zoom moves), and the clip keeps recording.
    func testDraggingUpWhileHoldingZoomsIn() async throws {
        let rig = try rig()
        await rig.model.open()
        await rig.model.holdBegan()

        rig.model.pinchChanged(scale: CameraStyle.holdZoomScale(dragUp: MsgrMetric.cameraHoldZoomDistance))
        await rig.model.zoomTask?.value

        XCTAssertEqual(rig.model.zoomFactor, 2, accuracy: 0.0001)
        XCTAssertTrue(rig.capture.callsWhileRecording.contains(.zoom(2)))
        XCTAssertTrue(rig.model.isRecording)
        XCTAssertEqual(CameraStyle.holdZoomScale(dragUp: -40), 1, "dragging down zoomed out")
    }

    /// The first hold's microphone prompt takes the touch, so the press is cancelled and the shutter ends the hold
    /// while the clip is still starting: the clip stops as soon as it started and opens review — it never records
    /// with no finger down.
    func testAHoldEndedWhileTheMicrophonePromptIsUpStopsTheClipOnceItStarts() async throws {
        let microphone = StubMicrophone(.notDetermined)
        let rig = try rig(microphone: microphone)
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
        XCTAssertNotNil(rig.model.review, "the cancelled hold's clip did not open review")
        XCTAssertEqual(rig.capture.calls.filter { $0 == .stopRecording }.count, 1)
    }

    /// In Video mode a hold is not a recording of its own (Video records from a tap).
    func testAHoldInVideoModeStartsNothing() async throws {
        let rig = try rig()
        await rig.model.open()
        rig.model.selectMode(.video)
        await rig.model.holdBegan()
        XCTAssertFalse(rig.model.isRecording)
    }

    // MARK: AC4

    /// Microphone denied: the clip starts with NO audio track asked for, the status line says so, and no prompt shows.
    func testADeniedMicrophoneRecordsWithoutSound() async throws {
        let microphone = StubMicrophone(.denied)
        let rig = try rig(microphone: microphone)
        await rig.openAndRecord()

        XCTAssertEqual(rig.capture.calls.last, .startRecording(settings: .standard, torch: false, audio: false))
        XCTAssertTrue(rig.model.recordsWithoutSound)
        XCTAssertEqual(CameraPresenter.withoutSound, "Recording without sound")
        XCTAssertEqual(microphone.promptCount, 0)
    }

    /// Granted: the clip records sound and the status line shows only the timer.
    func testAGrantedMicrophoneRecordsSound() async throws {
        let rig = try rig()
        await rig.openAndRecord()
        XCTAssertEqual(rig.capture.calls.last, .startRecording(settings: .standard, torch: false, audio: true))
        XCTAssertFalse(rig.model.recordsWithoutSound)
    }

    /// The first clip's microphone prompt makes the app resign active; that is not an interruption of a clip that has
    /// not started yet, so the clip records once the prompt is answered.
    func testTheFirstClipsMicrophonePromptDoesNotStopIt() async throws {
        let microphone = StubMicrophone(.notDetermined)
        let rig = try rig(microphone: microphone)
        let notifications = rig.notifications
        microphone.onPrompt {
            notifications.post(name: CameraRecordingRig.interruption, object: nil)
        }
        await rig.openAndRecord()

        XCTAssertEqual(microphone.promptCount, 1)
        XCTAssertTrue(rig.model.isRecording, "the microphone prompt stopped the first clip")
        XCTAssertFalse(rig.capture.calls.contains(.stopRecording))
    }

    /// The microphone is asked only on the first clip: a refusal is never asked again, and both clips are silent.
    func testTheMicrophoneIsAskedOnlyOnTheFirstClip() async throws {
        let microphone = StubMicrophone(.notDetermined, grants: false)
        let rig = try rig(microphone: microphone)
        await rig.model.open()
        XCTAssertEqual(microphone.promptCount, 0, "opening the camera asked for the microphone")
        rig.model.selectMode(.video)

        await rig.model.shutterTapped()
        await rig.model.shutterTapped()
        rig.model.backFromReview()
        await rig.model.shutterTapped()

        XCTAssertEqual(microphone.promptCount, 1)
        let starts = rig.capture.calls.filter {
            if case .startRecording = $0 {
                return true
            }
            return false
        }
        let silent = RecordingCapture.Call.startRecording(settings: .standard, torch: false, audio: false)
        XCTAssertEqual(starts, [silent, silent])
    }

    // MARK: AC5

    /// The app resigning active (the interruption notification) stops the clip and KEEPS it: review opens with it.
    func testAnInterruptionStopsTheClipAndKeepsIt() async throws {
        let rig = try rig()
        await rig.openAndRecord()
        await rig.advance(seconds: 4, test: self)

        rig.notifications.post(name: CameraRecordingRig.interruption, object: nil)
        let stop = try XCTUnwrap(rig.model.recordingStopTask, "the interruption did not stop the clip")
        await stop.value

        XCTAssertFalse(rig.model.isRecording)
        let review = try XCTUnwrap(rig.model.review, "the interrupted segment was discarded")
        XCTAssertEqual(review.kind, .video(seconds: 4))
        XCTAssertTrue(FileManager.default.fileExists(atPath: review.fileURL.path))
    }

    /// Flipping mid-clip only reconfigures the session — no stop, no second start — and the clip ends as ONE file.
    func testAFlipMidClipKeepsOneContinuousFile() async throws {
        let rig = try rig()
        await rig.openAndRecord()

        await rig.model.flip()
        XCTAssertTrue(rig.model.isRecording, "the flip stopped the clip")
        await rig.model.shutterTapped()

        XCTAssertEqual(
            rig.capture.callsWhileRecording,
            [.configure(CameraConfiguration(position: .front, zoomFactor: 1, mode: .video))]
        )
        XCTAssertEqual(rig.capture.clipFiles.count, 1, "the flip split the clip")
        XCTAssertEqual(captureFiles(in: rig.store).count, 1)
        XCTAssertNotNil(rig.model.review)
    }

    /// Switching Photo / Video mid-clip never discards it: it keeps recording, and the shutter still stops it.
    func testSwitchingModesNeverDiscardsTheClip() async throws {
        let rig = try rig()
        await rig.openAndRecord()

        rig.model.selectMode(.photo)
        XCTAssertTrue(rig.model.isRecording, "switching modes stopped the clip")
        await rig.model.shutterTapped()

        XCTAssertEqual(rig.model.review?.kind, .video(seconds: 0))
        XCTAssertFalse(rig.capture.calls.contains(.capture(.auto)), "the stop tap took a photo")
    }

    /// Closing the sheet mid-clip finishes the clip and deletes it with every other capture.
    func testClosingMidClipDiscardsIt() async throws {
        let rig = try rig()
        await rig.openAndRecord()

        await rig.model.close()

        XCTAssertNil(rig.model.review)
        XCTAssertFalse(rig.model.isRecording)
        XCTAssertEqual(captureFiles(in: rig.store), [])
    }

    // MARK: Torch

    /// Flash On asks the device for the torch while recording; Auto does not.
    func testFlashOnLightsTheTorchWhileRecording() async throws {
        let rig = try rig(flash: .on)
        await rig.openAndRecord()
        XCTAssertEqual(rig.capture.calls.last, .startRecording(settings: .standard, torch: true, audio: true))
        XCTAssertTrue(CameraFlashPolicy.recordingTorch(.on))
        XCTAssertFalse(CameraFlashPolicy.recordingTorch(.auto))
        XCTAssertFalse(CameraFlashPolicy.recordingTorch(.off))
    }

    /// Flash cycled mid-clip reaches the torch at once: Auto → On lights it, On → Off darkens it, Off → Auto keeps it
    /// dark — the control and the torch never disagree.
    func testCyclingFlashMidClipUpdatesTheTorch() async throws {
        let cases: [(start: CameraFlash, torch: Bool)] = [(.auto, true), (.on, false), (.off, false)]
        for (start, torch) in cases {
            let rig = try rig(flash: start)
            await rig.openAndRecord()

            rig.model.cycleFlash()
            await rig.model.recordingTorchTask?.value

            XCTAssertEqual(rig.model.flash, start.next)
            XCTAssertEqual(rig.capture.callsWhileRecording, [.recordingTorch(torch)], "from \(start)")
            await rig.model.shutterTapped()
        }
    }

    /// Cycling Flash with nothing recording touches no torch: Photo flash is applied per capture.
    func testCyclingFlashWithNothingRecordingSendsNoTorch() async throws {
        let rig = try rig()
        await rig.model.open()

        rig.model.cycleFlash()
        await rig.model.recordingTorchTask?.value

        XCTAssertNil(rig.model.recordingTorchTask)
        XCTAssertFalse(rig.capture.calls.contains(.recordingTorch(true)))
        XCTAssertFalse(rig.capture.calls.contains(.recordingTorch(false)))
    }
}
