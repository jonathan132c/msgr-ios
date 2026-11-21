import Foundation
import GRDB
import MsgrAPI
import MsgrCore
import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-9.6-IOS AC6: archives produced by the PRODUCTION free and paid coordinators (`BackupRunner`, with the paid
/// provider constructed non-optionally — there is no way to build this paid round trip without it) restore correctly
/// on each tier. No handwritten success archive is used: the stub restores exactly the bytes the runner uploaded.
@MainActor
final class BackupRestoreRoundTripTests: XCTestCase {
    private func configure(
        _ database: MsgrDatabase, keychain: InMemoryKeychain, keys: BackupKeys, tier: BackupTier
    ) throws {
        try keychain.set(keys.backupId, for: .backupId)
        try keychain.set(keys.authKeyBytes, for: .backupAuthKey)
        try keychain.set(keys.archiveKey, for: .backupArchiveKey)
        try PreferencesStore(database: database).writeBackupSetup(
            StoredBackupSetup(state: .pendingFirstBackup, tierIntent: tier, activeTier: tier)
        )
    }

    func testTheFreeCoordinatorsArchiveRestoresTheSeedRowForRow() async throws {
        let root = try BackupRestoreFixture.directory(self)
        let keys = try BackupKeys(recoveryKey: BackupRestoreFixture.vectorKey)
        let keychain = InMemoryKeychain()
        let source = try BackupArchiveSeed.database(in: root.appendingPathComponent("source"), keychain: keychain)
        try configure(source, keychain: keychain, keys: keys, tier: .free)
        let server = BackupRestoreStub.Server()
        server.register(keys: keys)
        try await BackupRunner(
            database: source, keychain: keychain, client: server.client, transport: server.transport,
            localAci: BackupArchiveSeed.localAci, workDirectory: root.appendingPathComponent("backup-work")
        ).run()
        XCTAssertNotNil(server.object("/archive"), "the production coordinator uploaded no archive")

        let restored = try BackupRestoreFixture.database(in: root.appendingPathComponent("restored"))
        let outcome = try await BackupRestoreFixture.restorer(restored, server: server, directory: root)
            .restore(recoveryKey: BackupRestoreFixture.vectorKey, localAci: BackupArchiveSeed.localAci)
        XCTAssertEqual(outcome.tier, .free)
        let expected = try BackupRestoreFixture.archivedLines(source)
        XCTAssertEqual(try BackupRestoreFixture.archivedLines(restored), expected)
        XCTAssertEqual(try BackupRestoreFixture.protocolRowCount(restored), 0)
    }

    func testThePaidCoordinatorsArchiveAndMediaRestoreTheBytes() async throws {
        let root = try BackupRestoreFixture.directory(self)
        let keys = try BackupKeys(recoveryKey: BackupRestoreFixture.vectorKey)
        let keychain = InMemoryKeychain()
        let source = try MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName), keychain: keychain
        )
        let sourceFiles = EncryptedAttachmentStore(root: root.appendingPathComponent("source-attachments"))
        try ConversationStore(database: source).ensureNoteToSelf()
        for (index, id) in BackupPaidFixture.ids.enumerated() {
            let local = try sourceFiles.storeOutgoing(plaintext: BackupPaidFixture.plaintexts[index])
            try MessageStore(database: source).insertOutgoingAttachment(
                conversationID: ConversationStore.noteToSelfID, body: "caption \(index)", attachments: [NewAttachment(
                    remoteID: id, contentType: "application/octet-stream", fileName: "proof-\(index).bin",
                    size: Int64(BackupPaidFixture.plaintexts[index].count), digest: Data(count: 32),
                    localFile: local, state: .stored
                )], timestamp: 1_700_000_000_000 + Int64(index)
            )
        }
        try configure(source, keychain: keychain, keys: keys, tier: .paid)
        let server = BackupRestoreStub.Server()
        server.register(keys: keys)
        let provider = BackupPaidMediaProvider(
            database: source, attachments: sourceFiles, client: server.client, transport: server.transport
        )
        try await BackupRunner(
            database: source, keychain: keychain, client: server.client, transport: server.transport,
            localAci: BackupPaidFixture.localAci, workDirectory: root.appendingPathComponent("backup-work"),
            paidProvider: provider
        ).run()
        for id in BackupPaidFixture.ids {
            XCTAssertNotNil(server.object("/media/" + id), "the paid coordinator uploaded no media object \(id)")
        }

        let restored = try BackupRestoreFixture.database(in: root.appendingPathComponent("restored"))
        let files = EncryptedAttachmentStore(root: root.appendingPathComponent("restored-attachments"))
        let outcome = try await BackupRestoreFixture.restorer(
            restored, server: server, directory: root, attachments: files
        ).restore(recoveryKey: BackupRestoreFixture.vectorKey, localAci: BackupPaidFixture.localAci)
        XCTAssertEqual(outcome.tier, .paid)
        XCTAssertEqual(outcome.pointers, 2)
        let report = await outcome.media.run()
        XCTAssertEqual(report, BackupMediaRestoreReport(restored: 2))
        let rows = try Self.attachmentRows(restored)
        XCTAssertEqual(rows.count, 2)
        for (index, row) in rows.enumerated() {
            XCTAssertEqual(row.state, "stored")
            XCTAssertEqual(row.body, "caption \(index)")
            XCTAssertEqual(try files.read(XCTUnwrap(row.file)), BackupPaidFixture.plaintexts[index])
        }
        let mediaRoutes = server.verifiedSignedRequests.filter { $0.hasSuffix("/download-url") }
        XCTAssertEqual(Set(mediaRoutes), Set(BackupPaidFixture.ids.map { "GET /v1/backups/media/\($0)/download-url" }))
    }

    private nonisolated static func attachmentRows(_ database: MsgrDatabase) throws -> [RestoredAttachmentRow] {
        try RestoredAttachmentRow.all(database)
    }
}
