import Foundation
@testable import MsgrCallFeature
import MsgrCore
import XCTest

@MainActor
final class CallMuteOrderingTests: XCTestCase {
    func testAnOlderMuteCompletionDoesNotOverwriteTheNewerUnmute() async {
        let controls = DelayedMuteControls()
        let model = CallModel(
            callId: "mute-order", peerName: "Mara", tintIndex: 0,
            direction: .outgoing, controls: controls
        )
        let first = Task { await model.toggleMute() }
        await fulfillment(of: [controls.entered], timeout: 3)
        model.apply(.muted(true))
        await model.toggleMute()
        XCTAssertFalse(model.isMuted)
        controls.release()
        await first.value
        XCTAssertFalse(model.isMuted, "the old completion overwrote the newer authoritative state")
        XCTAssertEqual(controls.requested, [true, false])
    }

    func testAnEndedCallDoesNotStartAnotherMuteRequest() async {
        let controls = DelayedMuteControls()
        controls.release()
        let model = CallModel(
            callId: "ended", peerName: "Mara", tintIndex: 0,
            direction: .outgoing, controls: controls
        )
        model.apply(.ended)
        await model.toggleMute()
        XCTAssertEqual(controls.requested, [])
    }
}

private final class DelayedMuteControls: CallSessionControlling, @unchecked Sendable {
    let entered = XCTestExpectation(description: "the first mute request reached the call controls")
    private let lock = NSLock()
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?
    private var values: [Bool] = []
    var requested: [Bool] {
        lock.withLock { values }
    }

    func setMuted(_ muted: Bool) async {
        let first = lock.withLock {
            values.append(muted)
            return values.count == 1
        }
        guard first else { return }
        await withCheckedContinuation { continuation in
            let resume = lock.withLock {
                if released {
                    return true
                }
                self.continuation = continuation
                return false
            }
            entered.fulfill()
            if resume {
                continuation.resume()
            }
        }
    }

    func release() {
        let waiting = lock.withLock {
            released = true
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume()
    }

    func end() async {}
    func accept() async {}
    func setCameraEnabled(_: Bool) async {}
    func flipCamera() async {}
}
