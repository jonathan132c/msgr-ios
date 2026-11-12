import Foundation
@testable import MsgrProtocol
import XCTest

final class CallRingbackRaceTests: XCTestCase {
    func testImmediateAnswerInvalidatesASuspendedStart() async throws {
        let gate = RingbackGate("ringback start is suspended before playback")
        defer { gate.release() }
        let player = RecordingRingback(startGate: gate)
        let calls = RingbackFixture.coordinator(player: player, peers: RingbackPeers(ledger: player.ledger))
        let session = try await calls.startVoiceCall(peerAci: RingbackFixture.peer)
        let start = await calls.active?.ringbackTask
        addTeardownBlock {
            gate.release()
            await calls.shutdown()
            await start?.value
        }
        await fulfillment(of: [gate.entered], timeout: 5)
        try await calls.receive(RingbackFixture.signal(.answer, session: session))
        gate.release()
        await start?.value
        XCTAssertTrue(player.live.isEmpty)
        XCTAssertEqual(player.ledger.effects, ["stop-completed", "remote-description-applied"])
        await calls.shutdown()
    }

    func testLateStartCannotAffectNextCall() async throws {
        let gate = RingbackGate("old ringback start is suspended")
        defer { gate.release() }
        let player = RecordingRingback(startGate: gate)
        let calls = RingbackFixture.coordinator(player: player, peers: RingbackPeers(ledger: player.ledger))
        let old = try await calls.startVoiceCall(peerAci: RingbackFixture.peer)
        let oldStart = await calls.active?.ringbackTask
        addTeardownBlock {
            gate.release()
            await calls.shutdown()
            await oldStart?.value
        }
        await fulfillment(of: [gate.entered], timeout: 5)
        await calls.hangup(callId: old.callId)
        let next = try await calls.startVideoCall(peerAci: RingbackFixture.peer)
        gate.release()
        await oldStart?.value
        await fulfillment(of: [player.started], timeout: 5)
        XCTAssertEqual(player.live, [next.callId])
        // An obsolete answer and hangup cannot stop or restart the new call's player.
        try await calls.receive(RingbackFixture.signal(.answer, session: old))
        await calls.hangup(callId: old.callId)
        XCTAssertEqual(player.live, [next.callId])
        await calls.shutdown()
    }

    func testLateStopCannotAffectNextCall() async throws {
        let gate = RingbackGate("old stop is suspended before completion")
        defer { gate.release() }
        let player = RecordingRingback(stopGate: gate)
        player.started.expectedFulfillmentCount = 2
        let peers = RingbackPeers(ledger: player.ledger)
        let calls = RingbackFixture.coordinator(player: player, peers: peers)
        var events = await calls.events().makeAsyncIterator()
        let old = try await calls.startVoiceCall(peerAci: RingbackFixture.peer)
        _ = try await RingbackFixture.until(&events, .ringback(callId: old.callId, true))
        let ending = Task { await calls.hangup(callId: old.callId) }
        addTeardownBlock {
            gate.release()
            await ending.value
            await calls.shutdown()
        }
        await fulfillment(of: [gate.entered], timeout: 5)
        let next = try await calls.startVoiceCall(peerAci: RingbackFixture.peer)
        await fulfillment(of: [player.started], timeout: 5)
        gate.release()
        await ending.value
        XCTAssertEqual(player.live, [next.callId])
        let session = await calls.activeSession
        XCTAssertEqual(session?.callId, next.callId)
        await calls.shutdown()
    }

    func testShutdownInvalidatesSuspendedPlaybackWork() async throws {
        let gate = RingbackGate("shutdown races suspended native startup")
        defer { gate.release() }
        let player = RecordingRingback(startGate: gate)
        let calls = RingbackFixture.coordinator(player: player, peers: RingbackPeers(ledger: player.ledger))
        try await calls.startVoiceCall(peerAci: RingbackFixture.peer)
        let starting = await calls.active?.ringbackTask
        addTeardownBlock {
            gate.release()
            await calls.shutdown()
            await starting?.value
        }
        await fulfillment(of: [gate.entered], timeout: 5)
        await calls.shutdown()
        gate.release()
        await starting?.value
        XCTAssertTrue(player.live.isEmpty)
        let playing = await calls.isRingbackPlaying
        XCTAssertFalse(playing)
        do {
            try await calls.startVoiceCall(peerAci: RingbackFixture.peer)
            XCTFail("a retired coordinator placed another call")
        } catch {
            XCTAssertEqual(error, .notAllowed)
        }
    }
}
