import Foundation
import GRDB
import MsgrCore
@testable import MsgrStorage
import XCTest

final class BackupMediaStoreTests: XCTestCase {
    func testPreviousHeadBackfillsOnlyAnEstablishedFreeProvider() throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for tier in ["free", "paid"] {
            let queue = try DatabaseQueue(path: directory.appendingPathComponent(tier).path)
            try MsgrMigrations.migrator.migrate(queue, upTo: "v19_backup_last_success")
            try queue.write { db in
                try db.execute(sql: """
                UPDATE preferences SET backup_state = 'on', backup_tier_intent = ?, backup_last_success_at = 42
                """, arguments: [tier])
            }
            try MsgrMigrations.migrator.migrate(queue)
            try queue.read { db in
                let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM preferences"))
                XCTAssertEqual(row["backup_active_tier"] as String?, tier == "free" ? "free" : nil)
                XCTAssertEqual(row["backup_last_success_at"] as Int64?, 42)
                XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM backup_media_uploads"), 0)
            }
        }
    }

    func testCompletionSurvivesReopenAndIsScopedToBackupAndAttachment() throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let keychain = Fixture.registeredKeychain()
        let url = Fixture.databaseURL(in: directory)
        let backupID = Data(repeating: 1, count: 16)
        let value = BackupMediaCompletion(
            nonce: Data(repeating: 2, count: 12), digest: Data(repeating: 3, count: 32),
            sealedLength: 35, plaintextLength: 7, completedAt: 42
        )
        do {
            let database = try MsgrDatabase.open(at: url, keychain: keychain)
            try BackupMediaStore(database: database).record(value, backupID: backupID, attachmentID: "a")
        }
        let reopened = try MsgrDatabase.open(at: url, keychain: keychain)
        let store = BackupMediaStore(database: reopened)
        XCTAssertEqual(try store.completion(backupID: backupID, attachmentID: "a"), value)
        XCTAssertNil(try store.completion(backupID: Data(repeating: 4, count: 16), attachmentID: "a"))
        XCTAssertNil(try store.completion(backupID: backupID, attachmentID: "b"))
        let columns = try reopened.queue.read { db in try db.columns(in: "backup_media_uploads").map(\.name) }
        XCTAssertFalse(columns.contains { $0.contains("key") || $0.contains("plaintext_file") })
    }

    func testPaidInventoryUsesArchiveEligibility() throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: directory), keychain: Fixture.registeredKeychain()
        )
        let conversations = ConversationStore(database: database)
        try conversations.insertConversation(NewConversation(
            id: "c", kind: .direct, title: nil, recipientAci: UUID().uuidString, timerSeconds: 0
        ))
        let messages = MessageStore(database: database)
        var expected = Set<String>()
        let timers: [Int?] = [nil, 0, 86399, 86400]
        for (index, timer) in timers.enumerated() {
            let id = UUID().uuidString.lowercased()
            let messageID = try messages.insertOutgoingAttachment(
                conversationID: "c", body: nil, attachments: [NewAttachment(
                    remoteID: id, contentType: "image/jpeg", size: 4, digest: Data(count: 32), state: .pending
                )], timestamp: Int64(index)
            )
            try database.queue.write { db in
                try db.execute(
                    sql: "UPDATE messages SET expire_timer_seconds = ? WHERE id = ?", arguments: [timer, messageID]
                )
            }
            if timer != 86399 {
                expected.insert(id)
            }
        }
        for mixed in [false, true] {
            let once = NewAttachment(
                remoteID: UUID().uuidString, contentType: "image/jpeg", size: 4, viewOnce: true,
                digest: Data(count: 32), state: .pending
            )
            let normal = NewAttachment(
                remoteID: UUID().uuidString, contentType: "image/jpeg", size: 4,
                digest: Data(count: 32), state: .pending
            )
            try messages.insertOutgoingAttachment(
                conversationID: "c", body: nil, attachments: mixed ? [normal, once] : [once], timestamp: 5
            )
        }
        let rows = try BackupMediaStore(database: database).eligible()
        XCTAssertEqual(Set(rows.compactMap(\.attachmentID)), expected)
        let page = try BackupMediaStore(database: database).eligible(limit: 1)
        let after = try BackupMediaStore(database: database).eligible(after: XCTUnwrap(page.last).rowID)
        XCTAssertEqual(page.count + after.count, expected.count)
    }

    func testInvalidCompletionFailsAndDuplicateAcknowledgementKeepsOriginalMetadata() throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: directory), keychain: Fixture.registeredKeychain()
        )
        let store = BackupMediaStore(database: database)
        let backupID = Data(repeating: 1, count: 16)
        let id = UUID().uuidString.lowercased()
        let invalid = BackupMediaCompletion(
            nonce: Data(count: 11), digest: Data(count: 32), sealedLength: 35, plaintextLength: 7, completedAt: 42
        )
        XCTAssertThrowsError(try store.record(invalid, backupID: backupID, attachmentID: id)) {
            XCTAssertEqual($0 as? MsgrStorageError, .writeFailed)
        }
        XCTAssertNil(try store.completion(backupID: backupID, attachmentID: id))

        let original = BackupMediaCompletion(
            nonce: Data(repeating: 2, count: 12), digest: Data(repeating: 3, count: 32),
            sealedLength: 35, plaintextLength: 7, completedAt: 42
        )
        let duplicate = BackupMediaCompletion(
            nonce: Data(repeating: 4, count: 12), digest: Data(repeating: 5, count: 32),
            sealedLength: 35, plaintextLength: 7, completedAt: 84
        )
        try store.record(original, backupID: backupID, attachmentID: id)
        try store.record(duplicate, backupID: backupID, attachmentID: id)
        XCTAssertEqual(try store.completion(backupID: backupID, attachmentID: id), original)
    }

    func testPageJoinsOnlyItsBackupCompletionsAndKeepsUnacknowledgedFiles() throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: directory), keychain: Fixture.registeredKeychain()
        )
        try ConversationStore(database: database).ensureNoteToSelf()
        let messages = MessageStore(database: database)
        let ids = [UUID().uuidString.lowercased(), UUID().uuidString.lowercased()]
        let messageID = try messages.insertOutgoingAttachment(
            conversationID: ConversationStore.noteToSelfID, body: nil,
            attachments: ids.map {
                NewAttachment(remoteID: $0, contentType: "image/jpeg", size: 7, digest: Data(count: 32), state: .stored)
            }, timestamp: 1
        )
        let textID = try messages.insertOutgoing(
            conversationID: ConversationStore.noteToSelfID, body: "text only", quote: nil, timestamp: 2
        )
        let store = BackupMediaStore(database: database)
        let firstBackup = Data(repeating: 1, count: 16)
        let secondBackup = Data(repeating: 2, count: 16)
        let completion = BackupMediaCompletion(
            nonce: Data(repeating: 3, count: 12), digest: Data(repeating: 4, count: 32),
            sealedLength: 35, plaintextLength: 7, completedAt: 42
        )
        try store.record(completion, backupID: firstBackup, attachmentID: ids[0])
        try store.record(completion, backupID: secondBackup, attachmentID: ids[1])

        let rows = try store.files(messageIDs: [textID, messageID], backupID: firstBackup)
        XCTAssertEqual(rows.compactMap(\.attachmentID), ids)
        XCTAssertEqual(rows.map(\.messageID), [messageID, messageID])
        XCTAssertEqual(rows.map(\.completion), [completion, nil])
        XCTAssertEqual(rows.map(\.transportDigest), [Data(count: 32), Data(count: 32)])
        XCTAssertEqual(try store.eligible(backupID: secondBackup).map(\.completion), [nil, completion])
        XCTAssertEqual(try store.files(messageIDs: [textID], backupID: firstBackup).count, 0)
        XCTAssertEqual(try store.files(messageIDs: [], backupID: firstBackup).count, 0)
    }
}
