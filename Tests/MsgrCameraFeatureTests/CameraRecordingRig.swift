import Foundation
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.4-IOS: one camera wired for recording tests — a recording capture device, a scripted microphone, the
/// recording clock (`clock`, a manual sleeper: each tick waits until the test elapses it), the live region's recorder
/// and a private notification centre for interruptions.
@MainActor
struct CameraRecordingRig {
    static let interruption = Notification.Name("CameraRecordingRig.interruption")

    let model: CameraModel
    let capture: RecordingCapture
    let store: CameraCaptureStore
    let microphone: StubMicrophone
    let clock = ManualSleeper()
    let announcements = AnnouncementRecorder()
    let notifications = NotificationCenter()

    init(
        base: URL,
        capture: RecordingCapture = RecordingCapture(),
        microphone: StubMicrophone = StubMicrophone(.authorized),
        flash: CameraFlash = .auto
    ) {
        self.capture = capture
        self.microphone = microphone
        store = CameraCaptureStore(base: base)
        model = CameraModel(
            capture: capture,
            authorization: StubAuthorization(.authorized),
            settings: MemorySettings(CameraSettings(flash: flash)),
            store: store,
            sleep: ManualSleeper().sleep,
            microphone: microphone,
            tick: clock.sleep,
            announce: announcements.announce,
            notifications: notifications,
            interruptionNames: [Self.interruption]
        )
    }

    /// Opens the camera and starts a clip from Video mode's first tap.
    func openAndRecord() async {
        await model.open()
        model.selectMode(.video)
        await model.shutterTapped()
    }

    /// Lets the recording clock run `seconds` ticks, then waits until the next tick is waiting — so every increment
    /// before it has landed. Bounded: a clock that never ticks fails the test instead of hanging it.
    func advance(seconds: Int, test: XCTestCase) async {
        for _ in 0 ..< seconds {
            await waitForTick(test: test)
            clock.elapse()
        }
        await waitForTick(test: test)
    }

    /// Waits (at most 5 s) until the recording clock is waiting on its next tick.
    func waitForTick(test: XCTestCase) async {
        let ticking = test.expectation(description: "the recording clock is waiting on its next tick")
        let clock = clock
        Task {
            await clock.untilSleeping()
            ticking.fulfill()
        }
        await test.fulfillment(of: [ticking], timeout: 5)
    }
}
