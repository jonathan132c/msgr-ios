import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import XCTest

struct RingbackSignaling: CallSignaling {
    var failsSend = false
    var offerGate: RingbackGate?

    func allowsCall(with _: String) async -> Bool {
        true
    }

    func sendCall(_ call: CallContent, to _: String) async throws(MessageSendFailure) {
        if call.type == .offer {
            await offerGate?.pause()
        }
        if failsSend {
            throw .conversationNotAccepted
        }
    }
}

final class CallRingbackTests: XCTestCase {
    func testVoiceWaitingStartsOneLoopAndReportsActualPlayback() async throws {
        let player = RecordingRingback()
        let peers = RingbackPeers(ledger: player.ledger)
        let calls = RingbackFixture.coordinator(player: player, peers: peers)
        addTeardownBlock { await calls.shutdown() }
        var events = await calls.events().makeAsyncIterator()
        let session = try await calls.startVoiceCall(peerAci: RingbackFixture.peer)
        await fulfillment(of: [player.started], timeout: 5)
        _ = try await RingbackFixture.until(&events, .ringback(callId: session.callId, true))
        let phase = await calls.activePhase
        let playing = await calls.isRingbackPlaying
        XCTAssertEqual(phase, .outgoingRinging)
        XCTAssertTrue(playing)
        XCTAssertEqual(player.live, [session.callId])
        XCTAssertEqual(player.videos, [false])
        await calls.shutdown()
    }

    func testVideoWaitingUsesSamePlayerWithGrantedOrDeniedCamera() async throws {
        for granted in [true, false] {
            let player = RecordingRingback()
            let peers = RingbackPeers(ledger: player.ledger)
            let calls = RingbackFixture.coordinator(player: player, peers: peers, camera: ScriptedCamera(granted))
            addTeardownBlock { await calls.shutdown() }
            var events = await calls.events().makeAsyncIterator()
            let session = try await calls.startVideoCall(peerAci: RingbackFixture.peer)
            await fulfillment(of: [player.started], timeout: 5)
            _ = try await RingbackFixture.until(&events, .ringback(callId: session.callId, true))
            XCTAssertEqual(player.videos, [true])
            XCTAssertEqual(player.live, [session.callId])
            let camera = await calls.activeCamera
            XCTAssertEqual(camera, granted ? .on : .denied)
            await calls.shutdown()
        }
    }

    func testARefusedStartNeverReportsPlaying() async throws {
        let player = RecordingRingback(succeeds: false)
        let calls = RingbackFixture.coordinator(player: player, peers: RingbackPeers(ledger: player.ledger))
        addTeardownBlock { await calls.shutdown() }
        var events = await calls.events().makeAsyncIterator()
        let session = try await calls.startVoiceCall(peerAci: RingbackFixture.peer)
        await fulfillment(of: [player.attempted], timeout: 5)
        await calls.hangup(callId: session.callId)
        let seen = try await RingbackFixture.until(&events, .ended(callId: session.callId, .hangup))
        XCTAssertFalse(seen.contains(.ringback(callId: session.callId, true)))
        XCTAssertTrue(player.live.isEmpty)
        let playing = await calls.isRingbackPlaying
        XCTAssertFalse(playing)
    }

    func testAnswerStopsBeforeRemoteDescriptionAndNeverRestarts() async throws {
        let gate = RingbackGate("answer is waiting for stop completion")
        defer { gate.release() }
        let player = RecordingRingback(stopGate: gate)
        let peers = RingbackPeers(ledger: player.ledger)
        let calls = RingbackFixture.coordinator(player: player, peers: peers)
        addTeardownBlock {
            gate.release()
            await calls.shutdown()
        }
        var events = await calls.events().makeAsyncIterator()
        let session = try await calls.startVoiceCall(peerAci: RingbackFixture.peer)
        await fulfillment(of: [player.started], timeout: 5)
        _ = try await RingbackFixture.until(&events, .ringback(callId: session.callId, true))
        let answer = try RingbackFixture.signal(.answer, session: session)
        let answering = Task { await calls.receive(answer) }
        addTeardownBlock {
            gate.release()
            await answering.value
            await calls.shutdown()
        }
        await fulfillment(of: [gate.entered], timeout: 5)
        XCTAssertFalse(player.ledger.effects.contains("remote-description-applied"))
        // An answer delivered twice while the first stop is suspended must not apply SDP twice.
        await calls.receive(answer)
        gate.release()
        await answering.value
        _ = try await RingbackFixture.until(&events, .phase(callId: session.callId, .connected))
        player.ledger.append("connected")
        XCTAssertEqual(player.ledger.effects, ["playing", "stop-completed", "remote-description-applied", "connected"])
        await calls.receive(answer)
        XCTAssertEqual(player.videos.count, 1)
        XCTAssertTrue(player.live.isEmpty)
        await calls.shutdown()
    }

    func testConnectingBeforeAnswerKeepsRingback() async throws {
        let player = RecordingRingback()
        let peers = RingbackPeers(ledger: player.ledger)
        let calls = RingbackFixture.coordinator(player: player, peers: peers)
        addTeardownBlock { await calls.shutdown() }
        var events = await calls.events().makeAsyncIterator()
        let session = try await calls.startVoiceCall(peerAci: RingbackFixture.peer)
        await fulfillment(of: [player.started], timeout: 5)
        peers.emit(.state(.connecting))
        _ = try await RingbackFixture.until(&events, .phase(callId: session.callId, .connecting))
        XCTAssertEqual(player.live, [session.callId])
        await calls.shutdown()
    }

    func testEveryWaitingExitStopsBeforeEnded() async throws {
        for exit in ["decline", "busy", "timeout", "caller", "failure", "shutdown"] {
            let player = RecordingRingback()
            let peers = RingbackPeers(ledger: player.ledger)
            let calls = RingbackFixture.coordinator(player: player, peers: peers)
            addTeardownBlock { await calls.shutdown() }
            var events = await calls.events().makeAsyncIterator()
            let session = try await calls.startVideoCall(peerAci: RingbackFixture.peer)
            await fulfillment(of: [player.started], timeout: 5)
            _ = try await RingbackFixture.until(&events, .ringback(callId: session.callId, true))
            switch exit {
            case "decline":
                try await calls.receive(RingbackFixture.signal(.hangup, session: session))
            case "busy":
                try await calls.receive(RingbackFixture.signal(.busy, session: session))
            case "timeout":
                try await calls.receive(RingbackFixture.signal(.hangup, session: session, reason: "timeout"))
            case "failure":
                peers.emit(.state(.failed))
            case "shutdown":
                await calls.shutdown()
            default:
                await calls.hangup(callId: session.callId)
            }
            let reason: CallEndReason = exit == "timeout" ? .timeout : exit == "busy" ? .busy
                : exit == "failure" ? .failed : .hangup
            let seen = try await RingbackFixture.until(&events, .ended(callId: session.callId, reason))
            XCTAssertTrue(seen.contains(.ringback(callId: session.callId, false)), exit)
            XCTAssertEqual(player.stops, [session.callId], exit)
            XCTAssertTrue(player.live.isEmpty, exit)
            XCTAssertEqual(player.ledger.effects.prefix(3), ["playing", "stop-completed", "peer-closed"], exit)
            await calls.shutdown()
        }
    }

    func testPlacementFailuresNeverLeavePlayback() async {
        for failure in ["configuration", "offer", "send"] {
            let player = RecordingRingback()
            let calls = CallCoordinator(
                signaling: RingbackSignaling(failsSend: failure == "send"),
                peers: RingbackPeers(ledger: player.ledger, failsOffer: failure == "offer"),
                configuration: { video in
                    if failure == "configuration" {
                        throw RingbackPeers.Failure.offer
                    }
                    return PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
                }, camera: ScriptedCamera(true), ringback: player
            )
            do {
                try await calls.startVoiceCall(peerAci: RingbackFixture.peer)
                XCTFail("expected placement failure")
            } catch {}
            XCTAssertTrue(player.live.isEmpty)
            XCTAssertTrue(player.videos.isEmpty, "ringback started before offer submission")
            await calls.shutdown()
        }
    }

    func testRingbackWaitsForOfferSubmission() async throws {
        let gate = RingbackGate("outgoing offer submission is suspended")
        defer { gate.release() }
        let player = RecordingRingback()
        let calls = CallCoordinator(
            signaling: RingbackSignaling(offerGate: gate),
            peers: RingbackPeers(ledger: player.ledger),
            configuration: { video in
                PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
            }, camera: ScriptedCamera(true), ringback: player
        )
        let placing = Task { try await calls.startVoiceCall(peerAci: RingbackFixture.peer) }
        addTeardownBlock {
            gate.release()
            _ = try? await placing.value
            await calls.shutdown()
        }
        await fulfillment(of: [gate.entered], timeout: 5)
        XCTAssertTrue(player.videos.isEmpty)
        XCTAssertTrue(player.live.isEmpty)
        gate.release()
        let session = try await placing.value
        await fulfillment(of: [player.started], timeout: 5)
        XCTAssertEqual(player.live, [session.callId])
        await calls.shutdown()
    }

    func testIncomingCallNeverStartsOutgoingRingback() async throws {
        let player = RecordingRingback()
        let calls = RingbackFixture.coordinator(player: player, peers: RingbackPeers(ledger: player.ledger))
        let session = CallSession(
            callId: UUID().uuidString.lowercased(), peerAci: RingbackFixture.peer, direction: .incoming, video: true
        )
        let offer = try IncomingCallSignal(
            sourceAci: RingbackFixture.peer, sourceDeviceId: 1,
            serverTimestamp: Int64(Date().timeIntervalSince1970 * 1000),
            content: XCTUnwrap(CallContent.offer(callId: session.callId, sdp: CallFixture.offerSDP, video: true))
        )
        await calls.receive(offer)
        await calls.accept(callId: session.callId)
        await calls.shutdown()
        XCTAssertTrue(player.videos.isEmpty)
        XCTAssertTrue(player.live.isEmpty)
    }
}
