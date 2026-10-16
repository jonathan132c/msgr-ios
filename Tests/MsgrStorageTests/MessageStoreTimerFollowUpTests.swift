import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-11.25-IOS, the review fast-follow of MSGR-5.3-IOS in storage: `insertConversation` stores a normalized timer,
/// `insertOutgoingText` returns the timer its row was stored with, the set-based quote scrub of `deleteExpired` keeps
/// the per-row semantics, and `referencedLocalFileIDs` names exactly the stored files (the orphan sweep's keep-set).
final class MessageStoreTimerFollowUpTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let start: Int64 = 1_800_000_000_000

    private var directory: URL?
    private var database: MsgrDatabase?
    private var store: MessageStore?
    private var conversations: ConversationStore?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        self.database = database
        store = MessageStore(database: database)
        conversations = ConversationStore(database: database)
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func peerConversation(timer: Int? = nil) throws -> String {
        let conversation = try XCTUnwrap(conversations).openOrCreateDirectConversation(aci: Self.peer)
        if let timer {
            try XCTUnwrap(database).queue.write { db in
                try db.execute(
                    sql: "UPDATE conversations SET timer_seconds = ? WHERE id = ?",
                    arguments: [timer, conversation]
                )
            }
        }
        return conversation
    }

    private func column<T: DatabaseValueConvertible>(_ name: String, of id: String) throws -> T? {
        try XCTUnwrap(database).queue.read { db in
            try T.fetchOne(db, sql: "SELECT \(name) FROM messages WHERE id = ?", arguments: [id])
        }
    }

    private func incomingText(_ body: String, at timestamp: Int64) throws -> String {
        guard case let .storedText(id, _) = try XCTUnwrap(store).apply(
            .text(timestamp: timestamp, body: body, quote: nil),
            guid: UUID().uuidString,
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: Self.start
        ) else {
            XCTFail("not stored")
            return ""
        }
        return id
    }

    private func storedAttachment(_ fileID: String, of messageID: String) throws {
        try XCTUnwrap(database).queue.write { db in
            try db.execute(
                sql: """
                INSERT INTO attachments (message_id, position, content_type, size, view_once, digest, local_file, state)
                VALUES (?, 0, 'image/jpeg', 5, 0, ?, ?, 'stored')
                """,
                arguments: [messageID, Data(count: 32), fileID]
            )
        }
    }

    func testInsertConversationStoresANormalizedTimer() throws {
        let conversations = try XCTUnwrap(conversations)
        try conversations.insertConversation(
            NewConversation(id: "over-cap", kind: .group, title: "G", timerSeconds: 9_999_999)
        )
        try conversations.insertConversation(
            NewConversation(id: "negative", kind: .group, title: "H", timerSeconds: -5)
        )

        let capped = try XCTUnwrap(store).timerSeconds(conversationID: "over-cap")
        XCTAssertEqual(capped, 2_419_200, "capped at 4 weeks")
        let stored = try XCTUnwrap(database).queue.read { db in
            try Int.fetchOne(db, sql: "SELECT timer_seconds FROM conversations WHERE id = 'negative'")
        }
        XCTAssertNil(stored, "a non-positive timer is stored as Off")
    }

    func testInsertOutgoingTextReturnsTheTimerTheRowWasStoredWith() throws {
        let store = try XCTUnwrap(store)
        let timed = try peerConversation(timer: 30)

        let inserted = try store.insertOutgoingText(conversationID: timed, body: "t", quote: nil, timestamp: Self.start)

        XCTAssertEqual(inserted.timerSeconds, 30)
        XCTAssertEqual(try column("expire_timer_seconds", of: inserted.id) as Int?, 30)
        XCTAssertEqual(try column("expires_at", of: inserted.id) as Int64?, Self.start + 30000)

        try store.setLocalTimer(conversationID: timed, seconds: 0, timestamp: 1)
        let untimed = try store.insertOutgoingText(conversationID: timed, body: "u", quote: nil, timestamp: Self.start)
        XCTAssertNil(untimed.timerSeconds)
        XCTAssertNil(try column("expire_timer_seconds", of: untimed.id) as Int?)
    }

    /// The one set-based scrub matches the per-row semantics for several expiring rows of both directions at once:
    /// an incoming one's quotes name its sender, an outgoing one's name anyone but the peer; a same-timestamp quote of
    /// someone else, and a quote in another conversation, are kept.
    func testOneSweepScrubsTheQuotesOfSeveralExpiringRowsOfBothDirections() throws {
        let store = try XCTUnwrap(store)
        let conversation = try peerConversation()
        let incoming = try incomingText("from peer", at: 100)
        let outgoing = try store.insertOutgoing(conversationID: conversation, body: "mine", quote: nil, timestamp: 200)
        var sentAt = Self.start
        func reply(_ body: String, quoting timestamp: Int64, author: String?, in id: String? = nil) throws -> String {
            sentAt += 1
            return try store.insertOutgoing(
                conversationID: id ?? conversation,
                body: body,
                quote: QuoteReference(timestamp: timestamp, authorAci: author, text: "quoted"),
                timestamp: sentAt
            )
        }
        let ofIncoming = try reply("re peer", quoting: 100, author: Self.peer)
        let ofOutgoing = try reply("re mine", quoting: 200, author: nil)
        let claimsOurs = try reply("not theirs", quoting: 100, author: nil)
        let namesPeer = try reply("not mine", quoting: 200, author: Self.peer)
        let other = try XCTUnwrap(conversations).openOrCreateDirectConversation(
            aci: "0b7d3c1a-2f4e-4a6b-8c9d-1e2f3a4b5c6d"
        )
        let elsewhere = try reply("elsewhere", quoting: 100, author: Self.peer, in: other)
        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: "UPDATE messages SET expires_at = NULL")
            try db.execute(sql: "UPDATE messages SET expires_at = 1000 WHERE id = ?", arguments: [incoming])
            try db.execute(sql: "UPDATE messages SET expires_at = 500 WHERE id = ?", arguments: [outgoing])
        }

        let deleted = try store.deleteExpired(now: MessageStore.date(2000))

        XCTAssertEqual(deleted, [outgoing, incoming], "oldest expiry first")
        for id in [ofIncoming, ofOutgoing] {
            XCTAssertNil(try column("quote_text", of: id) as String?, id)
            XCTAssertNil(try column("quote_timestamp", of: id) as Int64?, id)
            XCTAssertNil(try column("quote_author_aci", of: id) as String?, id)
        }
        for id in [claimsOurs, namesPeer, elsewhere] {
            XCTAssertEqual(try column("quote_text", of: id) as String?, "quoted", id)
        }
    }

    /// The scrub's cost no longer grows with the sweep: however many rows expire at once, their quotes are cleared by
    /// exactly ONE `UPDATE` (pre-fix: one per expired row), counted on the connection's own statement trace.
    func testTheQuoteScrubIsOneStatementHoweverManyRowsExpire() throws {
        let store = try XCTUnwrap(store)
        let database = try XCTUnwrap(database)
        let conversation = try peerConversation()
        for timestamp in Int64(1) ... 5 {
            try store.insertOutgoing(
                conversationID: conversation,
                body: "m\(timestamp)",
                quote: nil,
                timestamp: timestamp
            )
        }
        try database.queue.write { db in
            try db.execute(sql: "UPDATE messages SET expires_at = 1000")
        }
        let recorder = StatementRecorder()
        database.queue.inDatabase { db in
            db.trace { event in
                if case let .statement(statement) = event {
                    recorder.record(statement.sql)
                }
            }
        }

        let deleted = try store.deleteExpired(now: MessageStore.date(2000))
        database.queue.inDatabase { db in db.trace(nil) }

        XCTAssertEqual(deleted.count, 5)
        let updates = recorder.statements.filter { $0.hasPrefix("UPDATE") }
        XCTAssertEqual(updates.count, 1, "one set-based scrub, not one per expired row: \(updates)")
    }

    func testReferencedLocalFileIDsAreExactlyTheStoredFiles() throws {
        let store = try XCTUnwrap(store)
        let conversation = try peerConversation()
        XCTAssertEqual(try store.referencedLocalFileIDs(), [])
        let first = try store.insertOutgoing(conversationID: conversation, body: "a", quote: nil, timestamp: 1)
        let second = try store.insertOutgoing(conversationID: conversation, body: "b", quote: nil, timestamp: 2)
        let firstFile = "7c2e3f40-5162-4374-a859-6a7b8c9daebf"
        let secondFile = "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d"
        try storedAttachment(firstFile, of: first)
        try storedAttachment(secondFile, of: second)

        XCTAssertEqual(try store.referencedLocalFileIDs(), [firstFile, secondFile])

        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: "DELETE FROM messages WHERE id = ?", arguments: [first])
        }
        XCTAssertEqual(try store.referencedLocalFileIDs(), [secondFile], "the cascade took the deleted row's file")
    }
}

/// The SQL of every statement a traced connection ran, in order (GRDB's `Database.trace`).
final class StatementRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    var statements: [String] {
        lock.withLock { recorded }
    }

    func record(_ sql: String) {
        lock.withLock { recorded.append(sql.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
}
