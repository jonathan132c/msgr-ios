import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-8.5-IOS: an event subscription never owns the coordinator. When a subscriber goes away (the CallKit bridge
/// or the presenter torn down), the unsubscribe it triggers must not keep the coordinator — and through its
/// signaling, the encrypted database — alive past its real owner, to be released later on an arbitrary thread
/// (under `swift test` that raced SQLCipher's exit-time shutdown and crashed the run with SIGSEGV).
final class CallCoordinatorOwnershipTests: XCTestCase {
    func testAnEndedSubscriptionDoesNotKeepTheCoordinatorAlive() async {
        var coordinator: CallCoordinator? = CallCoordinator(
            signaling: OwnershipSignaling(),
            peers: FakePeerFactory(),
            configuration: { video in
                PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
            },
            camera: ScriptedCamera(true)
        )
        weak let released = coordinator
        var events: AsyncStream<CallEvent>? = await coordinator?.events()
        XCTAssertNotNil(events)
        // Dropping the stream terminates the subscription synchronously (its onTermination runs here).
        events = nil
        coordinator = nil
        XCTAssertNil(released, "the subscription's unsubscribe still owned the coordinator after its owner let go")
    }

    /// MSGR-371: dropping a stream unsubscribes before the next statement — no task, no actor hop, nothing
    /// that could own the coordinator in between. Asserting immediately is correct here, not a race: the
    /// termination handler runs synchronously on the thread that drops the stream.
    func testDroppingTheStreamUnsubscribesSynchronously() async {
        let coordinator = makeCoordinator()
        var events: AsyncStream<CallEvent>? = await coordinator.events()
        withExtendedLifetime(events) {
            XCTAssertEqual(coordinator.subscribers.current.count, 1)
        }
        events = nil
        XCTAssertTrue(coordinator.subscribers.current.isEmpty, "the subscription outlived its stream")
    }

    /// MSGR-371: the deferred release was a race (253 of 20,000 under CPU contention before the fix), so one
    /// pass proved nothing; with the release synchronous, no iteration may keep the coordinator alive.
    func testManyEndedSubscriptionsNeverKeepTheCoordinatorAlive() async {
        for iteration in 0 ..< 2000 {
            var coordinator: CallCoordinator? = makeCoordinator()
            weak let released = coordinator
            var events: AsyncStream<CallEvent>? = await coordinator?.events()
            XCTAssertNotNil(events)
            events = nil
            coordinator = nil
            XCTAssertNil(released, "iteration \(iteration): the coordinator outlived its owner")
            if released != nil {
                return
            }
        }
    }

    private func makeCoordinator() -> CallCoordinator {
        CallCoordinator(
            signaling: OwnershipSignaling(),
            peers: FakePeerFactory(),
            configuration: { video in
                PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
            },
            camera: ScriptedCamera(true)
        )
    }
}

private final class OwnershipSignaling: CallSignaling, @unchecked Sendable {
    func sendCall(_: CallContent, to _: String) async throws(MessageSendFailure) {}

    func allowsCall(with _: String) async -> Bool {
        true
    }
}
