import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-32.14-IOS: the write side of the linked-device history import, over a real encrypted database — one
/// transaction with the marker written LAST, the initial-state precondition re-derived in the engine, at most one
/// import per installation, and the mapping onto the iPad's own conversations (the published initial-state vector's).
final class HistoryImportStoreTests: XCTestCase {
    private typealias Vector = LinkedStateImportStoreTests
    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
    }

    override func tearDownWithError() throws {
        database = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func store() throws -> HistoryImportStore {
        try HistoryImportStore(database: XCTUnwrap(database))
    }

    private func seedInitialState() throws {
        try LinkedStateImportStore(database: XCTUnwrap(database))
            .importInitialState(Vector.vectorData(), snapshotId: "snap-1", timestamp: 1_800_000_900_000)
    }

    private func count(_ sql: String, _ arguments: StatementArguments = []) throws -> Int {
        let database = try XCTUnwrap(database)
        return try database.queue.read { db in try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0 }
    }

    private static let t0: Int64 = 1_799_000_000_000

    private func message(
        _ conversation: String, at offset: Int64, _ direction: MessageDirection, body: String = "hello",
        sender: String? = nil, files: [NewAttachment] = []
    ) -> HistoryImportBatch.Message {
        .init(
            conversationID: conversation, timestamp: Self.t0 + offset, direction: direction, senderAci: sender,
            body: body, attachments: files
        )
    }

    private func batch(
        _ conversations: [HistoryImportBatch.Conversation],
        _ messages: [HistoryImportBatch.Message]
    ) -> HistoryImportBatch {
        HistoryImportBatch(importedAt: 1_800_000_950_000, conversations: conversations, messages: messages)
    }

    private let alice = HistoryImportBatch.Conversation(
        id: "phone-alice", kind: .direct, title: "Alice", peerAci: Vector.alice
    )
    private let group = HistoryImportBatch.Conversation(
        id: "conv-group", kind: .group, title: "Book club", peerAci: nil
    )

    /// One call to the store under test: `archiveId` a1 unless named.
    private func importHistory(
        _ conversations: [HistoryImportBatch.Conversation],
        _ messages: [HistoryImportBatch.Message],
        archiveId: String = "a1"
    ) throws -> HistoryImportResult {
        try store().importHistory(batch(conversations, messages), archiveId: archiveId)
    }

    private func marker() throws -> String? {
        let database = try XCTUnwrap(database)
        return try database.queue.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM account_state_versions WHERE key = 'history-import'")
        }
    }

    private let note = HistoryImportBatch.Conversation(id: "phone-note", kind: .noteToSelf, title: nil, peerAci: nil)

    // MARK: - Ordering and the marker

    func testNothingIsWrittenBeforeTheInitialStateMarker() throws {
        let conversationsBefore = try count("SELECT count(*) FROM conversations")

        let result = try importHistory([alice], [message("phone-alice", at: 0, .incoming)])

        XCTAssertEqual(result, .initialStateMissing)
        XCTAssertEqual(try count("SELECT count(*) FROM messages"), 0)
        XCTAssertEqual(try count("SELECT count(*) FROM conversations"), conversationsBefore)
        XCTAssertFalse(try store().isHistoryImported())
    }

    func testTheMarkerIsTheLastWriteAndHoldsTheArchiveId() throws {
        try seedInitialState()
        let database = try XCTUnwrap(database)
        // Fails any message insert once the marker exists: the marker must come AFTER every message.
        try database.queue.write { db in
            try db.execute(sql: """
            CREATE TRIGGER marker_first BEFORE INSERT ON messages
            WHEN EXISTS (SELECT 1 FROM account_state_versions WHERE key = 'history-import')
            BEGIN SELECT RAISE(ABORT, 'marker first'); END
            """)
        }

        let result = try importHistory([alice], [message("phone-alice", at: 0, .incoming)])

        XCTAssertEqual(result, .imported(messages: 1, skipped: 0, unreferencedFiles: []))
        XCTAssertEqual(try marker(), "a1")
        XCTAssertTrue(try store().isHistoryImported())
    }

    func testAnyFailureRollsEverythingBackIncludingTheConversations() throws {
        try seedInitialState()
        let database = try XCTUnwrap(database)
        try database.queue.write { db in
            try db.execute(sql: """
            CREATE TRIGGER boom BEFORE INSERT ON messages WHEN NEW.body = 'boom'
            BEGIN SELECT RAISE(ABORT, 'boom'); END
            """)
        }
        let before = try count("SELECT count(*) FROM conversations")

        XCTAssertThrowsError(
            try importHistory(
                [alice],
                [
                    message("phone-alice", at: 0, .incoming),
                    message("phone-alice", at: 1, .incoming, body: "boom"),
                ]
            )
        ) { XCTAssertEqual($0 as? MsgrStorageError, .writeFailed) }

        XCTAssertEqual(try count("SELECT count(*) FROM messages"), 0, "the first message rolled back")
        XCTAssertEqual(try count("SELECT count(*) FROM conversations"), before)
        XCTAssertFalse(try store().isHistoryImported())
    }

    func testAtMostOneImportPerInstallation() throws {
        try seedInitialState()
        let first = try importHistory([alice], [message("phone-alice", at: 0, .incoming)])
        XCTAssertEqual(first, .imported(messages: 1, skipped: 0, unreferencedFiles: []))

        let again = try importHistory([alice], [message("phone-alice", at: 5, .incoming)])
        let other = try importHistory([alice], [message("phone-alice", at: 6, .incoming)], archiveId: "a2")

        XCTAssertEqual(again, .alreadyImported)
        XCTAssertEqual(other, .alreadyImported, "per installation, not per archive id")
        XCTAssertEqual(try count("SELECT count(*) FROM messages"), 1)
    }

    // MARK: - Mapping onto the iPad's conversations

    func testMessagesLandInTheIPadsExistingConversations() throws {
        try seedInitialState()
        let conversationsBefore = try count("SELECT count(*) FROM conversations")
        let history = batch(
            [alice, group, note],
            [
                message("phone-alice", at: 0, .incoming, sender: Vector.alice),
                message("phone-alice", at: 1, .outgoing),
                message("conv-group", at: 2, .incoming, sender: Vector.bob),
                message("phone-note", at: 3, .outgoing),
            ]
        )

        let result = try store().importHistory(history, archiveId: "a1")

        XCTAssertEqual(result, .imported(messages: 4, skipped: 0, unreferencedFiles: []))
        XCTAssertEqual(try count("SELECT count(*) FROM conversations"), conversationsBefore, "no duplicates")
        XCTAssertEqual(try count("SELECT count(*) FROM messages WHERE conversation_id = 'conv-alice'"), 2)
        XCTAssertEqual(try count("SELECT count(*) FROM messages WHERE conversation_id = 'conv-group'"), 1)
        XCTAssertEqual(
            try count("SELECT count(*) FROM messages WHERE conversation_id = ?", [ConversationStore.noteToSelfID]), 1
        )
        XCTAssertEqual(try count("SELECT count(*) FROM conversations WHERE id = 'phone-alice'"), 0)
    }

    func testImportedMessagesNeverCountAsUnreadOrOweAReceipt() throws {
        try seedInitialState()
        _ = try importHistory(
            [alice],
            [
                message("phone-alice", at: 0, .incoming, sender: Vector.alice),
                message("phone-alice", at: 1, .outgoing),
            ]
        )

        XCTAssertEqual(try count("SELECT sum(unread_count) FROM conversations"), 0)
        XCTAssertEqual(
            try count("SELECT count(*) FROM messages WHERE direction = 'incoming' AND status IS NOT 'read'"), 0,
            "an incoming row is read: no delivery or read receipt is owed for it"
        )
        XCTAssertEqual(try count("SELECT count(*) FROM messages WHERE direction = 'outgoing' AND status IS NULL"), 0)
    }

    func testAGroupTheIPadHasNoConversationForIsSkippedWithItsMessagesAndFiles() throws {
        try seedInitialState()
        let file = NewAttachment(
            remoteID: nil, contentType: "image/jpeg", size: 3, digest: Data(count: 32),
            localFile: AttachmentLocalFile(
                fileID: "00000000-0000-4000-8000-0000000000f1", key: Data(count: 32), nonce: Data(count: 12)
            ),
            state: .stored
        )
        let ghost = HistoryImportBatch.Conversation(id: "ghost", kind: .group, title: nil, peerAci: nil)

        let result = try store().importHistory(
            batch(
                [ghost, alice],
                [message("ghost", at: 0, .incoming, files: [file]), message("phone-alice", at: 1, .incoming)]
            ),
            archiveId: "a1"
        )

        XCTAssertEqual(
            result,
            .imported(messages: 1, skipped: 1, unreferencedFiles: ["00000000-0000-4000-8000-0000000000f1"])
        )
        XCTAssertEqual(try count("SELECT count(*) FROM conversations WHERE id = 'ghost'"), 0, "never created")
        XCTAssertEqual(try count("SELECT count(*) FROM attachments"), 0)
    }

    func testAnUnknownPeerBecomesAMessageRequestUntilAnOutgoingMessageAcceptsIt() throws {
        try seedInitialState()
        let stranger = HistoryImportBatch.Conversation(
            id: "phone-stranger", kind: .direct, title: nil, peerAci: "55555555-5555-4555-8555-555555555555"
        )
        let sheOnly = HistoryImportBatch.Conversation(
            id: "phone-she", kind: .direct, title: nil, peerAci: "66666666-6666-4666-8666-666666666666"
        )

        _ = try store().importHistory(
            batch(
                [stranger, sheOnly],
                [message("phone-stranger", at: 0, .outgoing), message("phone-she", at: 1, .incoming)]
            ),
            archiveId: "a1"
        )

        let accepted = "SELECT count(*) FROM conversations WHERE id = 'phone-stranger' AND request_state = 'accepted'"
        XCTAssertEqual(try count(accepted), 1)
        XCTAssertEqual(
            try count("SELECT count(*) FROM conversations WHERE id = 'phone-she' AND request_state = 'pending'"), 1,
            "history never lets a stranger in"
        )
    }

    func testAMessageLiveDeliveryAlreadyStoredIsNotDoubled() throws {
        try seedInitialState()
        let database = try XCTUnwrap(database)
        try database.queue.write { db in
            try MessageStore.insert(
                db,
                NewMessage(
                    id: "live", conversationID: "conv-alice", timestamp: Self.t0, body: "hello",
                    senderAci: Vector.alice, direction: .incoming
                )
            )
        }

        let result = try store().importHistory(
            batch(
                [alice],
                [
                    message("phone-alice", at: 0, .incoming, sender: Vector.alice),
                    message("phone-alice", at: 0, .incoming, body: "from bob", sender: Vector.bob),
                ]
            ),
            archiveId: "a1"
        )

        XCTAssertEqual(result, .imported(messages: 1, skipped: 1, unreferencedFiles: []))
        XCTAssertEqual(try count("SELECT count(*) FROM messages WHERE timestamp = \(Self.t0)"), 2)
    }

    func testAttachmentsLandStoredOnTheirMessageAndNoMigrationIsAdded() throws {
        try seedInitialState()
        let file = NewAttachment(
            remoteID: nil, contentType: "image/jpeg", fileName: "p.jpg", size: 3, digest: Data(count: 32),
            localFile: AttachmentLocalFile(
                fileID: "00000000-0000-4000-8000-0000000000f2", key: Data(repeating: 1, count: 32),
                nonce: Data(repeating: 2, count: 12)
            ),
            state: .stored
        )

        _ = try store().importHistory(
            batch([alice], [message("phone-alice", at: 0, .outgoing, body: "pic", files: [file])]),
            archiveId: "a1"
        )

        XCTAssertEqual(try count("SELECT count(*) FROM attachments WHERE state = 'stored' AND role = 'file'"), 1)
        XCTAssertEqual(try count("SELECT count(*) FROM sqlite_master WHERE name LIKE 'history_import%'"), 0, "no table")
    }
}
