import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrProtocol
import MsgrStorage
import XCTest

@MainActor
final class CallShutdownTests: XCTestCase {
    func testAccountTeardownClosesMediaClearsPresentationAndRetiresTheStack() async throws {
        let media = ShutdownMedia()
        let coordinator = CallCoordinator(signaling: ShutdownSignaling(), peers: media, configuration: { video in
            PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
        })
        let key = UUID().uuidString
        let signaling = LazyCallSignaling { throw MsgrStorageError.couldNotOpenDatabase }
        let originalStack = CallStack.shared(key: key) { CallStack(coordinator: coordinator, signaling: signaling) }
        let presentation = CallPresentation(
            coordinator: coordinator, resolvePeer: { _ in UUID().uuidString.lowercased() },
            describePeer: { _ in CallPresentation.Peer(name: "Mara", tintIndex: 0) }
        )
        CallPresentation.current = presentation
        defer { CallPresentation.current = nil }
        try await presentation.startVoiceCall(conversationID: "mara")
        let active = await coordinator.activeSession
        XCTAssertNotNil(active)
        await presentation.stop()
        XCTAssertNil(presentation.screen)
        XCTAssertNil(CallPresentation.current)
        XCTAssertEqual(media.closeCount, 1)
        let replacement = CallStack.shared(key: key) { CallStack(coordinator: coordinator, signaling: signaling) }
        XCTAssertFalse(originalStack === replacement, "teardown retained the retired registry entry")
        CallStack.remove(coordinator: coordinator)
        let ended = await coordinator.activeSession
        XCTAssertNil(ended)
        do {
            try await presentation.startVoiceCall(conversationID: "mara")
            XCTFail("a stopped presentation reopened media")
        } catch { XCTAssertEqual(error as? CallStartFailure, .notAllowed) }
        if let active {
            presentation.handle(.outgoing(active))
        }
        XCTAssertNil(presentation.screen, "a queued outgoing event reopened the stopped screen")
        await presentation.stop()
        XCTAssertEqual(media.closeCount, 1)
    }
}

private struct ShutdownSignaling: CallSignaling {
    func allowsCall(with _: String) async -> Bool {
        true
    }

    func sendCall(_: CallContent, to _: String) async throws(MessageSendFailure) {}
}

private final class ShutdownMedia: PeerConnectionFactory, PeerConnecting, @unchecked Sendable {
    private let lock = NSLock()
    private var closes = 0
    var closeCount: Int {
        lock.withLock { closes }
    }

    func makePeerConnection(
        configuration _: PeerConnectionConfiguration, events _: AsyncStream<PeerConnectionEvent>.Continuation
    ) async throws -> any PeerConnecting {
        self
    }

    func createOffer() async throws -> String {
        "v=0"
    }

    func createAnswer() async throws -> String {
        "v=0"
    }

    func setRemoteDescription(_: String, isOffer _: Bool) async throws {}
    func addCandidate(_: CallContent.Candidate) async throws {}
    func setAudioEnabled(_: Bool) async {}
    func close() async {
        lock.withLock { closes += 1 }
    }
}
