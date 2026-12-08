import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-33.15-IOS AC3 over the real encrypted store: `MessageStore.wipeGroup` removes the group's conversation, every
/// message, reaction, pin, draft and attachment (row, then file after the commit), its group key and sender keys, its
/// roster / owed keys / photo and extension markers, leaves no system row, records the tombstone, touches nothing of
/// any other conversation — and does all of that in ONE transaction (an injected failure at its last statement keeps
/// everything).
final class GroupWipeStoreTests: XCTestCase {
    private static let groupID = "00000000-0000-4000-8000-0000000000aa"
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let fileID = "1a2b3c4d-5e6f-4a1b-8c2d-3e4f5a6b7c8d"

    private var directory: URL?
    private var database: MsgrDatabase?
    private var store: MessageStore?
    private var groups: GroupStore?
    private let attachments = RecordingAttachmentFiles()

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        self.database = database
        store = MessageStore(database: database, attachmentFiles: attachments)
        groups = GroupStore(database: database)
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// What the seeded group consists of.
    private struct Seeded {
        let conversation: String
        let text: String
        let attachment: String
        let file: URL
        let direct: String
    }

    /// A held group with a text, an attachment (stored file), a reaction, a pin, a draft, an extension marker, its key,
    /// two sender keys, an owed key, a photo and a pending disband — plus a 1:1 chat with the same peer.
    private func seed() throws -> Seeded {
        let store = try XCTUnwrap(store)
        let conversation = try XCTUnwrap(groups).save(
            GroupRecord(
                id: Self.groupID,
                key: Data(repeating: 7, count: 32),
                revision: 2,
                name: "Tenants",
                members: [GroupMember(aci: Self.peer, role: .admin)]
            )
        )
        guard case let .storedText(text, _) = try store.apply(
            .groupText(groupID: Self.groupID, timestamp: 10, body: "hi all", quote: nil, expireTimerSeconds: nil),
            guid: "g-text", sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: 10
        ), case let .storedAttachment(attachment, _) = try store.apply(
            .groupAttachment(
                groupID: Self.groupID, documentGroupID: Self.groupID, timestamp: 11, body: nil,
                attachments: [
                    NewAttachment(
                        remoteID: UUID().uuidString.lowercased(), contentType: "image/jpeg", size: 5,
                        viewOnce: false, digest: Data(count: 32), transportKey: Data(count: 32),
                        transportNonce: Data(count: 12), state: .pending
                    ),
                ],
                expireTimerSeconds: nil
            ),
            guid: "g-file", sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: 11
        ), case let .storedText(_, direct) = try store.apply(
            .text(timestamp: 12, body: "1:1", quote: nil, profileKey: nil),
            guid: "g-direct", sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: 12
        ) else { throw MsgrStorageError.writeFailed }
        let file = try XCTUnwrap(directory).appendingPathComponent("\(Self.fileID).bin")
        try Data("photo".utf8).write(to: file)
        attachments.store(file, as: Self.fileID)
        try addRows(text: text, attachment: attachment, conversation: conversation)
        return Seeded(conversation: conversation, text: text, attachment: attachment, file: file, direct: direct)
    }

    /// The seeded group's stored file, reaction, pin, extension marker, sender keys, draft, owed key, photo and
    /// pending disband.
    private func addRows(text: String, attachment: String, conversation: String) throws {
        let store = try XCTUnwrap(store)
        let groups = try XCTUnwrap(groups)
        let distribution = try XCTUnwrap(UUID(uuidString: Self.groupID)).uuidString
        try XCTUnwrap(database).queue.write { db in
            try db.execute(
                sql: "UPDATE attachments SET local_file = ?, state = 'stored' WHERE message_id = ?",
                arguments: [Self.fileID, attachment]
            )
            try db.execute(
                sql: "INSERT INTO reactions (message_id, sender_aci, emoji, reacted_at) VALUES (?, ?, '👍', 13)",
                arguments: [text, Self.peer]
            )
            try db.execute(
                sql: "INSERT INTO pins (message_id, conversation_id, pinned_at) VALUES (?, ?, 14)",
                arguments: [text, conversation]
            )
            try db.execute(sql: "INSERT INTO extension_notified (message_id) VALUES (?)", arguments: [text])
            for device in [1, 2] {
                try db.execute(
                    sql: "INSERT INTO sender_keys (sender, device_id, distribution_id, record) VALUES (?, ?, ?, ?)",
                    arguments: [Self.peer, device, distribution, Data([1, 2, 3])]
                )
            }
        }
        try store.setDraft("half a thought", conversationID: conversation)
        try groups.addPendingKeyRecipients(groupID: Self.groupID, [Self.peer])
        try groups.setAvatar(groupID: Self.groupID, jpeg: Data([0xFF, 0xD8]), attachmentId: UUID().uuidString)
        try store.recordGroupDisbandPending(Self.groupID, receivedAt: 15)
    }

    private func count(_ sql: String, _ arguments: StatementArguments = []) throws -> Int {
        try XCTUnwrap(database).queue.read { db in try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0 }
    }

    func testAWipeRemovesEveryPartOfTheGroupAndNothingElse() throws {
        let seeded = try seed()
        let groupMessages = [seeded.text, seeded.attachment]

        let wipe = try XCTUnwrap(store).wipeGroup(id: Self.groupID.uppercased())

        XCTAssertEqual(wipe, GroupWipe(messageIDs: groupMessages, heldGroup: true))
        XCTAssertEqual(try count("SELECT COUNT(*) FROM conversations WHERE id = ?", [seeded.conversation]), 0)
        XCTAssertEqual(try count("SELECT COUNT(*) FROM messages WHERE conversation_id = ?", [seeded.conversation]), 0)
        let ids = StatementArguments(groupMessages)
        XCTAssertEqual(try count("SELECT COUNT(*) FROM reactions WHERE message_id IN (?, ?)", ids), 0, "reactions")
        XCTAssertEqual(try count("SELECT COUNT(*) FROM pins"), 0, "pins")
        XCTAssertEqual(try count("SELECT COUNT(*) FROM attachments WHERE message_id IN (?, ?)", ids), 0, "files")
        XCTAssertEqual(try count("SELECT COUNT(*) FROM extension_notified WHERE message_id IN (?, ?)", ids), 0)
        XCTAssertEqual(try count("SELECT COUNT(*) FROM groups"), 0, "the group row and its key")
        XCTAssertEqual(try count("SELECT COUNT(*) FROM group_members"), 0, "the roster")
        XCTAssertEqual(try count("SELECT COUNT(*) FROM group_key_pending"), 0, "the owed keys")
        XCTAssertEqual(try count("SELECT COUNT(*) FROM group_avatars"), 0, "the photo")
        XCTAssertEqual(try count("SELECT COUNT(*) FROM sender_keys"), 0, "the sender keys")
        XCTAssertEqual(try count("SELECT COUNT(*) FROM group_disband_pending"), 0, "the pending disband")
        XCTAssertEqual(try count("SELECT COUNT(*) FROM messages WHERE kind = 'system'"), 0, "a system row was left")
        XCTAssertNil(try XCTUnwrap(groups).group(id: Self.groupID))
        XCTAssertTrue(try XCTUnwrap(store).isGroupWiped(Self.groupID))
        // The attachment file went after the commit, by the id read before the cascade took its row.
        XCTAssertEqual(attachments.removed, [seeded.attachment])
        XCTAssertEqual(attachments.removedFileIDs, [[Self.fileID]])
        XCTAssertFalse(FileManager.default.fileExists(atPath: seeded.file.path), "the attachment file is still on disk")
        // The sender's 1:1 chat is untouched.
        XCTAssertEqual(try count("SELECT COUNT(*) FROM messages WHERE conversation_id = ?", [seeded.direct]), 1)
        XCTAssertEqual(try count("SELECT COUNT(*) FROM conversations"), 1)
    }

    func testAWipeIsIdempotentAndAnUnheldGroupOnlyGetsItsTombstone() throws {
        _ = try seed()
        let store = try XCTUnwrap(store)
        _ = try store.wipeGroup(id: Self.groupID)

        XCTAssertEqual(try store.wipeGroup(id: Self.groupID), GroupWipe(messageIDs: [], heldGroup: false))
        XCTAssertEqual(attachments.removed.count, 1, "a second wipe removed files again")

        let unknown = UUID().uuidString.lowercased()
        XCTAssertEqual(try store.wipeGroup(id: unknown), GroupWipe(messageIDs: [], heldGroup: false))
        XCTAssertTrue(try store.isGroupWiped(unknown))
        XCTAssertEqual(try count("SELECT COUNT(*) FROM conversations"), 1, "the 1:1 chat went")
    }

    /// A group holding more messages than the connection's bound-variable limit is still wiped: the file read, the
    /// account-state prune and the extension-marker delete are conversation-scoped, never one bound variable per
    /// message. The limit is lowered to SQLite's historical 999 on this test's one connection so the group stays small.
    func testAGroupLongerThanTheBoundVariableLimitIsWiped() throws {
        let seeded = try seed()
        let fillerCount = 1000
        try XCTUnwrap(database).queue.write { db in
            sqlite3_limit(db.sqliteConnection, SQLITE_LIMIT_VARIABLE_NUMBER, 999)
            try db.execute(
                sql: """
                WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
                INSERT INTO messages (id, conversation_id, timestamp, body, kind)
                SELECT 'filler-' || i, ?, 100 + i, 'filler', 'text' FROM n
                """,
                arguments: [fillerCount, seeded.conversation]
            )
            try db.execute(sql: "INSERT INTO extension_notified (message_id) VALUES ('filler-1')")
        }

        let wipe = try XCTUnwrap(store).wipeGroup(id: Self.groupID)

        XCTAssertEqual(wipe.messageIDs.count, fillerCount + 2)
        XCTAssertEqual(try count("SELECT COUNT(*) FROM messages WHERE conversation_id = ?", [seeded.conversation]), 0)
        XCTAssertEqual(try count("SELECT COUNT(*) FROM extension_notified"), 0, "an extension marker survived")
        XCTAssertEqual(attachments.removed, [seeded.attachment])
        XCTAssertTrue(try XCTUnwrap(store).isGroupWiped(Self.groupID))
        XCTAssertEqual(try store?.pendingGroupDisbands(), [])
    }

    /// All or none: a failure at the wipe's LAST statement (the tombstone insert, aborted by a temporary trigger) rolls
    /// back every delete before it — the conversation, messages, sender keys and files all survive.
    func testAFailedWipeDeletesNothing() throws {
        let seeded = try seed()
        let database = try XCTUnwrap(database)
        try database.queue.write { db in
            try db.execute(sql: """
            CREATE TEMP TRIGGER refuse_tombstone BEFORE INSERT ON wiped_groups
            BEGIN SELECT RAISE(ABORT, 'injected'); END
            """)
        }

        XCTAssertThrowsError(try XCTUnwrap(store).wipeGroup(id: Self.groupID))

        XCTAssertEqual(try count("SELECT COUNT(*) FROM conversations WHERE id = ?", [seeded.conversation]), 1)
        XCTAssertEqual(try count("SELECT COUNT(*) FROM messages WHERE conversation_id = ?", [seeded.conversation]), 2)
        XCTAssertEqual(try count("SELECT COUNT(*) FROM reactions"), 1)
        XCTAssertEqual(try count("SELECT COUNT(*) FROM pins"), 1)
        XCTAssertEqual(try count("SELECT COUNT(*) FROM sender_keys"), 2)
        XCTAssertEqual(try count("SELECT COUNT(*) FROM groups"), 1)
        XCTAssertEqual(try count("SELECT COUNT(*) FROM group_disband_pending"), 1)
        XCTAssertEqual(try XCTUnwrap(store).draft(conversationID: seeded.conversation), "half a thought")
        XCTAssertFalse(try XCTUnwrap(store).isGroupWiped(Self.groupID))
        XCTAssertTrue(attachments.removed.isEmpty, "a file went although its row survived")
        XCTAssertTrue(FileManager.default.fileExists(atPath: seeded.file.path))
    }

    /// The tombstone makes storage refuse every group kind naming the group: no placeholder group, no row.
    func testAWipedGroupIsNeverRecreatedByAGroupKindItNames() throws {
        _ = try seed()
        let store = try XCTUnwrap(store)
        _ = try store.wipeGroup(id: Self.groupID)

        let kinds: [IncomingContent] = [
            .groupText(groupID: Self.groupID, timestamp: 20, body: "late", quote: nil, expireTimerSeconds: nil),
            .groupKey(groupID: Self.groupID, key: Data(repeating: 9, count: 32), revision: 3),
            .senderKeyDistribution(groupID: Self.groupID),
        ]
        for (index, content) in kinds.enumerated() {
            let outcome = try store.apply(
                content, guid: "late-\(index)", sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: 20
            )
            XCTAssertEqual(outcome, .droppedForWipedGroup, "\(content)")
            XCTAssertTrue(try store.isProcessed(guid: "late-\(index)"))
        }
        XCTAssertNil(try XCTUnwrap(groups).group(id: Self.groupID), "the group was recreated")
        XCTAssertEqual(try count("SELECT COUNT(*) FROM conversations"), 1, "a conversation was created")
    }

    func testPendingDisbandsAreListedOldestFirstAndCleared() throws {
        let store = try XCTUnwrap(store)
        let later = UUID().uuidString.lowercased()
        try store.recordGroupDisbandPending(later, receivedAt: 20)
        try store.recordGroupDisbandPending(Self.groupID.uppercased(), receivedAt: 10)
        try store.recordGroupDisbandPending(Self.groupID, receivedAt: 30)

        XCTAssertEqual(try store.pendingGroupDisbands(), [Self.groupID, later])

        try store.clearGroupDisbandPending(Self.groupID)
        XCTAssertEqual(try store.pendingGroupDisbands(), [later])
        XCTAssertFalse(try store.isGroupWiped(Self.groupID), "clearing a pending disband is not a wipe")
    }
}
