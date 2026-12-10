import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-5.7-IOS x MSGR-5.5-IOS: Delete for me and Report delete messages outside the expiry path, and a stored
/// attachment's sealed file goes with its row exactly as `deleteExpired` does it — the file id is read before the
/// cascade takes the `attachments` row, and the file is removed only after the transaction committed.
final class MessageStoreDeletionFileTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

    private var directory: URL?
    private var database: MsgrDatabase?
    private var store: MessageStore?
    private var conversations: ConversationStore?
    private let attachments = RecordingAttachmentFiles()

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        self.database = database
        store = MessageStore(database: database, attachmentFiles: attachments)
        conversations = ConversationStore(database: database)
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// A stored incoming attachment message: its id, its conversation and the temp file standing in for its file.
    private struct StoredIncoming {
        let message: String
        let conversation: String
        let file: URL
    }

    /// An incoming attachment message from the peer whose one file is stored as `fileID`, backed by a real temp file.
    private func storedIncoming(fileID: String, timestamp: Int64) throws -> StoredIncoming {
        let outcome = try XCTUnwrap(store).apply(
            .attachment(
                timestamp: timestamp,
                body: nil,
                attachments: [
                    NewAttachment(
                        remoteID: UUID().uuidString.lowercased(),
                        contentType: "image/jpeg",
                        size: 5,
                        viewOnce: false,
                        digest: Data(count: 32),
                        transportKey: Data(count: 32),
                        transportNonce: Data(count: 12),
                        state: .pending
                    ),
                ]
            ),
            guid: "g-\(timestamp)",
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: timestamp
        )
        guard case let .storedAttachment(messageID, conversationID) = outcome else {
            XCTFail("expected .storedAttachment, got \(outcome)")
            throw MsgrStorageError.writeFailed
        }
        try XCTUnwrap(database).queue.write { db in
            try db.execute(
                sql: "UPDATE attachments SET local_file = ?, state = 'stored' WHERE message_id = ?",
                arguments: [fileID, messageID]
            )
        }
        let file = try XCTUnwrap(directory).appendingPathComponent("\(fileID).bin")
        try Data("photo".utf8).write(to: file)
        attachments.store(file, as: fileID)
        return StoredIncoming(message: messageID, conversation: conversationID, file: file)
    }

    func testDirectDisbandRemovesHistoryAndFilesThroughCutoffAndIgnoresOldMail() throws {
        let old = try storedIncoming(fileID: "older", timestamp: 5)
        let newer = try storedIncoming(fileID: "newer", timestamp: 15)
        let store = try XCTUnwrap(store)

        XCTAssertEqual(try store.applyDirectDisband(peer: Self.peer, cutoff: 10), [old.message])
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newer.file.path))
        XCTAssertEqual(try store.snapshot(conversationID: newer.conversation).messages.map(\.id), [newer.message])
        XCTAssertEqual(try store.applyDirectDisband(peer: Self.peer, cutoff: 10), [])

        let outcome = try store.apply(
            .text(timestamp: 8, body: "queued before disband", quote: nil, profileKey: nil, expireTimerSeconds: nil),
            guid: "late-mail", sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: 20
        )
        XCTAssertEqual(outcome, .ignored)
        XCTAssertEqual(try store.snapshot(conversationID: newer.conversation).messages.map(\.id), [newer.message])
        XCTAssertEqual(try store.applyDirectDisband(peer: Self.peer, cutoff: 20), [newer.message])
        XCTAssertThrowsError(try store.recipientAci(conversationID: newer.conversation))
    }

    func testDeleteForMeRemovesTheStoredAttachmentFile() throws {
        let fileID = "1a2b3c4d-5e6f-4a1b-8c2d-3e4f5a6b7c8d"
        let stored = try storedIncoming(fileID: fileID, timestamp: 5)

        try XCTUnwrap(store).deleteForMe(messageID: stored.message)

        XCTAssertFalse(FileManager.default.fileExists(atPath: stored.file.path), "its attachment file is gone")
        XCTAssertEqual(attachments.removed, [stored.message])
        XCTAssertEqual(attachments.removedFileIDs, [[fileID]], "the file id was read before the cascade took its row")
    }

    func testReportRemovesEveryDeletedMessagesStoredAttachmentFile() throws {
        let first = try storedIncoming(fileID: "2b3c4d5e-6f70-4b2c-9d3e-4f5a6b7c8d9e", timestamp: 5)
        let second = try storedIncoming(fileID: "3c4d5e6f-7081-4c3d-8e4f-5a6b7c8d9eaf", timestamp: 6)
        XCTAssertEqual(first.conversation, second.conversation)

        try XCTUnwrap(conversations).report(
            conversationID: first.conversation,
            reportedAt: 99,
            attachmentFiles: attachments
        )

        XCTAssertFalse(FileManager.default.fileExists(atPath: first.file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.file.path))
        XCTAssertEqual(Set(attachments.removed), [first.message, second.message])
        XCTAssertEqual(
            try XCTUnwrap(database).queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM attachments") },
            0
        )
    }

    /// MSGR-11.32-IOS: Report collects the files with one conversation-scoped query, not one bound variable per
    /// message, so a chat holding more messages than the connection's bound-variable limit is still reported and every
    /// stored file still goes. The limit is lowered to SQLite's historical 999 on this test's one connection so the
    /// chat stays small; before the fix this threw `.writeFailed` ("too many SQL variables").
    func testReportOfAChatLongerThanTheBoundVariableLimitRemovesEveryStoredFile() throws {
        let first = try storedIncoming(fileID: "4d5e6f70-8192-4d4e-9f50-6a7b8c9daebf", timestamp: 5)
        let fillerCount = 1000
        try XCTUnwrap(database).queue.write { db in
            sqlite3_limit(db.sqliteConnection, SQLITE_LIMIT_VARIABLE_NUMBER, 999)
            try db.execute(
                sql: """
                WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
                INSERT INTO messages (id, conversation_id, timestamp, body, kind)
                SELECT 'filler-' || i, ?, 100 + i, 'filler', 'text' FROM n
                """,
                arguments: [fillerCount, first.conversation]
            )
        }
        let last = try storedIncoming(fileID: "5e6f7081-92a3-4e5f-8061-7b8c9daebfc0", timestamp: 100 + 1001)
        XCTAssertEqual(first.conversation, last.conversation)

        try XCTUnwrap(conversations).report(
            conversationID: first.conversation,
            reportedAt: 99,
            attachmentFiles: attachments
        )

        XCTAssertFalse(FileManager.default.fileExists(atPath: first.file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: last.file.path))
        XCTAssertEqual(attachments.removed, [first.message, last.message], "per message, in the messages' row order")
        XCTAssertEqual(
            attachments.removedFileIDs,
            [["4d5e6f70-8192-4d4e-9f50-6a7b8c9daebf"], ["5e6f7081-92a3-4e5f-8061-7b8c9daebfc0"]]
        )
        XCTAssertEqual(
            try XCTUnwrap(database).queue.read { db in
                try Int.fetchOne(
                    db,
                    sql: "SELECT count(*) FROM messages WHERE conversation_id = ?",
                    arguments: [first.conversation]
                )
            },
            0
        )
    }
}
