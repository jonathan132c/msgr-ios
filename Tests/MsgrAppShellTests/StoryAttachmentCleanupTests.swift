import Foundation
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
@testable import MsgrStorage
import XCTest

final class StoryAttachmentCleanupTests: XCTestCase {
    func testExpiryRemovesAssociatedEncryptedFileAfterCommit() throws {
        let fixture = try StoryExpiryFixture.make()
        defer { fixture.close() }
        let files = EncryptedAttachmentStore(root: fixture.root.appendingPathComponent("attachments"))
        let sealed = try files.storeOutgoing(plaintext: Data("downloaded story".utf8))
        try insertPhoto(fixture, age: 86_399_000, guid: "file", localFileID: sealed.fileID)
        try fixture.store.associateLocalFile(
            authorAci: StoryExpiryFixture.author,
            timestamp: StoryExpiryFixture.now - 86_399_000,
            fileID: sealed.fileID
        )
        let remover = EncryptedAttachmentFileRemover(store: files)
        let store = StoryStore(database: fixture.database, attachmentFiles: remover)
        XCTAssertTrue(try exists(sealed.fileID, in: files))
        XCTAssertEqual(try store.deleteExpired(now: StoryExpiryFixture.now + 1000), 1)
        XCTAssertFalse(try exists(sealed.fileID, in: files))
        XCTAssertTrue(try store.referencedLocalFileIDs().isEmpty)
    }

    func testRollbackKeepsFileAndAtomicDisableClearsItAfterCommit() throws {
        let fixture = try StoryExpiryFixture.make()
        defer { fixture.close() }
        let files = EncryptedAttachmentStore(root: fixture.root.appendingPathComponent("attachments"))
        let sealed = try files.storeOutgoing(plaintext: Data("keep on rollback".utf8))
        try insertPhoto(fixture, age: 0, guid: "file", localFileID: sealed.fileID)
        try fixture.store.associateLocalFile(
            authorAci: StoryExpiryFixture.author,
            timestamp: StoryExpiryFixture.now,
            fileID: sealed.fileID
        )
        let preferences = PreferencesStore(
            database: fixture.database,
            attachmentFiles: EncryptedAttachmentFileRemover(store: files)
        )
        try fixture.database.queue.write { db in
            try db.execute(sql: """
            CREATE TEMP TRIGGER fail_story_clear BEFORE DELETE ON stories
            BEGIN SELECT RAISE(ABORT, 'injected'); END
            """)
        }
        var off = PrivacyPreferences.defaults
        off.stories = false
        XCTAssertThrowsError(try preferences.write(off))
        XCTAssertTrue(try exists(sealed.fileID, in: files))
        XCTAssertTrue(try preferences.read().stories)
        try fixture.database.queue.write { try $0.execute(sql: "DROP TRIGGER fail_story_clear") }
        try preferences.write(off)
        XCTAssertFalse(try exists(sealed.fileID, in: files))
        XCTAssertTrue(try fixture.store.records().isEmpty)
    }

    func testOrphanSweepPreservesReferencedStoriesAndRetriesAbandonedFiles() throws {
        let fixture = try StoryExpiryFixture.make()
        defer { fixture.close() }
        let files = EncryptedAttachmentStore(root: fixture.root.appendingPathComponent("attachments"))
        let referenced = try files.storeOutgoing(plaintext: Data("referenced".utf8))
        let abandoned = try files.storeOutgoing(plaintext: Data("abandoned".utf8))
        try insertPhoto(fixture, age: 0, guid: "reference", localFileID: referenced.fileID)
        try fixture.store.associateLocalFile(
            authorAci: StoryExpiryFixture.author,
            timestamp: StoryExpiryFixture.now,
            fileID: referenced.fileID
        )
        let old = Date().addingTimeInterval(-7200)
        for file in [referenced.fileID, abandoned.fileID] {
            let url = try XCTUnwrap(files.url(for: file))
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        let removed = EncryptedAttachmentFileRemover(store: files).removeOrphans(in: fixture.database, now: Date())
        XCTAssertEqual(removed, [abandoned.fileID])
        XCTAssertTrue(try exists(referenced.fileID, in: files))
    }

    /// Whether the sealed file `fileID` names is on disk; a malformed id fails the test instead of reading "absent".
    private func exists(_ fileID: String, in files: EncryptedAttachmentStore) throws -> Bool {
        try FileManager.default.fileExists(atPath: XCTUnwrap(files.url(for: fileID)).path)
    }

    private func insertPhoto(_ fixture: StoryExpiryFixture, age: Int64, guid: String, localFileID: String) throws {
        let remoteID = UUID().uuidString.lowercased()
        XCTAssertNotEqual(remoteID, localFileID, "remote attachment ids are never local encrypted file ids")
        let pointer: [String: Any] = [
            "attachmentId": remoteID, "contentType": "image/jpeg", "size": 16, "viewOnce": false,
            "key": Data(repeating: 1, count: 32).base64EncodedString(),
            "nonce": Data(repeating: 2, count: 12).base64EncodedString(),
            "digest": Data(repeating: 3, count: 32).base64EncodedString(),
        ]
        let bytes = try JSONSerialization.data(withJSONObject: pointer, options: [.sortedKeys])
        let json = try XCTUnwrap(String(data: bytes, encoding: .utf8))
        let reason = try fixture.store.receive(NewStory(
            timestamp: StoryExpiryFixture.now - age, attachmentJSON: json
        ), authorAci: StoryExpiryFixture.author, guid: guid, receivedAt: StoryExpiryFixture.now)
        XCTAssertNil(reason)
    }
}
