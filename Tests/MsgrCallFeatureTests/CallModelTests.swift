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
        controls: RecordingControls = RecordingControls(),
        clock: ManualClock = ManualClock()
    ) -> CallModel {
        CallModel(
            callId: "call-1",
            peerName: "Ines Varga",
            tintIndex: 0,
            direction: direction,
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
}
