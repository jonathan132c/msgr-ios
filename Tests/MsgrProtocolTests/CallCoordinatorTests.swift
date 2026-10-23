import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// Records the call steps the coordinator sends instead of encrypting them (the signaling round trip itself is
/// `CallRoundTripTests`); every peer is allowed unless listed in `refused`.
private final class RecordingSignaling: CallSignaling, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(content: CallContent, aci: String)] = []
    let refused: Set<String>

    init(refused: Set<String> = []) {
        self.refused = refused
    }

    var sent: [(content: CallContent, aci: String)] {
        lock.withLock { recorded }
    }

    func sendCall(_ call: CallContent, to aci: String) async throws(MessageSendFailure) {
        lock.withLock { recorded.append((call, aci)) }
    }

    func allowsCall(with aci: String) async -> Bool {
        !refused.contains(aci)
    }
}

/// MSGR-8.3-IOS AC-b, AC-e and the coordinator's own rules, over a recording signaling seam and fake media.
final class CallCoordinatorTests: XCTestCase {
    private let peer = "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21"
    private let stranger = "7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d"
    private let turn = TurnCredentials(
        username: "1800003600:a",
        password: "c2VjcmV0",
        uris: CallFixture.turnURIs,
        ttl: 3600
    )

    private func coordinator(
        signaling: RecordingSignaling = RecordingSignaling(),
        media: FakePeerFactory = FakePeerFactory(),
        alwaysRelay: Bool = false,
        clock: TestClock = TestClock()
    ) -> CallCoordinator {
        let turn = turn
        return CallCoordinator(
            signaling: signaling,
            peers: media,
            configuration: { video in
                PeerConnectionConfiguration.make(turn: turn, alwaysRelay: alwaysRelay, video: video)
            },
            camera: ScriptedCamera(true),
            clock: PreKeyClock { clock.now }
        )
    }

    private func offer(at milliseconds: Int64) throws -> IncomingCallSignal {
        let callId = UUID().uuidString.lowercased()
        return try IncomingCallSignal(
            sourceAci: peer,
            sourceDeviceId: 1,
            serverTimestamp: milliseconds,
            content: XCTUnwrap(CallContent(callId: callId, type: .offer, sdp: CallFixture.offerSDP))
        )
    }

    // MARK: AC-b

    func testAlwaysRelayForcesTheRelayPolicyWithEveryTurnURI() {
        let relayed = PeerConnectionConfiguration.make(turn: turn, alwaysRelay: true, video: false)
        XCTAssertEqual(relayed.iceTransportPolicy, .relay)
        XCTAssertEqual(relayed.iceServers.flatMap(\.uris), CallFixture.turnURIs)
        XCTAssertEqual(relayed.iceServers.first?.username, turn.username)
        XCTAssertEqual(relayed.iceServers.first?.credential, turn.password)

        let open = PeerConnectionConfiguration.make(turn: turn, alwaysRelay: false, video: false)
        XCTAssertEqual(open.iceTransportPolicy, .all)
        XCTAssertEqual(open.iceServers.flatMap(\.uris), CallFixture.turnURIs)
        XCTAssertFalse("\(open.iceServers)".contains(turn.password), "a description leaked the TURN password")
    }

    func testThePeerConnectionIsBuiltWithThePolicyReadWhenTheCallStarts() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: DeviceCredential(aci: "a", deviceId: 1, password: "p"))
        server.on(CallFixture.turnRoute, .json(200, CallFixture.turnJSON))
        let relay = RelaySwitch()
        let media = FakePeerFactory()
        let calls = CallCoordinator(
            signaling: RecordingSignaling(),
            peers: media,
            configuration: CallCoordinator.configurationSource(
                turn: TurnCredentialCache(client: server.client),
                alwaysRelay: { relay.isOn }
            ),
            camera: ScriptedCamera(true)
        )

        relay.isOn = true
        let first = try await calls.startVoiceCall(peerAci: peer)
        await calls.hangup(callId: first.callId)
        relay.isOn = false
        try await calls.startVoiceCall(peerAci: peer)

        XCTAssertEqual(media.peers.map(\.configuration.iceTransportPolicy), [.relay, .all])
        XCTAssertEqual(media.peers.first?.configuration.iceServers.flatMap(\.uris), CallFixture.turnURIs)
        XCTAssertEqual(server.requests(CallFixture.turnRoute).count, 1, "the second call reused the credentials")
    }

    // MARK: AC-e

    func testAStaleOfferStartsNoMediaAndIsMissedOnce() async throws {
        let clock = TestClock()
        let media = FakePeerFactory()
        let signaling = RecordingSignaling()
        let calls = coordinator(signaling: signaling, media: media, clock: clock)
        var events = await calls.events().makeAsyncIterator()
        let stale = try offer(at: clock.milliseconds - 61000)

        await calls.receive(stale)
        await calls.receive(stale)
        // A later, distinct stale offer marks the end of what the first two published.
        let marker = try offer(at: clock.milliseconds - 120_000)
        await calls.receive(marker)

        let first = try await CallFixture.next(&events, "the missed call")
        // MSGR-8.8-IOS: the event carries the offer's media kind and relay timestamp for call history.
        XCTAssertEqual(
            first,
            .missed(callId: stale.content.callId, peerAci: peer, video: false, offeredAt: stale.serverTimestamp)
        )
        let second = try await CallFixture.next(&events, "the marker")
        XCTAssertEqual(
            second,
            .missed(callId: marker.content.callId, peerAci: peer, video: false, offeredAt: marker.serverTimestamp),
            "the stale offer was missed twice"
        )
        XCTAssertTrue(media.peers.isEmpty, "a stale offer started media")
        XCTAssertTrue(signaling.sent.isEmpty)
        let active = await calls.activeSession
        XCTAssertNil(active, "a stale offer was presented")
    }

    func testAnOfferJustInsideSixtySecondsRings() async throws {
        let clock = TestClock()
        let calls = coordinator(clock: clock)
        let fresh = try offer(at: clock.milliseconds - 60000)

        await calls.receive(fresh)

        let session = await calls.activeSession
        let expected = CallSession(callId: fresh.content.callId, peerAci: peer, direction: .incoming, video: false)
        XCTAssertEqual(session, expected)
    }

    // MARK: Coordinator rules

    func testAnOfferFromAPeerWhoMayNotCallNeverRings() async throws {
        let clock = TestClock()
        let media = FakePeerFactory()
        let calls = coordinator(signaling: RecordingSignaling(refused: [peer]), media: media, clock: clock)
        let incoming = try offer(at: clock.milliseconds)

        await calls.receive(incoming)

        let session = await calls.activeSession
        XCTAssertNil(session)
        XCTAssertTrue(media.peers.isEmpty)
    }

    func testAcceptAnswersAndTheSelectedPairDecidesRelayedOrDirect() async throws {
        let clock = TestClock()
        let media = FakePeerFactory()
        let signaling = RecordingSignaling()
        let calls = coordinator(signaling: signaling, media: media, clock: clock)
        var events = await calls.events().makeAsyncIterator()
        let incoming = try offer(at: clock.milliseconds)
        let callId = incoming.content.callId

        await calls.receive(incoming)
        let rang = try await CallFixture.next(&events, "the incoming call")
        XCTAssertEqual(rang, .incoming(CallSession(callId: callId, peerAci: peer, direction: .incoming, video: false)))
        await calls.accept(callId: callId)

        let connection = try XCTUnwrap(media.peers.first)
        XCTAssertEqual(connection.calls, [
            .setAudioEnabled(true), .setRemoteDescription(CallFixture.offerSDP, isOffer: true), .createAnswer,
        ])
        XCTAssertEqual(signaling.sent.map(\.content.type), [.answer])
        XCTAssertEqual(signaling.sent.first?.content.sdp, CallFixture.answerSDP)

        connection.emit(.selectedCandidatePair(localType: "relay", remoteType: "host"))
        connection.emit(.selectedCandidatePair(localType: "host", remoteType: "srflx"))
        var transports: [CallTransportState] = []
        while transports.count < 2 {
            if case let .transport(id, state) = try await CallFixture.next(&events, "the selected pair"), id == callId {
                transports.append(state)
            }
        }
        XCTAssertEqual(transports, [.relayed, .direct])
    }

    func testLocalCandidatesWaitForTheOfferAndMuteReachesTheAudioTrack() async throws {
        let signaling = RecordingSignaling()
        let media = FakePeerFactory()
        let calls = coordinator(signaling: signaling, media: media)
        var events = await calls.events().makeAsyncIterator()

        let session = try await calls.startVoiceCall(peerAci: peer)
        XCTAssertEqual(signaling.sent.map(\.content.type), [.offer])
        let connection = try XCTUnwrap(media.peers.first)
        connection.emit(.localCandidate(CallFixture.candidate(7)))
        connection.emit(.state(.connected))
        while try await CallFixture.next(&events, "connected") != .phase(callId: session.callId, .connected) {}
        XCTAssertEqual(signaling.sent.map(\.content.type), [.offer, .ice])
        XCTAssertEqual(signaling.sent.last?.content.candidates, [CallFixture.candidate(7)])

        await calls.setMuted(true, callId: session.callId)
        await calls.setMuted(false, callId: session.callId)
        XCTAssertEqual(connection.calls.suffix(2), [.setAudioEnabled(false), .setAudioEnabled(true)])

        await calls.hangup(callId: session.callId)
        XCTAssertEqual(connection.calls.last, .close)
        XCTAssertEqual(signaling.sent.last?.content.type, .hangup)
        XCTAssertEqual(signaling.sent.last?.content.callId, session.callId)
    }

    func testStepsForAnotherCallIdOrPeerAreIgnored() async throws {
        let signaling = RecordingSignaling()
        let media = FakePeerFactory()
        let calls = coordinator(signaling: signaling, media: media)
        let session = try await calls.startVoiceCall(peerAci: peer)
        let connection = try XCTUnwrap(media.peers.first)
        let before = connection.calls

        let wrongCall = try XCTUnwrap(CallContent(callId: UUID().uuidString, type: .hangup))
        await calls.receive(IncomingCallSignal(
            sourceAci: peer,
            sourceDeviceId: 1,
            serverTimestamp: 0,
            content: wrongCall
        ))
        let wrongPeer = try XCTUnwrap(CallContent(callId: session.callId, type: .hangup))
        await calls.receive(IncomingCallSignal(
            sourceAci: stranger,
            sourceDeviceId: 1,
            serverTimestamp: 0,
            content: wrongPeer
        ))

        XCTAssertEqual(connection.calls, before)
        let active = await calls.activeSession
        XCTAssertEqual(active, session)
    }

    func testAPeerThatIsBusyEndsTheOutgoingCall() async throws {
        let media = FakePeerFactory()
        let calls = coordinator(media: media)
        var events = await calls.events().makeAsyncIterator()
        let session = try await calls.startVoiceCall(peerAci: peer)
        _ = try await CallFixture.next(&events, "the outgoing call")

        let busy = try XCTUnwrap(CallContent(callId: session.callId, type: .busy))
        await calls.receive(IncomingCallSignal(sourceAci: peer, sourceDeviceId: 1, serverTimestamp: 0, content: busy))

        let ended = try await CallFixture.next(&events, "busy")
        XCTAssertEqual(ended, .ended(callId: session.callId, .busy))
        XCTAssertEqual(media.peers.first?.calls.last, .close)
    }

    func testOneCallAtATime() async throws {
        let calls = coordinator()
        try await calls.startVoiceCall(peerAci: peer)
        do {
            try await calls.startVoiceCall(peerAci: stranger)
            XCTFail("a second call was placed")
        } catch {
            XCTAssertEqual(error, .callInProgress)
        }
    }
}

/// The Always relay calls switch, flipped between calls.
private final class RelaySwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
