import Foundation
@testable import MsgrCameraFeature
import Observation
import XCTest

/// MSGR-31.12-IOS: QR codes decoded by the camera's frame source become ONE chip within 1 s of the frame, are
/// classified once, are cleared by Flip / review / close, never arrive after an explicit close, and never touch the
/// shutter. MSGR-11.218-IOS: a chip no frame decodes for `qrChipLinger` goes (injected clock).
@MainActor
final class CameraModelQRTests: XCTestCase {
    private static let link = "msgr://link?address=abc&key=def"
    private static let linkChip = CameraQRChip(kind: .deviceLink, label: "Link this desktop", code: link)

    private var base: URL?

    override func setUp() async throws {
        base = try makeTemporaryBase()
    }

    override func tearDown() async throws {
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    private func model(
        capture: RecordingCapture,
        classifier: (any CameraQRClassifying)? = StubQRClassifier([link: linkChip]),
        permission: CameraPermission = .authorized,
        sleeper: ManualSleeper = ManualSleeper()
    ) throws -> CameraModel {
        try CameraModel(
            capture: capture,
            authorization: StubAuthorization(permission, grants: false),
            settings: nil,
            store: CameraCaptureStore(base: XCTUnwrap(base)),
            qrClassifier: classifier,
            sleep: sleeper.sleep
        )
    }

    /// Runs `trigger` and waits — bounded by `timeout` — for the model's chip to change (its own observation signal).
    private func untilChipChanges(
        _ model: CameraModel,
        timeout: TimeInterval = 1,
        _ trigger: () -> Void
    ) async {
        let changed = expectation(description: "the QR chip changed")
        withObservationTracking {
            _ = model.qrChip
        } onChange: {
            changed.fulfill()
        }
        trigger()
        await fulfillment(of: [changed], timeout: timeout)
    }

    // MARK: Arrival (AC1, unit twin)

    /// A frame carrying a desktop link code shows "Link this desktop" within 1 s of the frame.
    func testAMsgrCodeShowsItsChipWithinOneSecondOfTheFrame() async throws {
        let capture = RecordingCapture()
        let model = try model(capture: capture)
        await model.open()
        XCTAssertNil(model.qrChip, "a chip before any code was decoded")

        await untilChipChanges(model) { capture.emitQR(Self.link) }

        XCTAssertEqual(model.qrChip, Self.linkChip)
        XCTAssertEqual(capture.qrStreamCount, 1, "not exactly one QR stream for one open")
    }

    /// Any other code shows its own text, as a `.text` chip (Copy only); no classifier at all does the same.
    func testAnUnknownCodeShowsItsTextAsACopyOnlyChip() async throws {
        let capture = RecordingCapture()
        let model = try model(capture: capture, classifier: nil)
        await model.open()

        await untilChipChanges(model) { capture.emitQR("https://example.com/x") }

        XCTAssertEqual(model.qrChip, .text("https://example.com/x"))
        XCTAssertEqual(model.qrChip?.opens, false, "a non-msgr code's chip opens something")
    }

    /// MSGR-31.10-IOS: a camera built with `detectsQR: false` (an entry with no chip actions) never takes the QR
    /// stream on open, so no code can ever become a chip there.
    func testACameraThatDetectsNoQRTakesNoQRStream() async throws {
        let capture = RecordingCapture()
        let model = try CameraModel(
            capture: capture,
            authorization: StubAuthorization(.authorized, grants: false),
            settings: nil,
            store: CameraCaptureStore(base: XCTUnwrap(base)),
            detectsQR: false
        )
        await model.open()

        XCTAssertEqual(model.permission, .authorized)
        XCTAssertEqual(capture.qrStreamCount, 0, "a camera that detects no QR took the QR stream")
        XCTAssertNil(model.qrChip)
    }

    /// The same code decoded on every frame is classified once; a new code replaces the chip.
    func testTheSameCodeOnEveryFrameIsClassifiedOnce() async throws {
        let capture = RecordingCapture()
        let classifier = StubQRClassifier([Self.link: Self.linkChip])
        let model = try model(capture: capture, classifier: classifier)
        await model.open()
        await untilChipChanges(model) { capture.emitQR(Self.link) }

        await untilChipChanges(model) {
            capture.emitQR(Self.link)
            capture.emitQR(Self.link)
            capture.emitQR("second")
        }

        XCTAssertEqual(classifier.classified, [Self.link, "second"])
        XCTAssertEqual(model.qrChip, .text("second"))
    }

    // MARK: Stop vs clear

    /// Close takes the chip down and stops detection: the reading task is gone, and a code arriving for that open
    /// afterwards sets nothing.
    func testCloseStopsDetectionAndALateCodeSetsNothing() async throws {
        let capture = RecordingCapture()
        let model = try model(capture: capture)
        await model.open()
        await untilChipChanges(model) { capture.emitQR(Self.link) }
        let token = model.session

        await model.close()

        XCTAssertNil(model.qrChip, "close left the chip up")
        XCTAssertNil(model.qrTask, "close left detection running")
        await model.qrDetected("late", token: token)
        XCTAssertNil(model.qrChip, "a code decoded after close showed a chip")
    }

    /// A classification still running when the camera closes sets nothing when it finishes.
    func testAClassificationFinishingAfterCloseSetsNothing() async throws {
        let gate = ManualSleeper()
        let capture = RecordingCapture()
        let model = try model(capture: capture, classifier: StubQRClassifier([Self.link: Self.linkChip], gate: gate))
        await model.open()
        let detecting = Task { await model.qrDetected(Self.link, token: model.session) }
        await gate.untilSleeping()

        await model.close()
        gate.elapse()
        await detecting.value

        XCTAssertNil(model.qrChip)
    }

    /// Flip clears the chip (the code was in front of the other camera).
    func testFlipClearsTheChip() async throws {
        let capture = RecordingCapture()
        let model = try model(capture: capture)
        await model.open()
        await untilChipChanges(model) { capture.emitQR(Self.link) }

        await model.flip()

        XCTAssertNil(model.qrChip)
    }

    // MARK: Expiry (MSGR-11.218-IOS)

    /// TIMER EXPIRY: with the camera still open and no flip, review or close, a chip whose code no frame decodes any
    /// more is taken down once the linger elapses on the injected clock.
    func testAShownChipClearsOnceNoFrameDecodesItForTheLinger() async throws {
        let capture = RecordingCapture()
        let sleeper = ManualSleeper()
        let model = try model(capture: capture, sleeper: sleeper)
        await model.open()
        await untilChipChanges(model) { capture.emitQR(Self.link) }

        await untilChipChanges(model) {
            Task {
                await sleeper.untilSleeping()
                sleeper.elapse()
            }
        }

        XCTAssertNil(model.qrChip, "the chip outlived its code")
        XCTAssertEqual(sleeper.durations, [CameraModel.qrChipLinger])
        XCTAssertTrue(model.isOpen, "expiry closed the camera")
        XCTAssertNotNil(model.qrTask, "expiry stopped detection")
        await untilChipChanges(model) { capture.emitQR(Self.link) }
        XCTAssertEqual(model.qrChip, Self.linkChip, "the code seen again showed no chip after expiry")
    }

    /// The chip's own code decoded again keeps it up past the first window — without classifying it again.
    func testTheSameCodeDecodedAgainRefreshesTheLingerWithoutReclassifying() async throws {
        let capture = RecordingCapture()
        let sleeper = ManualSleeper()
        let classifier = StubQRClassifier([Self.link: Self.linkChip])
        let model = try model(capture: capture, classifier: classifier, sleeper: sleeper)
        await model.open()
        await untilChipChanges(model) { capture.emitQR(Self.link) }
        await sleeper.untilSleeping()
        let first = try XCTUnwrap(model.qrExpiryTask)

        await model.qrDetected(Self.link, token: model.session)
        sleeper.elapseOldest()
        await first.value

        XCTAssertEqual(model.qrChip, Self.linkChip, "the first window took down a chip whose code was seen again")
        XCTAssertEqual(classifier.classified, [Self.link], "the same code was classified again")
        await sleeper.untilSleeping()
        let second = try XCTUnwrap(model.qrExpiryTask)
        sleeper.elapse()
        await second.value
        XCTAssertNil(model.qrChip, "the refreshed window never ended")
    }

    /// EXPLICIT STOP, distinct from expiry: close and Flip clear at once and cancel the timer, whose late wake (an
    /// earlier chip's) then clears nothing — not a chip shown after the flip.
    func testCloseAndFlipClearAtOnceAndAnEarlierTimerClearsNothing() async throws {
        let capture = RecordingCapture()
        let sleeper = ManualSleeper()
        let model = try model(capture: capture, sleeper: sleeper)
        await model.open()
        await untilChipChanges(model) { capture.emitQR(Self.link) }
        await sleeper.untilSleeping()
        let beforeFlip = try XCTUnwrap(model.qrExpiryTask)

        await model.flip()
        XCTAssertNil(model.qrChip, "Flip waited for the timer")
        XCTAssertTrue(beforeFlip.isCancelled, "Flip left the timer running")
        await untilChipChanges(model) { capture.emitQR(Self.link) }
        sleeper.elapseOldest()
        await beforeFlip.value
        XCTAssertEqual(model.qrChip, Self.linkChip, "an earlier chip's timer took down the new chip")

        let beforeClose = try XCTUnwrap(model.qrExpiryTask)
        await model.close()
        XCTAssertNil(model.qrChip)
        XCTAssertTrue(beforeClose.isCancelled, "close left the timer running")
        XCTAssertNil(model.qrExpiryTask)
    }

    /// While the shell is still answering the chip's tap the linger does not take the chip (and its spinner) down;
    /// once the answer is in, a fresh linger starts.
    func testAHeldChipOutlivesItsLingerUntilReleased() async throws {
        let capture = RecordingCapture()
        let sleeper = ManualSleeper()
        let model = try model(capture: capture, sleeper: sleeper)
        await model.open()
        await untilChipChanges(model) { capture.emitQR(Self.link) }
        await sleeper.untilSleeping()
        let beforeHold = try XCTUnwrap(model.qrExpiryTask)

        model.holdQRChip(true)
        sleeper.elapseOldest()
        await beforeHold.value
        await model.qrDetected(Self.link, token: model.session)

        XCTAssertEqual(model.qrChip, Self.linkChip, "the linger took down a chip whose tap was still being answered")
        XCTAssertNil(model.qrExpiryTask, "a held chip armed a linger")
        model.holdQRChip(false)
        await sleeper.untilSleeping()
        let afterRelease = try XCTUnwrap(model.qrExpiryTask)
        sleeper.elapse()
        await afterRelease.value
        XCTAssertNil(model.qrChip, "a released chip never expired")
    }

    // MARK: AC5 (unit twin): the shutter works while the chip shows

    /// With the chip up, the shutter still takes a photo and opens review; review takes the chip down.
    func testTheShutterTakesAPhotoWhileTheChipShows() async throws {
        let capture = RecordingCapture()
        let model = try model(capture: capture)
        await model.open()
        await untilChipChanges(model) { capture.emitQR(Self.link) }

        await model.shutterTapped()

        XCTAssertTrue(capture.calls.contains(.capture(.auto)), "the shutter took no photo with the chip up")
        XCTAssertNotNil(model.review, "review did not open with the chip up")
        XCTAssertNil(model.qrChip, "the chip stayed over review")
        await model.qrDetected(Self.link, token: model.session)
        XCTAssertNil(model.qrChip, "a code showed a chip over review")
    }

    /// Denied access never asks the device for codes.
    func testADeniedCameraReadsNoCodes() async throws {
        let capture = RecordingCapture()
        let model = try model(capture: capture, permission: .denied)

        await model.open()

        XCTAssertEqual(capture.qrStreamCount, 0)
        XCTAssertNil(model.qrTask)
    }
}
