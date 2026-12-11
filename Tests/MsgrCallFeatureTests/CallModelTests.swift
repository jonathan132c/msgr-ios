import Foundation
@testable import MsgrCallFeature
import MsgrCore
import XCTest

/// Records what the call screen asked of its call.
private final class RecordingControls: CallSessionControlling, @unchecked Sendable {
    enum Action: Equatable {
        case muted(Bool)
        case end
        case accept
        case camera(Bool)
        case flip
    }

    private let lock = NSLock()
    private var recorded: [Action] = []

    var actions: [Action] {
        lock.withLock { recorded }
    }

    func setMuted(_ muted: Bool) async {
        lock.withLock { recorded.append(.muted(muted)) }
    }

    func end() async {
        lock.withLock { recorded.append(.end) }
    }

    func accept() async {
        lock.withLock { recorded.append(.accept) }
    }

    func setCameraEnabled(_ enabled: Bool) async {
        lock.withLock { recorded.append(.camera(enabled)) }
    }

    func flipCamera() async {
        lock.withLock { recorded.append(.flip) }
    }
}

/// A clock the test moves by hand.
private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date {
        lock.withLock { current }
    }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

/// MSGR-8.3-IOS AC-f (model half): the call screen's state follows the coordinator's events and its buttons reach the
/// call, over a recording fake and a manual clock.
@MainActor
final class CallModelTests: XCTestCase {
    private func model(
        direction: CallDirection = .outgoing,
        isVideo: Bool = false,
        controls: RecordingControls = RecordingControls(),
        clock: ManualClock = ManualClock(),
        selfInitials: String? = nil
    ) -> CallModel {
        CallModel(
            callId: "call-1",
            peerName: "Ines Varga",
            tintIndex: 0,
            selfInitials: selfInitials ?? CallPresenter.selfInitials,
            direction: direction,
            isVideo: isVideo,
            controls: controls,
            now: { clock.now }
        )
    }

    func testAnOutgoingCallRingsThenCountsFromTheMomentItConnected() {
        let clock = ManualClock()
        let call = model(clock: clock)
        XCTAssertEqual(call.initials, "IV")
        XCTAssertEqual(call.stateText, "Calling…")
        XCTAssertEqual(call.statusText, "Encrypted")

        call.apply(.phase(.connecting))
        XCTAssertEqual(call.stateText, "Connecting…")
        clock.advance(30)
        call.apply(.phase(.connected))
        XCTAssertEqual(call.stateText, "0:00")
        clock.advance(75)
        XCTAssertEqual(call.stateText, "1:15")
    }

    /// MSGR-11.249-IOS: the own tile's initials are stored as given and default to "Y" (no profile read here).
    func testMyInitialsArePassedThroughAndDefaultToTheFallback() {
        XCTAssertEqual(model(selfInitials: "JB").selfInitials, "JB")
        let defaulted = CallModel(
            callId: "call-2", peerName: "Ines Varga", tintIndex: 0, direction: .outgoing, controls: RecordingControls()
        )
        XCTAssertEqual(defaulted.selfInitials, "Y")
        XCTAssertEqual(defaulted.initials, "IV", "the peer's initials followed the own ones")
    }

    func testTheRelayLineFollowsTheSelectedPairOnly() {
        let call = model()
        call.apply(.transport(.relayed))
        XCTAssertEqual(call.statusText, "Encrypted · relayed")
        call.apply(.transport(.direct))
        XCTAssertEqual(call.statusText, "Encrypted · direct")
    }

    func testMuteReachesTheCallAndTheCaption() async {
        let controls = RecordingControls()
        let call = model(controls: controls)
        XCTAssertEqual(call.selfCaption, "Camera off")

        await call.toggleMute()
        XCTAssertTrue(call.isMuted)
        XCTAssertEqual(call.selfCaption, "Camera off · muted")
        await call.toggleMute()

        XCTAssertFalse(call.isMuted)
        XCTAssertEqual(controls.actions, [.muted(true), .muted(false)])
    }

    func testEndEndsTheCall() async {
        let controls = RecordingControls()
        let call = model(controls: controls)

        await call.end()

        XCTAssertEqual(controls.actions, [.end])
        XCTAssertEqual(call.phase, .ended)
        XCTAssertEqual(call.stateText, "Call ended")
        call.apply(.phase(.connected))
        XCTAssertEqual(call.phase, .ended, "an ended call never comes back")
    }

    func testAnIncomingCallOffersAcceptOnlyWhileRinging() async {
        let controls = RecordingControls()
        let call = model(direction: .incoming, controls: controls)
        XCTAssertTrue(call.canAccept)
        XCTAssertEqual(call.stateText, "Incoming voice call")

        await call.accept()
        call.apply(.phase(.connecting))
        await call.accept()

        XCTAssertEqual(controls.actions, [.accept])
        XCTAssertFalse(call.canAccept)
    }

    func testARemoteEndIsShown() {
        let call = model()
        call.apply(.ended)
        XCTAssertEqual(call.phase, .ended)
    }

    func testRingbackReportsActualPlaybackAndCannotReturnAfterConnectionOrEnd() async {
        for isVideo in [true, false] {
            let call = model(isVideo: isVideo)
            XCTAssertFalse(call.isRingbackPlaying, "an outgoing phase alone must not claim playback")
            call.apply(.ringback(true))
            XCTAssertTrue(call.isRingbackPlaying)
            call.apply(.phase(.connecting))
            XCTAssertTrue(call.isRingbackPlaying, "WebRTC connecting may precede an answer")
            call.apply(.ringback(false))
            XCTAssertFalse(call.isRingbackPlaying)
            call.apply(.ringback(true))
            call.apply(.phase(.connected))
            call.apply(.ringback(true))
            XCTAssertFalse(call.isRingbackPlaying)
            call.apply(.ended)
            call.apply(.ringback(true))
            XCTAssertFalse(call.isRingbackPlaying)
        }
        let incoming = model(direction: .incoming)
        incoming.apply(.ringback(true))
        XCTAssertFalse(incoming.isRingbackPlaying)
        let localEnd = model()
        localEnd.apply(.ringback(true))
        await localEnd.end()
        XCTAssertFalse(localEnd.isRingbackPlaying)
    }

    // MARK: MSGR-8.4-IOS

    /// The camera reads on ONLY on the coordinator's word: a tap asks, and the state stays off until `.camera(.on)`.
    func testTheCameraIsOnlyOnOnceTheCoordinatorSaysSoAndOffIsImmediate() async {
        let controls = RecordingControls()
        let call = model(isVideo: true, controls: controls)
        XCTAssertEqual(call.camera, .off)
        XCTAssertEqual(call.selfCaption, "Camera off")
        XCTAssertFalse(call.showsLocalVideo)

        await call.toggleCamera()
        XCTAssertEqual(call.camera, .off, "a request alone claimed an active camera")
        call.apply(.camera(.on))
        XCTAssertTrue(call.showsLocalVideo)
        XCTAssertEqual(call.selfCaption, "You")
        await call.toggleMute()
        XCTAssertEqual(call.selfCaption, "You · muted")

        await call.toggleCamera()
        XCTAssertEqual(call.camera, .off)
        XCTAssertEqual(controls.actions, [.camera(true), .muted(true), .camera(false)])
        XCTAssertEqual(CallPresenter.cameraLabel(call.camera), "Turn camera on")
    }

    /// AC3 (model half): denied shows Camera off, never an active camera, and mute still works.
    func testADeniedCameraShowsCameraOffAndMuteStillWorks() async {
        let controls = RecordingControls()
        let call = model(isVideo: true, controls: controls)

        call.apply(.camera(.denied))
        XCTAssertEqual(call.camera, .denied)
        XCTAssertFalse(call.camera.isActive)
        XCTAssertFalse(call.showsLocalVideo)
        XCTAssertEqual(call.selfCaption, "Camera off")
        XCTAssertEqual(CallPresenter.cameraValue(call.camera), "Camera access denied")
        await call.toggleCamera()
        XCTAssertEqual(call.camera, .denied, "a tap on a denied camera claimed it on")
        await call.toggleMute()

        XCTAssertTrue(call.isMuted)
        XCTAssertEqual(controls.actions, [.camera(true), .muted(true)])
    }

    func testFlipFollowsTheCoordinatorAndAVoiceCallHasNoCameraControls() async {
        let controls = RecordingControls()
        let video = model(isVideo: true, controls: controls)
        await video.flipCamera()
        XCTAssertEqual(video.facing, .front, "the facing changed before the capturer switched")
        video.apply(.facing(.back))
        XCTAssertEqual(video.facing, .back)
        XCTAssertEqual(CallPresenter.facingValue(video.facing), "Back camera")

        let voice = model(controls: controls)
        XCTAssertFalse(voice.canControlCamera)
        await voice.toggleCamera()
        await voice.flipCamera()
        voice.apply(.camera(.on))
        XCTAssertEqual(voice.camera, .off, "a voice call showed a camera")
        XCTAssertEqual(controls.actions, [.flip])
    }

    func testAnIncomingVideoCallSaysSoAndCannotUseTheCameraWhileRinging() async {
        let controls = RecordingControls()
        let call = model(direction: .incoming, isVideo: true, controls: controls)
        XCTAssertEqual(call.stateText, "Incoming video call")
        XCTAssertFalse(call.canControlCamera)
        await call.toggleCamera()
        XCTAssertEqual(controls.actions, [])
    }
}
