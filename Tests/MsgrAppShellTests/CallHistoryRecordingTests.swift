import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-8.8-IOS AC1 / AC2 / AC3 through the PRODUCTION call lifecycle into the encrypted store: Alice seals real
/// `call` steps through her LibSignalClient session, Bob's production receive path (`DeliveryModel.handlePush` →
/// `GET /messages` → `EnvelopeProcessor` → the ONE `CallCoordinator`) handles them, and the `CallHistoryRecorder`
/// registered on that coordinator writes `call_history` and the conversation's missed-call rows. Bob's own actions go
/// through the coordinator's user entry points (`accept`, `hangup`, `startVoiceCall`) — no test writes to the store.
/// Each wait is on the stored effect itself (bounded), never a fixed sleep.
@MainActor
final class CallHistoryRecordingTests: XCTestCase {
    /// Alice's trusted name on Bob's device: the username he looked her up by (the conversation title).
    private let aliceName = "alice.42"

    private func makeFixture() async throws -> VoIPPushFixture {
        let fixture = try await VoIPPushFixture()
        let username = try XCTUnwrap(Username(aliceName))
        try PeerProfileStore(database: fixture.bob.database).rememberUsername(aci: fixture.aliceAci, username: username)
        XCTAssertEqual(try fixture.messages.directConversationSummary(aci: fixture.aliceAci)?.title, aliceName)
        return fixture
    }

    /// Waits until the recorder applied every event the coordinator published so far (`collected` subscribed before
    /// any) and `published` holds — the recorder's own progress, never a sleep.
    private func waitForRecorder(
        _ fixture: VoIPPushFixture,
        _ collected: CallEventCollector,
        _ what: String,
        until published: @escaping @Sendable ([CallEvent]) -> Bool
    ) async throws {
        try await waitForHistory(what) {
            let events = collected.events
            let handled = await fixture.history.eventsHandled
            return published(events) && handled >= events.count
        }
    }

    /// Delivers `envelopes` to Bob through his production pull, until Bob acked every one of them (the stub's
    /// `GET /messages` queue answers an earlier page once more before a newly served one; that replay is a duplicate
    /// guid, recorded and acked without reaching the coordinator again). Bounded at three pulls.
    private func deliver(_ fixture: VoIPPushFixture, _ envelopes: [IncomingEnvelope]) async throws {
        try fixture.serve(envelopes)
        for _ in 0 ..< 3 {
            _ = try await fixture.delivery.handlePush()
            let acked = envelopes.allSatisfy { envelope in
                !fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").isEmpty
            }
            if acked {
                return
            }
        }
        XCTFail("Bob never acked the delivered envelopes")
    }

    private func conversationID(_ fixture: VoIPPushFixture) throws -> String {
        try XCTUnwrap(try fixture.messages.directConversationSummary(aci: fixture.aliceAci)).id
    }

    private func missedRows(_ fixture: VoIPPushFixture) throws -> [ConversationMessage] {
        try fixture.messages.snapshot(conversationID: conversationID(fixture)).messages.filter {
            $0.systemType == .missedVoiceCall || $0.systemType == .missedVideoCall
        }
    }

    private func entry(_ fixture: VoIPPushFixture, _ callId: String) throws -> CallHistoryEntry? {
        try fixture.messages.callHistory().first { $0.id == callId }
    }

    // MARK: AC1 — stale offer (the age boundary) and hangup while ringing (the explicit stop)

    func testStaleOfferInsertsExactlyOneMissedRow() async throws {
        let fixture = try await makeFixture()
        defer { fixture.bob.remove() }
        let (callId, envelope) = try await fixture.sealedOffer(age: 61)

        try await deliver(fixture, [envelope])
        try await waitForHistory("the missed call") { try self.entry(fixture, callId) != nil }

        let entry = try XCTUnwrap(try entry(fixture, callId))
        XCTAssertEqual(entry.outcome, .missed)
        XCTAssertEqual(entry.direction, .incoming)
        XCTAssertFalse(entry.video)
        XCTAssertEqual(entry.startedAt, envelope.timestamp, "a stale offer is dated when it was offered")
        XCTAssertEqual(entry.title, aliceName)
        XCTAssertEqual(try fixture.messages.callHistory().count, 1)
        let rows = try missedRows(fixture)
        XCTAssertEqual(rows.map(\.systemType), [.missedVoiceCall], "not exactly one missed row in the conversation")
        XCTAssertEqual(rows.first?.timestamp, envelope.timestamp)
    }

    func testHangupWhileRingingIsOneMissedRowAndTheTrailingEndedNeverOverwritesIt() async throws {
        let fixture = try await makeFixture()
        defer { fixture.bob.remove() }
        let callId = UUID().uuidString.lowercased()
        let offer = try XCTUnwrap(CallContent(callId: callId, type: .offer, sdp: "v=0\r\na=fingerprint:x", video: true))
        let ringing = try await fixture.sealed(offer, age: 1)
        try await deliver(fixture, [ringing])
        let session = await fixture.coordinator.activeSession
        XCTAssertEqual(session?.callId, callId, "the fresh video offer did not ring")

        let hangup = try await fixture.sealed(XCTUnwrap(CallContent(callId: callId, type: .hangup, video: true)))
        try await deliver(fixture, [hangup])
        try await waitForHistory("the missed video call") {
            try self.entry(fixture, callId)?.outcome == .missed && !self.missedRows(fixture).isEmpty
        }
        // `.ended` (published first) and `.missed` were both applied once the recorder reached them.
        try await waitForHistory("both events applied") { await fixture.history.eventsHandled >= 3 }

        let entry = try XCTUnwrap(try entry(fixture, callId))
        XCTAssertEqual(entry.outcome, .missed, "the trailing .ended replaced the missed call")
        XCTAssertTrue(entry.video)
        XCTAssertEqual(entry.startedAt, ringing.timestamp)
        XCTAssertNotNil(entry.endedAt)
        XCTAssertEqual(try missedRows(fixture).map(\.systemType), [.missedVideoCall])
        XCTAssertEqual(try fixture.messages.callHistory().count, 1)
    }

    /// An incoming call nobody answered: it rang here until the CALLER's ring timer expired (`hangup` with reason
    /// `timeout`) — the timer path, distinct from the caller's explicit stop above. One missed row on each surface.
    func testAnIncomingCallUnansweredUntilTheCallersTimerExpiredIsOneMissedRow() async throws {
        let fixture = try await makeFixture()
        defer { fixture.bob.remove() }
        let callId = UUID().uuidString.lowercased()
        let offer = try XCTUnwrap(CallContent(callId: callId, type: .offer, sdp: "v=0"))
        let ringing = try await fixture.sealed(offer, age: 1)
        try await deliver(fixture, [ringing])
        let session = await fixture.coordinator.activeSession
        XCTAssertEqual(session?.callId, callId, "the fresh voice offer did not ring")

        let timeout = try XCTUnwrap(CallContent(
            callId: callId,
            type: .hangup,
            reason: CallEndReasonWire.timeout.rawValue
        ))
        try await deliver(fixture, [fixture.sealed(timeout)])
        try await waitForHistory("the unanswered incoming call") {
            try self.entry(fixture, callId)?.outcome == .missed && !self.missedRows(fixture).isEmpty
        }
        try await waitForHistory("both events applied") { await fixture.history.eventsHandled >= 3 }

        let entry = try XCTUnwrap(try entry(fixture, callId))
        XCTAssertEqual(entry.outcome, .missed, "an unanswered incoming call is not a missed call")
        XCTAssertEqual(entry.direction, .incoming)
        XCTAssertFalse(entry.video)
        XCTAssertNil(entry.connectedAt)
        XCTAssertEqual(entry.startedAt, ringing.timestamp)
        XCTAssertEqual(entry.title, aliceName)
        XCTAssertEqual(try missedRows(fixture).map(\.systemType), [.missedVoiceCall])
        XCTAssertEqual(try fixture.messages.callHistory().count, 1)
    }

    // MARK: AC1 — replay

    /// The same callId again: in a new envelope (the coordinator dedups), then after a relaunch (a new coordinator
    /// that never saw it — only the store's callId key dedups).
    func testReplayedCallIdCreatesNoDuplicateAnywhere() async throws {
        let fixture = try await makeFixture()
        defer { fixture.bob.remove() }
        let callId = UUID().uuidString.lowercased()
        let offer = try XCTUnwrap(CallContent(callId: callId, type: .offer, sdp: "v=0"))
        let first = try await fixture.sealed(offer, age: 61)
        try await deliver(fixture, [first])
        try await waitForHistory("the missed call") { try self.entry(fixture, callId) != nil }

        let redelivered = try await fixture.sealed(offer, age: 61)
        XCTAssertNotEqual(redelivered.guid, first.guid)
        try await deliver(fixture, [redelivered])
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(redelivered.guid)").count, 1)

        // Relaunch: a fresh coordinator + recorder over the same store receive the same call step again.
        let clock = fixture.clock
        let recording = CallHistoryRecorder.make(store: { fixture.messages }, now: { clock.now })
        let relaunched = CallCoordinator(
            signaling: RecordingCallSignaling(),
            peers: InertCallPeers(),
            configuration: { video in
                PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
            },
            camera: GrantedCallCamera(),
            clock: PreKeyClock { clock.now },
            observers: [recording.observer]
        )
        await relaunched.receive(IncomingCallSignal(
            sourceAci: fixture.aliceAci,
            sourceDeviceId: 1,
            serverTimestamp: first.timestamp,
            content: offer
        ))
        try await waitForHistory("the relaunched recorder applied the replay") {
            await recording.recorder.eventsHandled >= 1
        }

        XCTAssertEqual(try fixture.messages.callHistory().map(\.id), [callId], "a duplicate Calls-tab row")
        XCTAssertEqual(try missedRows(fixture).count, 1, "a duplicate conversation row")
    }

    // MARK: AC1 / AC2 — unanswered outgoing: the timer expiry and the explicit stop are distinct paths

    /// Bob calls Alice; her side's ring timer expires (`hangup` with reason `timeout`): unanswered, never missed.
    func testAnOutgoingCallWhoseRingTimerExpiredIsUnanswered() async throws {
        let fixture = try await makeFixture()
        defer { fixture.bob.remove() }
        try await establishBobsSession(fixture)
        let session = try await fixture.coordinator.startVoiceCall(peerAci: fixture.aliceAci)

        let timeout = try XCTUnwrap(CallContent(
            callId: session.callId,
            type: .hangup,
            reason: CallEndReasonWire.timeout.rawValue
        ))
        try await deliver(fixture, [fixture.sealed(timeout)])
        try await waitForHistory("the unanswered call") { try self.entry(fixture, session.callId) != nil }

        let entry = try XCTUnwrap(try entry(fixture, session.callId))
        XCTAssertEqual(entry.outcome, .unanswered)
        XCTAssertEqual(entry.direction, .outgoing)
        XCTAssertNil(entry.connectedAt)
        XCTAssertEqual(try missedRows(fixture).count, 1, "only the session-setting stale offer is a missed row")
    }

    /// Bob calls Alice and ends it himself before she answers: unanswered as well, through the explicit stop.
    func testAnOutgoingCallEndedBeforeItConnectedIsUnanswered() async throws {
        let fixture = try await makeFixture()
        defer { fixture.bob.remove() }
        try await establishBobsSession(fixture)
        let session = try await fixture.coordinator.startVoiceCall(peerAci: fixture.aliceAci)

        await fixture.coordinator.hangup(callId: session.callId)
        try await waitForHistory("the cancelled call") { try self.entry(fixture, session.callId) != nil }

        XCTAssertEqual(try entry(fixture, session.callId)?.outcome, .unanswered)
    }

    // MARK: AC2 — a completed call keeps peer, direction, timestamps and outcome, and no SDP / ICE

    func testACompletedCallRetainsPeerDirectionTimestampsAndOutcomeWithoutSDPOrICE() async throws {
        let fixture = try await makeFixture()
        defer { fixture.bob.remove() }
        let collected = await CallEventCollector.start(fixture.coordinator)
        let (callId, envelope) = try await fixture.sealedOffer(age: 0)
        try await deliver(fixture, [envelope])
        try await waitForRecorder(fixture, collected, "the ringing call recorded") { events in
            events.contains(where: Self.isIncoming)
        }
        let rang = fixture.clock.milliseconds

        fixture.clock.advance(seconds: 3)
        await fixture.coordinator.accept(callId: callId)
        fixture.peers.emit(.state(.connected))
        try await waitForRecorder(fixture, collected, "connected") { events in
            events.contains(.phase(callId: callId, .connected))
        }
        let connected = fixture.clock.milliseconds
        fixture.clock.advance(seconds: 146)
        await fixture.coordinator.hangup(callId: callId)
        try await waitForHistory("the completed call") { try self.entry(fixture, callId) != nil }

        let entry = try XCTUnwrap(try entry(fixture, callId))
        XCTAssertEqual(entry.outcome, .completed)
        XCTAssertEqual(entry.direction, .incoming)
        XCTAssertFalse(entry.video)
        XCTAssertEqual(entry.title, aliceName)
        XCTAssertEqual(entry.startedAt, rang)
        XCTAssertEqual(entry.connectedAt, connected)
        XCTAssertEqual(entry.endedAt, connected + 146_000)
        XCTAssertEqual(try missedRows(fixture).count, 0, "a completed call added a conversation row")
        let history = try fixture.messages.callHistory()
        let conversation = try fixture.messages.snapshot(conversationID: conversationID(fixture))
        let stored = String(describing: history) + String(describing: conversation)
        for marker in ["v=0", "a=fingerprint", "candidate:"] {
            XCTAssertFalse(stored.contains(marker), "call history holds SDP / ICE (\(marker))")
        }
        XCTAssertEqual(CallHistoryPresenter.detail(for: entry), "Incoming voice call · 2:26")
    }

    // MARK: Helpers

    func testPlaybackNotificationsDoNotDuplicateHistoryOrChangeTheOutcome() async throws {
        let fixture = try await makeFixture()
        defer { fixture.bob.remove() }
        let session = CallSession(
            callId: UUID().uuidString.lowercased(), peerAci: fixture.aliceAci, direction: .outgoing, video: false
        )
        await fixture.history.handle(.outgoing(session))
        for playing in [true, false, true, false] {
            await fixture.history.handle(.ringback(callId: session.callId, playing))
        }
        XCTAssertTrue(try fixture.messages.callHistory().isEmpty)
        await fixture.history.handle(.ended(callId: session.callId, .timeout))
        await fixture.history.handle(.ringback(callId: session.callId, true))
        await fixture.history.handle(.ended(callId: session.callId, .timeout))
        let entries = try fixture.messages.callHistory()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.outcome, .unanswered)
    }

    private nonisolated static func isIncoming(_ event: CallEvent) -> Bool {
        guard case .incoming = event else { return false }
        return true
    }

    /// A stale offer from Alice gives Bob her Signal session (so he can call her) and one missed row.
    private func establishBobsSession(_ fixture: VoIPPushFixture) async throws {
        let (callId, envelope) = try await fixture.sealedOffer(age: 61)
        try await deliver(fixture, [envelope])
        try await waitForHistory("the session-setting missed call") { try self.entry(fixture, callId) != nil }
    }

    /// Waits for `condition` on the stored effect, bounded at 5 s (never a fixed sleep before asserting).
    private func waitForHistory(_ what: String, _ condition: @MainActor () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while try await !condition() {
            guard Date() < deadline else {
                return XCTFail("timed out waiting for \(what)")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
