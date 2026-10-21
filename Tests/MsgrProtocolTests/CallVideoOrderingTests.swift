import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-8.4-IOS: the camera intent is latest-wins across suspensions (the sibling of the mute ordering rules). The
/// peer holds its FIRST `setVideoEnabled` until the test releases it, so a toggle made meanwhile must still be applied
/// last — never lost, never overwritten by the older completion, and `.on` never left standing for a camera the user
/// turned off.
final class CallVideoOrderingTests: XCTestCase {
    private static let peer = "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21"

    private static func coordinator(
        over connection: HeldVideoPeer,
        signaling: any CallSignaling = AllowingSignaling()
    ) -> CallCoordinator {
        CallCoordinator(
            signaling: signaling,
            peers: HeldVideoPeers(connection: connection),
            configuration: { video in
                PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
            },
            camera: ScriptedCamera(true)
        )
    }

    /// Starts a video call on its own task (it suspends inside the held camera step).
    private static func start(_ calls: CallCoordinator) -> Task<CallSession, any Error> {
        Task { try await calls.startVideoCall(peerAci: peer) }
    }

    func testTurningTheCameraOffWhileItIsStartingEndsWithTheTrackOff() async throws {
        let connection = HeldVideoPeer()
        let calls = Self.coordinator(over: connection)
        let start = Self.start(calls)
        await fulfillment(of: [connection.entered], timeout: 5)
        let active = await calls.activeSession
        let session = try XCTUnwrap(active)

        await calls.setCameraEnabled(false, callId: session.callId)
        connection.release()
        _ = try await start.value

        XCTAssertEqual(connection.video, [true, false], "the newer camera-off was lost behind the held start")
        XCTAssertFalse(connection.isCapturing)
        let camera = await calls.activeCamera
        XCTAssertEqual(camera, .off)
    }

    func testOffThenOnWhileHeldConvergesOnTheLatestIntent() async throws {
        let connection = HeldVideoPeer()
        let calls = Self.coordinator(over: connection)
        let start = Self.start(calls)
        await fulfillment(of: [connection.entered], timeout: 5)
        let active = await calls.activeSession
        let session = try XCTUnwrap(active)

        await calls.setCameraEnabled(false, callId: session.callId)
        await calls.setCameraEnabled(true, callId: session.callId)
        connection.release()
        _ = try await start.value

        XCTAssertEqual(connection.video.last, true)
        XCTAssertTrue(connection.isCapturing)
        let camera = await calls.activeCamera
        XCTAssertEqual(camera, .on)
    }

    // MARK: MSGR-11.42-IOS: the offer / answer never waits for the camera's cold start

    /// The offer reaches signaling while the camera's first start is still held: placing a video call never waits
    /// for the capture device (pre-fix the offer was created only after `setVideoEnabled(true)` returned).
    func testTheOfferLeavesWhileTheCameraIsStillStarting() async throws {
        let connection = HeldVideoPeer()
        let signaling = SignalSteps(awaiting: .offer)
        let calls = Self.coordinator(over: connection, signaling: signaling)
        let start = Self.start(calls)

        await fulfillment(of: [signaling.arrived, connection.entered], timeout: 5)
        XCTAssertEqual(connection.video, [true], "the camera step finished before the offer could be observed")
        connection.release()
        _ = try await start.value

        XCTAssertEqual(signaling.sent, [.offer])
        let camera = await calls.activeCamera
        XCTAssertEqual(camera, .on, "the camera started after the offer never reported on")
    }

    /// Accepting a video call sends the answer while the camera's first start is still held.
    func testTheAnswerLeavesWhileTheCameraIsStillStarting() async throws {
        let connection = HeldVideoPeer()
        let signaling = SignalSteps(awaiting: .answer)
        let calls = Self.coordinator(over: connection, signaling: signaling)
        let offer = try IncomingCallSignal(
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            serverTimestamp: Int64(Date().timeIntervalSince1970 * 1000),
            content: XCTUnwrap(CallContent(
                callId: UUID().uuidString,
                type: .offer,
                sdp: CallFixture.offerSDP,
                video: true
            ))
        )
        await calls.receive(offer)
        let accept = Task { await calls.accept(callId: offer.content.callId) }

        await fulfillment(of: [signaling.arrived, connection.entered], timeout: 5)
        XCTAssertEqual(connection.video, [true], "the camera step finished before the answer could be observed")
        connection.release()
        await accept.value

        XCTAssertEqual(signaling.sent, [.answer])
        let camera = await calls.activeCamera
        XCTAssertEqual(camera, .on)
    }
}

/// Records the call steps sent and signals the test when the awaited one goes out.
private final class SignalSteps: CallSignaling, @unchecked Sendable {
    let arrived: XCTestExpectation
    private let awaited: CallContent.SignalType
    private let lock = NSLock()
    private var recorded: [CallContent.SignalType] = []

    init(awaiting awaited: CallContent.SignalType) {
        self.awaited = awaited
        arrived = XCTestExpectation(description: "the \(awaited) reached signaling")
    }

    var sent: [CallContent.SignalType] {
        lock.withLock { recorded }
    }

    func sendCall(_ call: CallContent, to _: String) async throws(MessageSendFailure) {
        lock.withLock { recorded.append(call.type) }
        if call.type == awaited {
            arrived.fulfill()
        }
    }

    func allowsCall(with _: String) async -> Bool {
        true
    }
}

private struct AllowingSignaling: CallSignaling {
    func sendCall(_: CallContent, to _: String) async throws(MessageSendFailure) {}

    func allowsCall(with _: String) async -> Bool {
        true
    }
}

private struct HeldVideoPeers: PeerConnectionFactory {
    let connection: HeldVideoPeer

    func makePeerConnection(
        configuration _: PeerConnectionConfiguration,
        events _: AsyncStream<PeerConnectionEvent>.Continuation
    ) async throws -> any PeerConnecting {
        connection
    }
}

/// Holds the first `setVideoEnabled` until released (release is remembered, so a late arrival never hangs).
private final class HeldVideoPeer: PeerConnecting, @unchecked Sendable {
    let entered = XCTestExpectation(description: "the first camera step reached the peer")
    private let lock = NSLock()
    private var released = false
    private var held: CheckedContinuation<Void, Never>?
    private var steps: [Bool] = []
    private var capturing = false

    var video: [Bool] {
        lock.withLock { steps }
    }

    var isCapturing: Bool {
        lock.withLock { capturing }
    }

    func release() {
        let waiting = lock.withLock {
            released = true
            defer { held = nil }
            return held
        }
        waiting?.resume()
    }

    func setVideoEnabled(_ enabled: Bool) async -> Bool {
        let first = lock.withLock {
            steps.append(enabled)
            capturing = enabled
            return steps.count == 1
        }
        guard first else { return enabled }
        await withCheckedContinuation { continuation in
            let resume = lock.withLock {
                if released {
                    return true
                }
                held = continuation
                return false
            }
            entered.fulfill()
            if resume {
                continuation.resume()
            }
        }
        return enabled
    }

    func setCameraFacing(_: CameraFacing) async {}
    func setAudioEnabled(_: Bool) async {}

    func createOffer() async throws -> String {
        CallFixture.offerSDP
    }

    func createAnswer() async throws -> String {
        CallFixture.answerSDP
    }

    func setRemoteDescription(_: String, isOffer _: Bool) async throws {}
    func addCandidate(_: CallContent.Candidate) async throws {}

    func close() async {
        lock.withLock { capturing = false }
    }
}
