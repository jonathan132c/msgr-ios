import CoreGraphics
import Foundation
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.2-IOS: the camera's state over a recording capture device, a scripted permission and a throwaway capture
/// directory.
@MainActor
final class CameraModelTests: XCTestCase {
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
        capture: RecordingCapture = RecordingCapture(),
        permission: CameraPermission = .authorized,
        grants: Bool = true,
        settings: MemorySettings? = MemorySettings(),
        sleeper: ManualSleeper = ManualSleeper()
    ) throws -> (CameraModel, CameraCaptureStore) {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let model = CameraModel(
            capture: capture,
            authorization: StubAuthorization(permission, grants: grants),
            settings: settings,
            store: store,
            sleep: sleeper.sleep
        )
        return (model, store)
    }

    // MARK: AC1

    /// Opening configures the ONE session exactly once: rear camera, zoom factor 1, Photo — and the 1× pill is checked
    /// and Photo selected.
    func testOpenConfiguresBackWideOneXPhoto() async throws {
        let capture = RecordingCapture()
        let (model, _) = try model(capture: capture)

        await model.open()

        XCTAssertEqual(capture.configurations, [CameraConfiguration(position: .back, zoomFactor: 1, mode: .photo)])
        XCTAssertEqual(capture.configurations, [.opening])
        XCTAssertEqual(model.selectedPill?.title, "1×")
        XCTAssertEqual(model.mode, .photo)
        XCTAssertEqual(model.permission, .authorized)
    }

    func testTheFirstOpenAsksForAccessOnceAndAGrantConfigures() async throws {
        let capture = RecordingCapture()
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let authorization = StubAuthorization(.notDetermined, grants: true)
        let model = CameraModel(capture: capture, authorization: authorization, settings: nil, store: store)

        await model.open()

        XCTAssertEqual(authorization.promptCount, 1)
        XCTAssertEqual(capture.configurations, [.opening])
    }

    // MARK: AC3

    /// Denied (or a refused first prompt) configures nothing: no session runs, so no viewfinder has a frame to show.
    func testDeniedAccessConfiguresNothing() async throws {
        for (permission, grants) in [(CameraPermission.denied, true), (.notDetermined, false)] {
            let capture = RecordingCapture()
            let (model, _) = try model(capture: capture, permission: permission, grants: grants)

            await model.open()

            XCTAssertEqual(model.permission, .denied)
            XCTAssertEqual(capture.calls, [], "\(permission)")
            await model.shutterTapped()
            XCTAssertNil(model.review)
        }
    }

    // MARK: AC4

    /// The shutter in Photo mode opens review holding exactly the bytes the device returned, written to the store.
    func testShutterRoutesTheCapturedBytesToReview() async throws {
        let photo = Data("fixture-photo".utf8)
        let capture = RecordingCapture(photo: photo)
        let (model, store) = try model(capture: capture)
        await model.open()

        await model.shutterTapped()

        let review = try XCTUnwrap(model.review)
        XCTAssertEqual(review.data, photo)
        XCTAssertEqual(try Data(contentsOf: review.fileURL), photo)
        XCTAssertEqual(captureFiles(in: store), [review.fileURL.lastPathComponent])
        XCTAssertEqual(capture.calls.last, .capture(.auto))
    }

    /// A failed capture opens no review and writes nothing; the camera stays usable.
    func testAFailedCaptureOpensNothing() async throws {
        let (model, store) = try model(capture: RecordingCapture(photo: nil))
        await model.open()

        await model.shutterTapped()

        XCTAssertNil(model.review)
        XCTAssertTrue(model.captureFailed)
        XCTAssertEqual(captureFiles(in: store), [])
    }

    // MARK: MSGR-11.216-IOS: the capture failure's two endings (the timer's expiry and an explicit reset)

    /// The failure text leaves on its own once its display window expires — no shutter tap needed.
    func testACaptureFailureClearsWhenItsDisplayWindowExpires() async throws {
        let sleeper = ManualSleeper()
        let (model, _) = try model(capture: RecordingCapture(photo: nil), sleeper: sleeper)
        await model.open()
        await model.shutterTapped()
        XCTAssertTrue(model.captureFailed)

        await waitForSleeper(sleeper)
        XCTAssertEqual(sleeper.durations, [CameraModel.captureFailureDisplay])
        XCTAssertTrue(model.captureFailed, "the failure left before its window expired")
        sleeper.elapse()
        await model.failureTask?.value

        XCTAssertFalse(model.captureFailed, "the failure outlived its display window")
    }

    /// A successful pick clears a showing failure at once, before its window expires, and its stale timer changes
    /// nothing afterwards.
    func testAPickClearsAShowingFailureAtOnce() async throws {
        let sleeper = ManualSleeper()
        let (model, _) = try model(capture: RecordingCapture(photo: nil), sleeper: sleeper)
        await model.open()
        await model.shutterTapped()
        await waitForSleeper(sleeper)
        let timer = try XCTUnwrap(model.failureTask)

        await model.picked(Data([0xFF, 0xD8]))

        XCTAssertFalse(model.captureFailed, "a pick did not clear the failure")
        XCTAssertNotNil(model.review)
        sleeper.elapse()
        await timer.value
        XCTAssertFalse(model.captureFailed)
    }

    /// Back returns to the camera at once; the capture's file goes in the delete Back started, off the main actor.
    func testBackReturnsAtOnceAndDeletesTheCaptureOffTheMainActor() async throws {
        let (model, store) = try model()
        await model.open()
        await model.shutterTapped()
        let review = try XCTUnwrap(model.review)

        model.backFromReview()

        XCTAssertNil(model.review, "Back did not return at once")
        let discard = try XCTUnwrap(model.discardTask, "Back deleted nothing off the main actor")
        await discard.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: review.fileURL.path))
        XCTAssertEqual(captureFiles(in: store), [])
    }

    /// MSGR-31.4-IOS: the Video pill selects Video (it was inert under MSGR-31.2-IOS), and a Video-mode tap records
    /// instead of taking a photo.
    func testVideoSelectsAndItsShutterRecordsInsteadOfTakingAPhoto() async throws {
        let capture = RecordingCapture()
        let (model, _) = try model(capture: capture)
        await model.open()
        model.selectMode(.video)
        XCTAssertEqual(model.mode, .video)
        XCTAssertEqual(CameraModel.availableModes, [.photo, .video])

        await model.shutterTapped()

        XCTAssertTrue(model.isRecording)
        XCTAssertFalse(capture.calls.contains(.capture(.auto)), "Video mode took a photo")
        model.selectMode(.photo)
        XCTAssertEqual(model.mode, .photo)
    }

    // MARK: Flash / grid

    func testFlashCyclesAutoOnOffAndBothChoicesAreSaved() throws {
        let settings = MemorySettings()
        let (model, _) = try model(settings: settings)
        XCTAssertEqual(model.flash, .auto)
        XCTAssertFalse(model.showsGrid, "the grid is off by default")

        model.cycleFlash()
        XCTAssertEqual(model.flash, .on)
        model.cycleFlash()
        XCTAssertEqual(model.flash, .off)
        model.toggleGrid()

        XCTAssertEqual(settings.read(), CameraSettings(flash: .off, showsGrid: true))
        model.cycleFlash()
        XCTAssertEqual(model.flash, .auto)
    }

    /// A new camera reads the saved choices back (what a relaunch sees).
    func testANewCameraStartsWithTheSavedChoices() throws {
        let settings = MemorySettings(CameraSettings(flash: .off, showsGrid: true))
        let (model, _) = try model(settings: settings)
        XCTAssertEqual(model.flash, .off)
        XCTAssertTrue(model.showsGrid)
    }

    // MARK: Zoom and flip

    func testAPillTapAndAPinchZoomWithinThePills() async throws {
        let capture = RecordingCapture()
        let (model, _) = try model(capture: capture)
        await model.open()
        let half = try XCTUnwrap(model.pills.first { $0.title == ".5" })

        await model.selectPill(half)
        XCTAssertEqual(model.selectedPill, half)
        model.pinchChanged(scale: 3)
        model.pinchEnded()
        XCTAssertEqual(model.zoomFactor, 1.5, accuracy: 0.0001)
        XCTAssertEqual(model.selectedPill?.title, "1×", "between 1× and 2 the 1× pill stays checked")
        model.pinchChanged(scale: 100)
        await model.zoomTask?.value
        XCTAssertEqual(model.zoomFactor, 2, "a pinch stops at the largest pill")
        XCTAssertEqual(capture.calls.last, .zoom(2))
    }

    /// A burst of pinch updates reaches the device in order and ends on the newest factor; a pinch's end always lands
    /// after its updates, so the next pinch starts from the settled zoom.
    func testABurstOfPinchUpdatesSettlesOnTheNewestFactor() async throws {
        let capture = RecordingCapture()
        let (model, _) = try model(capture: capture)
        await model.open()

        for scale in [1.1, 1.3, 1.5, 1.7, 1.9] {
            model.pinchChanged(scale: scale)
        }
        model.pinchEnded()
        await model.zoomTask?.value
        XCTAssertEqual(capture.calls.last, .zoom(model.zoomFactor))
        XCTAssertEqual(model.zoomFactor, 1.9, accuracy: 0.0001)
        let zooms = capture.calls.compactMap { call -> Double? in
            if case let .zoom(factor) = call {
                factor
            } else {
                nil
            }
        }
        XCTAssertEqual(zooms, zooms.sorted(), "zoom writes arrived out of order")

        model.pinchChanged(scale: 1)
        XCTAssertEqual(model.zoomFactor, 1.9, accuracy: 0.0001, "the next pinch started from a stale base")
    }

    func testFlipSwitchesToTheFrontCameraAtOneX() async throws {
        let capture = RecordingCapture()
        let (model, _) = try model(capture: capture)
        await model.open()

        await model.flip()

        XCTAssertEqual(capture.configurations.last, CameraConfiguration(position: .front, zoomFactor: 1, mode: .photo))
        XCTAssertEqual(model.pills.map(\.title), ["1×"])
        XCTAssertEqual(CameraPresenter.flipLabel(position: model.position), "Switch to rear camera")
    }

    // MARK: Focus (two cases: the timer's expiry and the explicit lock)

    /// A tap shows the focus square and sets focus + exposure there; the square goes when the 1 s timer expires.
    func testATapsFocusSquareHidesWhenItsOneSecondTimerExpires() async throws {
        let capture = RecordingCapture()
        let sleeper = ManualSleeper()
        let (model, _) = try model(capture: capture, sleeper: sleeper)
        await model.open()

        await model.tapFocus(at: CGPoint(x: 100, y: 200), in: CGSize(width: 400, height: 400))
        XCTAssertEqual(model.focus?.point, CGPoint(x: 100, y: 200))
        XCTAssertEqual(model.focus?.isLocked, false)
        XCTAssertEqual(capture.calls.last, .focus(CGPoint(x: 0.25, y: 0.5), locked: false))

        await waitForSleeper(sleeper)
        XCTAssertEqual(sleeper.durations, [.seconds(1)])
        XCTAssertNotNil(model.focus, "the square left before its timer expired")
        sleeper.elapse()
        await model.focusTask?.value

        XCTAssertNil(model.focus, "the square outlived its one second")
    }

    /// A long press locks focus + exposure: the square stays — no timer runs — until the next tap.
    func testALongPressLocksFocusUntilTheNextTap() async throws {
        let capture = RecordingCapture()
        let sleeper = ManualSleeper()
        let (model, _) = try model(capture: capture, sleeper: sleeper)
        await model.open()
        await model.tapFocus(at: CGPoint(x: 10, y: 10), in: CGSize(width: 100, height: 100))
        await waitForSleeper(sleeper)

        await model.lockFocus(at: CGPoint(x: 50, y: 50), in: CGSize(width: 100, height: 100))
        sleeper.elapse()
        await model.focusTask?.value

        XCTAssertEqual(model.focus?.isLocked, true, "the earlier tap's timer removed a locked square")
        XCTAssertEqual(capture.calls.last, .focus(CGPoint(x: 0.5, y: 0.5), locked: true))
        XCTAssertEqual(sleeper.durations, [.seconds(1)], "a lock started a timer")

        await model.tapFocus(at: CGPoint(x: 20, y: 20), in: CGSize(width: 100, height: 100))
        XCTAssertEqual(model.focus?.isLocked, false, "the next tap did not end the lock")
    }

    private func waitForSleeper(_ sleeper: ManualSleeper) async {
        let arrived = expectation(description: "the focus timer started")
        Task {
            await sleeper.untilSleeping()
            arrived.fulfill()
        }
        await fulfillment(of: [arrived], timeout: 5)
    }
}
