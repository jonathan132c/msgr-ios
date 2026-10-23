import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-8.8-IOS: the store contract of call history — `recordCall` writes the history row and a missed call's
/// conversation row in ONE transaction, deduplicates by callId in both, lets missed win over declined and nothing
/// overwrite anything else, records only peers a call could ring from, and reads rows named by the conversation title.
/// (The production-lifecycle proof is `CallHistoryRecordingTests`; this suite pins the store on its own.)
final class MessageStoreCallHistoryTests: XCTestCase {
    private let peer = "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21"
    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
    }

    /// The database is deliberately not closed: the observation test's stream may still read it.
    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func store(title: String? = "Mara Okafor", pending: Bool = false) throws -> MessageStore {
        let database = try XCTUnwrap(database)
        try ConversationStore(database: database).insertConversation(
            NewConversation(id: "mara", kind: .direct, title: title, recipientAci: peer, isMessageRequest: pending)
        )
        return MessageStore(database: database)
    }

    private func missed(_ callId: String = "call-1", video: Bool = false) -> CallHistoryRecord {
        CallHistoryRecord(
            callId: callId,
            peerAci: peer,
            direction: .incoming,
            video: video,
            startedAt: 1_800_000_000_000,
            outcome: .missed
        )
    }

    private func count(_ sql: String) throws -> Int {
        try Fixture.count(XCTUnwrap(database), sql, [])
    }

    func testAMissedCallIsOneHistoryRowAndOneConversationRowInTheSameTransaction() throws {
        let messages = try store()

        XCTAssertEqual(try messages.recordCall(missed(video: true)), .recorded)

        XCTAssertEqual(try count("SELECT count(*) FROM call_history WHERE outcome = 'missed'"), 1)
        let rows = try messages.snapshot(conversationID: "mara").messages
        XCTAssertEqual(rows.map(\.systemType), [.missedVideoCall])
        XCTAssertEqual(rows.first?.body, "Missed video call")
        XCTAssertEqual(rows.first?.timestamp, 1_800_000_000_000)
        let linked = try Fixture.count(
            XCTUnwrap(database),
            "SELECT count(*) FROM call_history h JOIN messages m ON m.id = h.message_id WHERE h.call_id = 'call-1'",
            []
        )
        XCTAssertEqual(linked, 1, "the history row does not name its conversation row")
    }

    func testReplayingACallIdAddsNothingToEitherSurface() throws {
        let messages = try store()
        try messages.recordCall(missed())

        XCTAssertEqual(try messages.recordCall(missed()), .duplicate)
        XCTAssertEqual(try messages.recordCall(CallHistoryRecord(
            callId: "call-1", peerAci: peer, direction: .incoming, video: false, startedAt: 1, outcome: .completed
        )), .duplicate)

        XCTAssertEqual(try count("SELECT count(*) FROM call_history"), 1)
        XCTAssertEqual(try count("SELECT count(*) FROM messages WHERE system_type = 'missedVoiceCall'"), 1)
        XCTAssertEqual(try messages.callHistory().map(\.outcome), [.missed], "a later write overwrote the missed call")
    }

    /// The coordinator publishes `.ended` BEFORE the `.missed` of a call the caller hung up while it rang.
    func testMissedWinsOverDeclinedAndGetsItsConversationRowOnce() throws {
        let messages = try store()
        let declined = CallHistoryRecord(
            callId: "call-1",
            peerAci: peer,
            direction: .incoming,
            video: false,
            startedAt: 1_800_000_002_000,
            endedAt: 1_800_000_010_000,
            outcome: .declined
        )
        XCTAssertEqual(try messages.recordCall(declined), .recorded)
        XCTAssertEqual(try count("SELECT count(*) FROM messages"), 0, "a declined call has no conversation row")

        XCTAssertEqual(try messages.recordCall(missed()), .upgradedToMissed)
        XCTAssertEqual(try messages.recordCall(missed()), .duplicate)

        let entry = try XCTUnwrap(try messages.callHistory().first)
        XCTAssertEqual(entry.outcome, .missed)
        XCTAssertEqual(entry.startedAt, 1_800_000_000_000, "the missed call is dated by its offer")
        XCTAssertEqual(entry.endedAt, 1_800_000_010_000)
        XCTAssertEqual(try count("SELECT count(*) FROM messages WHERE system_type = 'missedVoiceCall'"), 1)
    }

    /// A callId comes from the remote peer's `call` content, so another peer can replay one it learned: that record
    /// is scoped to its own peer and never rewrites, re-dates or adds a missed row for the first peer's call.
    func testACallIdFromAnotherPeerNeverTouchesTheRecordedCall() throws {
        let messages = try store()
        let other = "9e2f4a10-7c3b-4d5e-8f61-2a9b0c1d3e45"
        try ConversationStore(database: XCTUnwrap(database)).insertConversation(
            NewConversation(id: "other", kind: .direct, title: "Other", recipientAci: other, isMessageRequest: false)
        )
        XCTAssertEqual(try messages.recordCall(CallHistoryRecord(
            callId: "call-1",
            peerAci: peer,
            direction: .incoming,
            video: false,
            startedAt: 1_800_000_002_000,
            endedAt: 1_800_000_010_000,
            outcome: .declined
        )), .recorded)

        XCTAssertEqual(try messages.recordCall(CallHistoryRecord(
            callId: "call-1", peerAci: other, direction: .incoming, video: true, startedAt: 7, outcome: .missed
        )), .duplicate)

        let entry = try XCTUnwrap(try messages.callHistory().first)
        XCTAssertEqual(entry.conversationID, "mara")
        XCTAssertEqual(entry.outcome, .declined, "another peer's record upgraded this call")
        XCTAssertEqual(entry.startedAt, 1_800_000_002_000, "another peer's record re-dated this call")
        XCTAssertEqual(try count("SELECT count(*) FROM messages"), 0, "another peer's record added a missed row")
    }

    func testACompletedCallKeepsPeerDirectionTimesAndOutcomeWithoutAConversationRow() throws {
        let messages = try store()
        try messages.recordCall(CallHistoryRecord(
            callId: "call-2",
            peerAci: peer.uppercased(),
            direction: .outgoing,
            video: true,
            startedAt: 1000,
            connectedAt: 4000,
            endedAt: 150_000,
            outcome: .completed
        ))

        XCTAssertEqual(try messages.callHistory(), [CallHistoryEntry(
            id: "call-2",
            conversationID: "mara",
            title: "Mara Okafor",
            direction: .outgoing,
            video: true,
            startedAt: 1000,
            connectedAt: 4000,
            endedAt: 150_000,
            outcome: .completed
        )])
        let stored = try XCTUnwrap(database).queue.read { db in
            try String.fetchOne(db, sql: "SELECT peer_aci FROM call_history WHERE call_id = 'call-2'")
        }
        XCTAssertEqual(stored, peer, "the peer is stored lowercased")
        XCTAssertEqual(try count("SELECT count(*) FROM messages"), 0)
    }

    func testOnlyAPeerACallCouldRingFromIsRecorded() throws {
        let messages = try store(pending: true)

        XCTAssertEqual(try messages.recordCall(missed()), .noConversation, "a message request")
        XCTAssertEqual(try messages.recordCall(CallHistoryRecord(
            callId: "stranger", peerAci: UUID().uuidString, direction: .incoming, video: false, startedAt: 1,
            outcome: .missed
        )), .noConversation, "no conversation at all")
        XCTAssertEqual(try count("SELECT count(*) FROM call_history"), 0)
        XCTAssertEqual(try count("SELECT count(*) FROM conversations"), 1, "recording created a conversation")
    }

    func testAnUntitledPeerReadsAsNoTitleNeverItsAci() throws {
        let messages = try store(title: nil)
        try messages.recordCall(missed())

        let entry = try XCTUnwrap(try messages.callHistory().first)
        XCTAssertNil(entry.title)
        XCTAssertFalse(String(describing: entry).contains(peer), "a Calls-tab row carries the aci")
    }

    func testTheObservationDeliversANewlyRecordedCall() async throws {
        let messages = try store()
        var updates = messages.callHistoryUpdates().makeAsyncIterator()
        let initial = try await updates.next()
        XCTAssertEqual(initial, [])

        try messages.recordCall(missed())

        let next = try await updates.next()
        XCTAssertEqual(next?.map(\.id), ["call-1"])
    }
}
