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
}

private final class OwnershipSignaling: CallSignaling, @unchecked Sendable {
    func sendCall(_: CallContent, to _: String) async throws(MessageSendFailure) {}

    func allowsCall(with _: String) async -> Bool {
        true
    }
}
