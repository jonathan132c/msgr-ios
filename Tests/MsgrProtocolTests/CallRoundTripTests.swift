import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-8.3-IOS AC-a and AC-d through the PRODUCTION path: two (or three) registered parties, each with its own
/// `MessageSender`, `EnvelopeProcessor` and the production `CallCoordinator` installed as the processor's call handler
/// over a recording fake peer connection. Every step is a real Signal ciphertext captured at the stub relay.
final class CallRoundTripTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Alice and Bob know each other (accepted chats both ways) and can reach each other's relay route.
    private func pair() async throws -> (alice: MessagingParty, bob: MessagingParty) {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        _ = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        _ = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        return (alice, bob)
    }

    func testAVoiceCallsSignalingIsCiphertextAndTheAnswerAndTwoCandidatesReachThePeer() async throws {
        let (alice, bob) = try await pair()
        let aliceMedia = FakePeerFactory()
        let bobMedia = FakePeerFactory()
        let ringback = RecordingRingback()
        let (aliceCalls, _) = await CallFixture.coordinator(for: alice, peers: aliceMedia, ringback: ringback)
        let (bobCalls, bobReceived) = await CallFixture.coordinator(for: bob, peers: bobMedia)

        let session = try await aliceCalls.startVoiceCall(peerAci: bob.aci)
        await fulfillment(of: [ringback.started], timeout: 5)

        // The relay saw one `call` envelope of ciphertext.
        let offerBatch = try XCTUnwrap(alice.batches(to: bob.aci).last)
        XCTAssertEqual(offerBatch.messages.map(\.type), ["call"])
        XCTAssertEqual(alice.server.requests(CallFixture.turnRoute).count, 1, "TURN is fetched before the peer")

        // Bob's production handler decrypts an offer: voice, the SDP intact, rung — not stored as a message.
        let offerOutcome = try await bob.processor.process(XCTUnwrap(CallFixture.envelopes(from: alice, to: bob).last))
        XCTAssertEqual(offerOutcome, .applied(.ignored))
        let offer = try XCTUnwrap(bobReceived.signals.last?.content)
        XCTAssertEqual(offer.type, .offer)
        XCTAssertEqual(offer.callId, session.callId)
        XCTAssertFalse(offer.video)
        XCTAssertEqual(offer.sdp, CallFixture.offerSDP)
        let bobSession = await bobCalls.activeSession
        XCTAssertEqual(bobSession?.callId, session.callId)
        XCTAssertEqual(bobSession?.direction, .incoming)
        let bobChat = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        XCTAssertTrue(try bob.messages.snapshot(conversationID: bobChat).messages.isEmpty, "a call wrote a row")

        // Bob accepts (his answer), then trickles two candidates.
        await bobCalls.accept(callId: session.callId)
        for index in 1 ... 2 {
            let ice = try XCTUnwrap(CallContent(callId: session.callId, type: .ice, candidates: [
                CallFixture.candidate(index),
            ]))
            try await bob.sender.sendCall(ice, to: alice.aci)
        }
        let back = try CallFixture.envelopes(from: bob, to: alice)
        XCTAssertEqual(back.count, 3)
        XCTAssertEqual(Set(back.map(\.type)), ["call"])
        for envelope in back {
            _ = try await alice.processor.process(envelope)
        }
        await fulfillment(of: [ringback.stopped], timeout: 5)
        XCTAssertTrue(ringback.live.isEmpty, "the Signal-encrypted answer did not stop ringback")
        XCTAssertEqual(ringback.stops, [session.callId])

        let alicePeer = try XCTUnwrap(aliceMedia.peers.first)
        XCTAssertEqual(aliceMedia.peers.count, 1)
        XCTAssertEqual(Self.remoteSteps(of: alicePeer), [
            .setRemoteDescription(CallFixture.answerSDP, isOffer: false),
            .addCandidate(CallFixture.candidate(1)),
            .addCandidate(CallFixture.candidate(2)),
        ])
        try assertRelaySeesNoPlaintext(between: alice, and: bob)
    }

    /// MSGR-8.4-IOS AC1: Video call goes through the SAME production path — the offer, Bob's answer and the trickled
    /// candidates are `call` ciphertext through the two real Signal sessions, every step decrypts with `video: true`,
    /// and both sides' peer connections are configured for video (the WebRTC conformer adds its camera track there).
    func testAVideoCallsOfferAnswerAndCandidatesCarryVideoOverTheSameEncryptedPath() async throws {
        let (alice, bob) = try await pair()
        let aliceMedia = FakePeerFactory()
        let bobMedia = FakePeerFactory()
        let aliceCamera = ScriptedCamera(true)
        let bobCamera = ScriptedCamera(true)
        let (aliceCalls, aliceReceived) = await CallFixture.coordinator(
            for: alice,
            peers: aliceMedia,
            camera: aliceCamera
        )
        let (bobCalls, bobReceived) = await CallFixture.coordinator(for: bob, peers: bobMedia, camera: bobCamera)

        let session = try await aliceCalls.startVideoCall(peerAci: bob.aci)
        XCTAssertTrue(session.video)
        XCTAssertEqual(aliceCamera.asks, 1, "camera access was not asked in context")
        XCTAssertEqual(try alice.batches(to: bob.aci).last?.messages.map(\.type), ["call"])

        _ = try await bob.processor.process(XCTUnwrap(CallFixture.envelopes(from: alice, to: bob).last))
        let offer = try XCTUnwrap(bobReceived.signals.last?.content)
        XCTAssertEqual(offer.type, .offer)
        XCTAssertTrue(offer.video, "the encrypted offer did not carry video=true")
        XCTAssertEqual(bobCamera.asks, 0, "a ringing call asked for the camera before Accept")

        await bobCalls.accept(callId: session.callId)
        XCTAssertEqual(bobCamera.asks, 1)
        let ice = try XCTUnwrap(CallContent(
            callId: session.callId,
            type: .ice,
            candidates: [CallFixture.candidate(1)],
            video: true
        ))
        try await bob.sender.sendCall(ice, to: alice.aci)
        for envelope in try CallFixture.envelopes(from: bob, to: alice) {
            _ = try await alice.processor.process(envelope)
        }

        XCTAssertEqual(aliceReceived.signals.map(\.content.type), [.answer, .ice])
        XCTAssertTrue(aliceReceived.signals.allSatisfy(\.content.video), "an answer / ICE step lost the video flag")
        let alicePeer = try XCTUnwrap(aliceMedia.peers.first)
        let bobPeer = try XCTUnwrap(bobMedia.peers.first)
        XCTAssertTrue(alicePeer.configuration.video && bobPeer.configuration.video)
        XCTAssertEqual(Self.remoteSteps(of: alicePeer), [
            .setRemoteDescription(CallFixture.answerSDP, isOffer: false),
            .addCandidate(CallFixture.candidate(1)),
        ])
        XCTAssertTrue(alicePeer.calls.contains(.setVideoEnabled(true)), "Alice's camera track was never enabled")
        XCTAssertTrue(bobPeer.calls.contains(.setVideoEnabled(true)), "Bob's camera track was never enabled")
        try assertRelaySeesNoPlaintext(between: alice, and: bob)
    }

    /// What the peer's remote side set on `peer`: remote descriptions and added candidates, in order.
    private static func remoteSteps(of peer: FakePeerConnection) -> [FakePeerConnection.Call] {
        peer.calls.filter { call in
            switch call {
            case .setRemoteDescription, .addCandidate: true
            default: false
            }
        }
    }

    /// Nothing the relay saw, either way, holds the SDP, its fingerprint or a candidate in plaintext.
    private func assertRelaySeesNoPlaintext(between alice: MessagingParty, and bob: MessagingParty) throws {
        for needle in ["v=0", "fingerprint", "OF:FE:R0", "AN:SW:ER", "candidate:", "203.0.113."] {
            XCTAssertFalse(try CallFixture.relayCanSee(needle, from: alice, to: bob), "relay saw \(needle)")
            XCTAssertFalse(try CallFixture.relayCanSee(needle, from: bob, to: alice), "relay saw \(needle)")
        }
    }

    func testASecondOfferGetsExactlyOneBusyAndAMatchingHangupEndsTheActiveCall() async throws {
        let (alice, bob) = try await pair()
        let root = try XCTUnwrap(directory)
        let carol = try MessagingFixture.party("carol", in: root)
        try await MessagingFixture.connect(carol, to: alice, upload: MessagingFixture.publish(alice))
        alice.server.on(alice.putMessages(to: carol.aci), ProtocolFixture.accepted)
        _ = try carol.conversations.openOrCreateDirectConversation(aci: alice.aci)
        _ = try alice.conversations.openOrCreateDirectConversation(aci: carol.aci)
        let aliceMedia = FakePeerFactory()
        let (aliceCalls, _) = await CallFixture.coordinator(for: alice, peers: aliceMedia)
        let carolReceived = RecordingCallHandler()
        await carol.processor.setCallHandler(carolReceived)
        var events = await aliceCalls.events().makeAsyncIterator()

        let active = try await aliceCalls.startVoiceCall(peerAci: bob.aci)
        let placed = try await CallFixture.next(&events, "the outgoing call")
        XCTAssertEqual(placed, .outgoing(active))
        let alicePeer = try XCTUnwrap(aliceMedia.peers.first)
        let before = alicePeer.calls

        // Carol calls Alice mid-call, and her offer is redelivered under a new envelope.
        let carolCall = UUID().uuidString.lowercased()
        let carolOffer = try XCTUnwrap(CallContent(callId: carolCall, type: .offer, sdp: CallFixture.offerSDP))
        try await carol.sender.sendCall(carolOffer, to: alice.aci)
        try await carol.sender.sendCall(carolOffer, to: alice.aci)
        for envelope in try CallFixture.envelopes(from: carol, to: alice) {
            _ = try await alice.processor.process(envelope)
        }

        // Exactly one busy, for Carol's call id; the active call is untouched.
        let busyEnvelopes = try CallFixture.envelopes(from: alice, to: carol)
        XCTAssertEqual(busyEnvelopes.count, 1, "busy must be sent exactly once")
        _ = try await carol.processor.process(XCTUnwrap(busyEnvelopes.first))
        XCTAssertEqual(carolReceived.signals.map(\.content.type), [.busy])
        XCTAssertEqual(carolReceived.signals.first?.content.callId, carolCall)
        XCTAssertEqual(alicePeer.calls, before, "the busy reply touched the active call's peer")
        XCTAssertEqual(aliceMedia.peers.count, 1, "the second offer started media")
        let stillActive = await aliceCalls.activeSession
        XCTAssertEqual(stillActive, active)

        // Bob hangs up the active call: Alice's media is released and the call ends.
        let bobReceived = RecordingCallHandler()
        await bob.processor.setCallHandler(bobReceived)
        _ = try await bob.processor.process(XCTUnwrap(CallFixture.envelopes(from: alice, to: bob).last))
        let hangup = try XCTUnwrap(CallContent(callId: active.callId, type: .hangup))
        try await bob.sender.sendCall(hangup, to: alice.aci)
        _ = try await alice.processor.process(XCTUnwrap(CallFixture.envelopes(from: bob, to: alice).last))

        XCTAssertEqual(alicePeer.calls.last, .close)
        let ended = await aliceCalls.activeSession
        XCTAssertNil(ended)
        let end = try await CallFixture.next(&events, "the end of the active call")
        XCTAssertEqual(end, .ended(callId: active.callId, .hangup))
    }

    func testNoCallIsSignaledToAPendingRequestOrABlockedPeer() async throws {
        let (alice, bob) = try await pair()
        let aliceChat = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        try alice.conversations.setBlocked(true, conversationID: aliceChat)
        let aliceMedia = FakePeerFactory()
        let (aliceCalls, _) = await CallFixture.coordinator(for: alice, peers: aliceMedia)

        do {
            try await aliceCalls.startVoiceCall(peerAci: bob.aci)
            XCTFail("a call was placed to a blocked peer")
        } catch {
            XCTAssertEqual(error, .notAllowed)
        }
        let content = try XCTUnwrap(CallContent(callId: UUID().uuidString, type: .hangup))
        do {
            try await alice.sender.sendCall(content, to: bob.aci)
            XCTFail("a call step reached a blocked peer")
        } catch {
            XCTAssertEqual(error, .conversationNotAccepted)
        }
        XCTAssertTrue(try alice.batches(to: bob.aci).isEmpty)
        XCTAssertTrue(aliceMedia.peers.isEmpty)
        XCTAssertTrue(alice.server.requests(CallFixture.turnRoute).isEmpty)
    }

    func testAnOfferFromABlockedSenderIsRecordedButNeverRings() async throws {
        let (alice, bob) = try await pair()
        let bobChat = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        let offer = try XCTUnwrap(CallContent(
            callId: UUID().uuidString,
            type: .offer,
            sdp: CallFixture.offerSDP
        ))
        try await alice.sender.sendCall(offer, to: bob.aci)
        try bob.conversations.setBlocked(true, conversationID: bobChat)
        let bobReceived = RecordingCallHandler()
        await bob.processor.setCallHandler(bobReceived)

        let outcome = try await bob.processor.process(XCTUnwrap(CallFixture.envelopes(from: alice, to: bob).last))

        XCTAssertEqual(outcome, .droppedFromBlocked)
        XCTAssertTrue(bobReceived.signals.isEmpty)
    }
}
