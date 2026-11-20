import CryptoKit
import Foundation
import GRDB
import MsgrAPI
import MsgrCore
import MsgrProtocol
@testable import MsgrStorage
import XCTest

@MainActor
final class BackupPaidRunnerTests: XCTestCase {
    private func fixture() throws -> BackupPaidFixture {
        let fixture = try BackupPaidFixture()
        let root = fixture.root
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return fixture
    }

    func testTwoAttachmentsUploadOnceAcrossRuns() async throws {
        let fixture = try fixture()
        try await fixture.runner().run()
        XCTAssertEqual(fixture.server.mediaPuts.count, 2)
        for (index, id) in BackupPaidFixture.ids.enumerated() {
            let object = try XCTUnwrap(fixture.server.uploaded["/media/" + id])
            let completion = try XCTUnwrap(BackupMediaStore(database: fixture.database).completion(
                backupID: fixture.keys.backupId, attachmentID: id
            ))
            XCTAssertEqual(try BackupPaidMedia.open(
                object, key: fixture.keys.mediaKey(attachmentId: id), nonce: completion.nonce, digest: completion.digest
            ), BackupPaidFixture.plaintexts[index])
            XCTAssertNil(object.range(of: BackupPaidFixture.plaintexts[index]))
        }
        try await fixture.runner().run()
        XCTAssertEqual(fixture.server.mediaPuts.count, 2)
        let reopened = try MsgrDatabase.open(
            at: fixture.root.appendingPathComponent(MsgrDatabase.fileName), keychain: fixture.keychain
        )
        // Remove the local ciphertext: acknowledged objects must be reused before reading their old source.
        try FileManager.default.removeItem(at: fixture.attachments.root)
        try await fixture.runner(database: reopened).run()
        XCTAssertEqual(fixture.server.mediaPuts.count, 2)
        let archive = try XCTUnwrap(fixture.server.uploaded["/archive"])
        let records = try BackupArchive.lines(ofObject: archive, key: fixture.keys.archiveKey)
            .compactMap(BackupArchiveRecord.init(line:))
        guard case .header(_, .paid) = records.first else { return XCTFail("archive is not paid") }
        let pointers = records.flatMap { record -> [ContentDocument.Attachment] in
            if case let .message(message) = record {
                return message.attachments
            }
            return []
        }
        XCTAssertEqual(Set(pointers.map(\.attachmentId)), Set(BackupPaidFixture.ids))
        for pointer in pointers {
            let object = try XCTUnwrap(fixture.server.uploaded["/media/" + pointer.attachmentId])
            XCTAssertEqual(pointer.key, try fixture.keys.mediaKey(attachmentId: pointer.attachmentId))
            XCTAssertEqual(pointer.digest, Data(SHA256.hash(data: object)))
            XCTAssertEqual(pointer.nonce, Data(object.prefix(12)))
        }
    }

    func testPartialFailureRetriesOnlyMissingMedia() async throws {
        let fixture = try fixture()
        let preferences = PreferencesStore(database: fixture.database)
        try preferences.recordBackupSuccess(at: 42)
        fixture.server.fail("/media/" + BackupPaidFixture.ids[1])
        let first = "/media/" + BackupPaidFixture.ids[0]
        let firstArrived = expectation(description: "first media PUT is held before its acknowledgement")
        fixture.server.hold(first) { firstArrived.fulfill() }
        defer { fixture.server.release(first) }
        let run = Task { try await fixture.runner().run() }
        await fulfillment(of: [firstArrived], timeout: 5)
        XCTAssertNil(try BackupMediaStore(database: fixture.database).completion(
            backupID: fixture.keys.backupId, attachmentID: BackupPaidFixture.ids[0]
        ))
        XCTAssertEqual(try preferences.readBackupLastSuccess(), 42)
        fixture.server.release(first)
        do {
            _ = try await run.value
            XCTFail("second PUT failure must fail backup")
        } catch { XCTAssertEqual(error as? BackupRunFailure, .uploadFailed) }
        let store = BackupMediaStore(database: fixture.database)
        XCTAssertNotNil(try store.completion(backupID: fixture.keys.backupId, attachmentID: BackupPaidFixture.ids[0]))
        XCTAssertNil(try store.completion(backupID: fixture.keys.backupId, attachmentID: BackupPaidFixture.ids[1]))
        XCTAssertEqual(try preferences.readBackupLastSuccess(), 42)
        XCTAssertNil(fixture.server.uploaded["/archive"])
        fixture.server.fail(nil)
        let reopened = try MsgrDatabase.open(
            at: fixture.root.appendingPathComponent(MsgrDatabase.fileName), keychain: fixture.keychain
        )
        try await fixture.runner(database: reopened).run()
        XCTAssertEqual(fixture.server.mediaPuts.map { $0.url?.path() }, [
            "/media/" + BackupPaidFixture.ids[0], "/media/" + BackupPaidFixture.ids[1],
            "/media/" + BackupPaidFixture.ids[1],
        ])
        XCTAssertGreaterThan(try XCTUnwrap(preferences.readBackupLastSuccess()), 42)
    }

    func testCompletionWaitsForMediaAndArchiveAcknowledgements() async throws {
        let fixture = try fixture()
        let preferences = PreferencesStore(database: fixture.database)
        try preferences.recordBackupSuccess(at: 42)
        let mediaArrived = expectation(description: "second media PUT arrived and is held before acknowledgement")
        let archiveArrived = expectation(description: "archive PUT arrived and is held before acknowledgement")
        let media = "/media/" + BackupPaidFixture.ids[1]
        fixture.server.hold(media) { mediaArrived.fulfill() }
        fixture.server.hold("/archive") { archiveArrived.fulfill() }
        defer {
            fixture.server.release(media)
            fixture.server.release("/archive")
        }
        var didComplete = false
        let run = Task {
            let timestamp = try await fixture.runner().run()
            didComplete = true
            return timestamp
        }
        await fulfillment(of: [mediaArrived], timeout: 5)
        XCTAssertFalse(didComplete)
        XCTAssertEqual(try preferences.readBackupLastSuccess(), 42)
        XCTAssertNil(try BackupMediaStore(database: fixture.database).completion(
            backupID: fixture.keys.backupId, attachmentID: BackupPaidFixture.ids[1]
        ))
        fixture.server.release(media)
        await fulfillment(of: [archiveArrived], timeout: 5)
        XCTAssertFalse(didComplete)
        XCTAssertEqual(try preferences.readBackupLastSuccess(), 42)
        fixture.server.release("/archive")
        let completed = try await run.value
        XCTAssertTrue(didComplete)
        XCTAssertEqual(try preferences.readBackupLastSuccess(), completed)
    }

    func testArchiveFailureKeepsCompletedMedia() async throws {
        let fixture = try fixture()
        fixture.server.fail("/archive")
        do {
            try await fixture.runner().run()
            XCTFail("failed archive must fail backup")
        } catch { XCTAssertEqual(error, .uploadFailed) }
        XCTAssertNil(try PreferencesStore(database: fixture.database).readBackupLastSuccess())
        XCTAssertEqual(fixture.server.mediaPuts.count, 2)
        fixture.server.fail(nil)
        try await fixture.runner().run()
        XCTAssertEqual(fixture.server.mediaPuts.count, 2)
    }

    func testPaidArchiveQuotaFailureDoesNotReportAFreeTierLimit() async throws {
        let fixture = try fixture()
        fixture.server.fail("/v1/backups/upload-url", status: 413)
        do {
            try await fixture.runner().run()
            XCTFail("paid quota refusal must fail")
        } catch { XCTAssertEqual(error, .uploadFailed) }
        XCTAssertEqual(fixture.server.mediaPuts.count, 2)
        XCTAssertNil(try PreferencesStore(database: fixture.database).readBackupLastSuccess())
    }

    func testMissingLocalMediaNeverUploadsOrCompletes() async throws {
        let fixture = try fixture()
        try FileManager.default.removeItem(at: fixture.attachments.root)
        do {
            try await fixture.runner().run()
            XCTFail("missing media must fail")
        } catch { XCTAssertEqual(error, .uploadFailed) }
        XCTAssertEqual(fixture.server.mediaPuts.count, 0)
        XCTAssertNil(fixture.server.uploaded["/archive"])
        XCTAssertNil(try PreferencesStore(database: fixture.database).readBackupLastSuccess())
    }

    func testCorruptLocalMediaIsNeverUploaded() async throws {
        for corruption in ["wrong-key", "truncated", "bad-tag"] {
            let fixture = try fixture()
            let preferences = PreferencesStore(database: fixture.database)
            try preferences.recordBackupSuccess(at: 42)
            let row = try XCTUnwrap(BackupMediaStore(database: fixture.database).eligible().first)
            let local = try XCTUnwrap(row.localFile)
            let file = try XCTUnwrap(fixture.attachments.url(for: local.fileID))
            if corruption == "wrong-key" {
                try await fixture.database.queue.write { db in
                    try db.execute(sql: "UPDATE attachments SET file_key = ? WHERE remote_id = ?", arguments: [
                        Data(repeating: 0x99, count: 32), BackupPaidFixture.ids[0],
                    ])
                }
            } else {
                var ciphertext = try Data(contentsOf: file)
                if corruption == "truncated" {
                    ciphertext.removeLast()
                } else {
                    ciphertext[ciphertext.count - 1] ^= 1
                }
                try ciphertext.write(to: file)
            }
            do {
                try await fixture.runner().run()
                XCTFail("\(corruption) source completed the backup")
            } catch { XCTAssertEqual(error, .uploadFailed) }
            for id in BackupPaidFixture.ids {
                XCTAssertNil(try BackupMediaStore(database: fixture.database).completion(
                    backupID: fixture.keys.backupId, attachmentID: id
                ))
            }
            XCTAssertTrue(fixture.server.requests.isEmpty, "corrupt media reached the upload API")
            XCTAssertEqual(try preferences.readBackupLastSuccess(), 42)
            let work = fixture.root.appendingPathComponent("work")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), [])
        }
    }

    func testFreeSelectionNeverUploadsPaidMediaEvenWithRegisteredProvider() async throws {
        let fixture = try fixture()
        try PreferencesStore(database: fixture.database).writeBackupSetup(
            StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .free, activeTier: .free)
        )
        try await fixture.runner().run()
        XCTAssertEqual(fixture.server.mediaPuts.count, 0)
        XCTAssertEqual(fixture.server.requests.map { $0.url?.path() }, ["/v1/backups/upload-url", "/archive"])
    }

    func testExcludedAttachmentsNeverRequestPaidUploads() async throws {
        let fixture = try fixture()
        try await fixture.database.queue.write { db in
            try db.execute(sql: "UPDATE messages SET exclude_from_backup = 1")
        }
        try await fixture.runner().run()
        XCTAssertEqual(fixture.server.mediaPuts.count, 0)
        XCTAssertEqual(fixture.server.requests.map { $0.url?.path() }, ["/v1/backups/upload-url", "/archive"])
    }
}
