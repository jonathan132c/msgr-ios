import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-9.6-IOS AC2 / AC4 at the store: `importRestoredBackup` is ONE transaction — whatever a later record throws
/// (an unplaceable pin, a cancellation) leaves every table of a preexisting store exactly as it was — and a successful
/// import writes conversations (a placeholder group row for a group), outgoing / incoming messages, pointer rows,
/// reactions and pins, but never a session, prekey, identity or preference row.
final class MessageStoreRestoreTests: XCTestCase {
    private static let local = "7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d"
    private static let ana = "2a1f6c0e-8d4b-4c3a-9e7f-5b6a1d2c3e4f"
    private static let stranger = "9d8c7b6a-5e4f-4a3b-8c2d-1e0f9a8b7c6d"

    private var directory: URL?

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MessageStoreRestore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        directory = root
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func database() throws -> MsgrDatabase {
        try MsgrDatabase.open(
            at: XCTUnwrap(directory).appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
    }

    private func dump(_ database: MsgrDatabase) throws -> [String: [String]] {
        try database.queue.read { db in
            var dump: [String: [String]] = [:]
            for table in try String.fetchAll(
                db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
            ) {
                dump[table] = try Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\"").map(\.description).sorted()
            }
            return dump
        }
    }

    private static let direct = RestoredConversation(
        id: "c1", kind: .direct, peerAci: ana, groupId: nil, title: "Ana", pinned: true, muted: false,
        timerSeconds: 604_800
    )

    private static func message(_ timestamp: Int64, own: Bool, attachments: [NewAttachment] = []) -> RestoredMessage {
        RestoredMessage(
            conversationID: "c1", senderAci: own ? nil : ana, direction: own ? .outgoing : .incoming,
            timestamp: timestamp, body: "body \(timestamp)", quoteTimestamp: nil, quoteAuthorAci: nil, quoteText: nil,
            status: own ? .sent : .read, expireTimerSeconds: nil, expiresAt: nil, attachments: attachments
        )
    }

    private static let pointer = NewAttachment(
        remoteID: "5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c", contentType: "image/jpeg", size: 48213, width: 1600,
        height: 1200, digest: Data(repeating: 0x33, count: 32), transportKey: Data(repeating: 0x11, count: 32),
        transportNonce: Data(repeating: 0x22, count: 12), state: .pending
    )

    func testAnImportWritesEveryRecordAndNoProtocolMaterial() throws {
        let database = try database()
        let store = MessageStore(database: database)
        try store.importRestoredBackup(orderBase: 1000) { writer in
            try writer.conversation(Self.direct)
            try writer.conversation(RestoredConversation(
                id: "g1", kind: .group, peerAci: nil, groupId: "g1", title: "Team", pinned: false, muted: true,
                timerSeconds: 0
            ))
            try writer.conversation(RestoredConversation(
                id: "self-on-android", kind: .noteToSelf, peerAci: nil, groupId: nil, title: nil, pinned: true,
                muted: false, timerSeconds: 0
            ))
            try writer.message(Self.message(1, own: false, attachments: [Self.pointer]))
            try writer.message(Self.message(2, own: true))
            try writer.reaction(
                to: RestoredTarget(conversationID: "c1", timestamp: 2, authorAci: nil), authorAci: Self.ana, emoji: "👍"
            )
            try writer.pin(RestoredTarget(conversationID: "c1", timestamp: 1, authorAci: Self.ana))
        }
        try database.queue.read { db in
            XCTAssertEqual(try String.fetchAll(db, sql: "SELECT id FROM conversations ORDER BY id"), [
                "c1", "g1", ConversationStore.noteToSelfID,
            ])
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT server_confirmed FROM groups WHERE id = 'g1'"), 0)
            XCTAssertEqual(
                try Int.fetchOne(db, sql: "SELECT timer_seconds FROM conversations WHERE id = 'c1'"),
                604_800
            )
            XCTAssertEqual(
                try String.fetchAll(db, sql: "SELECT direction FROM messages ORDER BY timestamp"), [
                    "incoming",
                    "outgoing",
                ]
            )
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM reactions"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pins"), 1)
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT state FROM attachments"), "pending")
            for table in ["sessions", "pre_keys", "signed_pre_keys", "kyber_pre_keys", "identity_keys"] {
                XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)"), 0, table)
            }
        }
        XCTAssertEqual(try store.pendingRestoredPointers().map(\.remoteID), [Self.pointer.remoteID])
    }

    func testADirectConversationWithoutAnOutgoingMessageIsRestoredAsAMessageRequest() throws {
        let database = try database()
        try MessageStore(database: database).importRestoredBackup(orderBase: 0) { writer in
            try writer.conversation(Self.direct)
            try writer.conversation(RestoredConversation(
                id: "c2", kind: .direct, peerAci: Self.stranger, groupId: nil, title: "Stranger", pinned: false,
                muted: false, timerSeconds: 0
            ))
            try writer.conversation(RestoredConversation(
                id: "g1", kind: .group, peerAci: nil, groupId: "g1", title: "Team", pinned: false, muted: false,
                timerSeconds: 0
            ))
            try writer.message(Self.message(1, own: false))
            try writer.message(Self.message(2, own: true))
            try writer.message(RestoredMessage(
                conversationID: "c2", senderAci: Self.stranger, direction: .incoming, timestamp: 3, body: "hi",
                quoteTimestamp: nil, quoteAuthorAci: nil, quoteText: nil, status: .read, expireTimerSeconds: nil,
                expiresAt: nil, attachments: []
            ))
        }
        try database.queue.read { db in
            XCTAssertEqual(
                try Row.fetchAll(db, sql: "SELECT id, request_state FROM conversations ORDER BY id")
                    .map { "\($0["id"] as String):\($0["request_state"] as String)" },
                ["c1:accepted", "c2:pending", "g1:accepted"]
            )
        }
    }

    func testALaterRecordThatCannotBePlacedRollsBackEveryRow() throws {
        let database = try database()
        try ConversationStore(database: database).ensureNoteToSelf()
        try ConversationStore(database: database).insertMessage(NewMessage(
            id: "existing", conversationID: ConversationStore.noteToSelfID, timestamp: 9, body: "kept",
            direction: .outgoing
        ))
        let before = try dump(database)
        XCTAssertThrowsError(try MessageStore(database: database).importRestoredBackup(orderBase: 0) { writer in
            try writer.conversation(Self.direct)
            for timestamp in 1 ... 50 {
                try writer.message(Self.message(Int64(timestamp), own: timestamp.isMultiple(of: 2)))
            }
            try writer.pin(RestoredTarget(conversationID: "c1", timestamp: 999, authorAci: Self.ana))
        }) { XCTAssertEqual($0 as? MsgrStorageError, .corruptRecord) }
        XCTAssertEqual(try dump(database), before)
    }

    func testWhatTheCallerThrowsRollsBackAndPassesThroughUnchanged() throws {
        struct Stop: Error {}
        let database = try database()
        let before = try dump(database)
        XCTAssertThrowsError(try MessageStore(database: database).importRestoredBackup(orderBase: 0) { writer in
            try writer.conversation(Self.direct)
            try writer.message(Self.message(1, own: false))
            throw Stop()
        }) { XCTAssertTrue($0 is Stop) }
        XCTAssertEqual(try dump(database), before)
    }

    func testAConversationIdTakenTwiceOrAMessageForAnUnknownConversationIsRefused() throws {
        let database = try database()
        XCTAssertThrowsError(try MessageStore(database: database).importRestoredBackup(orderBase: 0) { writer in
            try writer.conversation(Self.direct)
            try writer.conversation(Self.direct)
        })
        XCTAssertThrowsError(try MessageStore(database: database).importRestoredBackup(orderBase: 0) { writer in
            try writer.message(Self.message(1, own: true))
        }) { XCTAssertEqual($0 as? MsgrStorageError, .corruptRecord) }
        XCTAssertEqual(try database.queue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages") }, 0)
    }
}
