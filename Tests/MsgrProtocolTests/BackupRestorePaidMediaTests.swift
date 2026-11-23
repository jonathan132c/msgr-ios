import CryptoKit
import Foundation
import GRDB
import MsgrAPI
import MsgrCore
import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-9.6-IOS AC5: the restore's media pass on both tiers, measured on the store.
///
/// - Free: a pointer the relay no longer holds (404, past its 45 days) ends `failed` — the explicit unavailable-media
///   state — while its message's text stays readable; one it still holds is fetched and verified into the store.
/// - Paid: an object sealed by the PRODUCTION `BackupPaidMedia.reencrypt` comes back byte-equal under the
///   contract-derived media key; a digest that does not match refuses it before decrypting (unavailable, text kept),
///   and an object the backup does not hold (404) is unavailable too — a download failure, not a decrypt failure.
@MainActor
final class BackupRestorePaidMediaTests: XCTestCase {
    private static let localAci = BackupArchiveSeed.localAci
    private static let id = "5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c"
    private static let plaintext = Data("restored-media-sentinel-0123456789".utf8)

    private struct Rig {
        let database: MsgrDatabase
        let files: EncryptedAttachmentStore
        let server: BackupRestoreStub.Server
        let restorer: BackupRestorer
    }

    private func rig(tier: BackupTier, pointer: ContentDocument.Attachment, relay: Bool = false) throws -> Rig {
        let root = try BackupRestoreFixture.directory(self)
        let database = try BackupRestoreFixture.database(in: root.appendingPathComponent("store"))
        let files = EncryptedAttachmentStore(root: root.appendingPathComponent("attachments"))
        let server = BackupRestoreStub.Server()
        server.tier = tier.rawValue
        try server.register(keys: BackupKeys(recoveryKey: BackupRestoreFixture.vectorKey))
        try server.store("/archive", BackupRestoreFixture.seal([
            BackupArchiveRecord.header(createdAt: 1_760_000_000_000, tier: tier).line,
            BackupArchiveRecord.conversation(.init(
                id: "c1", kind: "direct", peerAci: BackupArchiveSeed.ana, groupId: nil, title: "Ana", pinned: false,
                muted: false, timerSeconds: 0
            )).line,
            BackupArchiveRecord.message(.init(
                conversationId: "c1", senderAci: BackupArchiveSeed.ana, timestamp: 1_700_000_000_000,
                body: "the text survives", quote: nil, status: "read", expireTimerSeconds: nil,
                attachments: [pointer]
            )).line,
        ]))
        let relayClient = relay ? MsgrClient(
            baseURL: server.baseURL,
            credential: DeviceCredential(aci: Self.localAci, deviceId: 1, password: "test"),
            session: server.session
        ) : nil
        return Rig(
            database: database, files: files, server: server,
            restorer: BackupRestoreFixture.restorer(
                database, server: server, directory: root, attachments: files, relayClient: relayClient
            )
        )
    }

    /// The one restored attachment row.
    private func state(_ rig: Rig) throws -> RestoredAttachmentRow {
        let rows = try RestoredAttachmentRow.all(rig.database)
        XCTAssertEqual(rows.count, 1)
        return try XCTUnwrap(rows.first)
    }

    private func restore(_ rig: Rig) async throws -> BackupMediaRestoreReport {
        try await rig.restorer.restore(recoveryKey: BackupRestoreFixture.vectorKey, localAci: Self.localAci).media.run()
    }

    // MARK: Free

    private func relayPointer() throws -> (ContentDocument.Attachment, Data) {
        let key = AttachmentCipher.generateKey()
        let nonce = AttachmentCipher.generateNonce()
        let ciphertext = try AttachmentCipher.seal(Self.plaintext, key: key, nonce: nonce)
        let pointer = ContentDocument.Attachment(
            attachmentId: Self.id, contentType: "image/jpeg", digest: Data(SHA256.hash(data: ciphertext)), key: key,
            nonce: nonce, size: Int64(Self.plaintext.count), viewOnce: false
        )
        return (pointer, ciphertext)
    }

    func testAnExpiredFreePointerIsUnavailableAndItsTextRemains() async throws {
        let (pointer, _) = try relayPointer()
        let rig = try rig(tier: .free, pointer: pointer, relay: true)
        let report = try await restore(rig)
        XCTAssertEqual(report, BackupMediaRestoreReport(unavailable: 1))
        let stored = try state(rig)
        XCTAssertEqual(stored.state, AttachmentState.failed.rawValue)
        XCTAssertEqual(stored.body, "the text survives")
        XCTAssertNil(stored.file)
    }

    func testALiveFreePointerIsFetchedAndVerifiedIntoTheStore() async throws {
        let (pointer, ciphertext) = try relayPointer()
        let rig = try rig(tier: .free, pointer: pointer, relay: true)
        rig.server.store("/relay/" + Self.id, ciphertext)
        let report = try await restore(rig)
        XCTAssertEqual(report, BackupMediaRestoreReport(restored: 1))
        let file = try XCTUnwrap(state(rig).file)
        XCTAssertEqual(try rig.files.read(file), Self.plaintext)
    }

    func testWithoutADeviceCredentialAFreePointerStaysPending() async throws {
        let (pointer, _) = try relayPointer()
        let rig = try rig(tier: .free, pointer: pointer)
        let report = try await restore(rig)
        XCTAssertEqual(report, BackupMediaRestoreReport(deferred: 1))
        XCTAssertEqual(try state(rig).state, AttachmentState.pending.rawValue)
    }

    // MARK: Paid

    /// The paid object, re-encrypted by the production codec from an ordinary sealed source file.
    private func paidObject() throws -> (ContentDocument.Attachment, Data) {
        let directory = try BackupRestoreFixture.directory(self)
        let sourceKey = AttachmentCipher.generateKey()
        let sourceNonce = AttachmentCipher.generateNonce()
        let source = directory.appendingPathComponent("source")
        _ = try AttachmentCipher.seal(Self.plaintext, to: source, key: sourceKey, nonce: sourceNonce)
        let mediaKey = try BackupKeys(recoveryKey: BackupRestoreFixture.vectorKey).mediaKey(attachmentId: Self.id)
        let nonce = AttachmentCipher.generateNonce()
        let destination = directory.appendingPathComponent("object")
        let completion = try BackupPaidMedia.reencrypt(
            BackupMediaSourceFile(
                url: source, key: sourceKey, nonce: sourceNonce, expectedSize: Int64(Self.plaintext.count)
            ),
            mediaKey: mediaKey, nonce: nonce, to: destination
        )
        let pointer = ContentDocument.Attachment(
            attachmentId: Self.id, contentType: "application/octet-stream", digest: completion.digest,
            key: mediaKey, nonce: completion.nonce, size: completion.plaintextLength, viewOnce: false
        )
        return try (pointer, Data(contentsOf: destination))
    }

    func testAPaidObjectRestoresItsBytesUnderTheContractDerivedKey() async throws {
        let (pointer, object) = try paidObject()
        let rig = try rig(tier: .paid, pointer: pointer)
        rig.server.store("/media/" + Self.id, object)
        let report = try await restore(rig)
        XCTAssertEqual(report, BackupMediaRestoreReport(restored: 1))
        let stored = try state(rig)
        XCTAssertEqual(stored.state, AttachmentState.stored.rawValue)
        XCTAssertEqual(try rig.files.read(XCTUnwrap(stored.file)), Self.plaintext)
        XCTAssertTrue(rig.server.verifiedSignedRequests.contains("GET /v1/backups/media/\(Self.id)/download-url"))
    }

    func testAPaidObjectWhoseDigestDoesNotMatchIsRefusedBeforeDecrypting() async throws {
        let (pointer, object) = try paidObject()
        var tampered = object
        tampered[tampered.count - 1] ^= 0x01
        let rig = try rig(tier: .paid, pointer: pointer)
        rig.server.store("/media/" + Self.id, tampered)
        let report = try await restore(rig)
        XCTAssertEqual(report, BackupMediaRestoreReport(unavailable: 1))
        let stored = try state(rig)
        XCTAssertEqual(stored.state, AttachmentState.failed.rawValue)
        XCTAssertEqual(stored.body, "the text survives")
        XCTAssertThrowsError(try BackupPaidMedia.open(
            tampered, key: pointer.key, nonce: pointer.nonce, digest: pointer.digest
        )) { XCTAssertEqual($0 as? BackupPaidMediaFailure, .digestMismatch) }
    }

    func testAPaidObjectTheBackupDoesNotHoldIsUnavailable() async throws {
        let (pointer, _) = try paidObject()
        let rig = try rig(tier: .paid, pointer: pointer)
        let report = try await restore(rig)
        XCTAssertEqual(report, BackupMediaRestoreReport(unavailable: 1))
        XCTAssertEqual(try state(rig).body, "the text survives")
        let paths = rig.server.requests.map { $0.url?.path() ?? "" }
        XCTAssertFalse(paths.contains("/media/" + Self.id), "no object GET without a download URL")
    }
}
