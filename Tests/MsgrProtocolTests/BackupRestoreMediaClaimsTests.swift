import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import MsgrStorage
import XCTest

/// MSGR-9.6-IOS: the restore's media pass and the regular `AttachmentDownloader` share ONE `AttachmentDownloadClaims`.
/// Every restored pointer is reserved before `restore` returns — so before registration continues and the shell's
/// downloader starts — and released only once the media pass decided it (or stopped), so the downloader can never
/// treat a paid backup object as an expired relay attachment and fail the row the media pass would have restored.
@MainActor
final class BackupRestoreMediaClaimsTests: XCTestCase {
    private static let localAci = BackupArchiveSeed.localAci
    private static let id = "6c1f5d2b-3a4e-4f7b-8c9d-8e2f1a3b4c5d"
    private static let plaintext = Data("restored-claims-sentinel-0123456789".utf8)

    private struct Rig {
        let database: MsgrDatabase
        let files: EncryptedAttachmentStore
        let server: BackupRestoreStub.Server
        let claims: AttachmentDownloadClaims
        let restorer: BackupRestorer
    }

    /// A paid archive holding one incoming pointer, its object stored in the backup's media store.
    private func rig() throws -> Rig {
        let root = try BackupRestoreFixture.directory(self)
        let database = try BackupRestoreFixture.database(in: root.appendingPathComponent("store"))
        let files = EncryptedAttachmentStore(root: root.appendingPathComponent("attachments"))
        let server = BackupRestoreStub.Server()
        server.tier = BackupTier.paid.rawValue
        try server.register(keys: BackupKeys(recoveryKey: BackupRestoreFixture.vectorKey))
        let (pointer, object) = try paidObject(in: root)
        server.store("/media/" + Self.id, object)
        try server.store("/archive", BackupRestoreFixture.seal([
            BackupArchiveRecord.header(createdAt: 1_760_000_000_000, tier: .paid).line,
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
        let claims = AttachmentDownloadClaims()
        let restorer = BackupRestorer(
            database: database, client: server.client, transport: server.transport, attachments: files,
            workDirectory: root.appendingPathComponent("work"), claims: claims
        )
        return Rig(database: database, files: files, server: server, claims: claims, restorer: restorer)
    }

    private func paidObject(in directory: URL) throws -> (ContentDocument.Attachment, Data) {
        let sourceKey = AttachmentCipher.generateKey()
        let sourceNonce = AttachmentCipher.generateNonce()
        let source = directory.appendingPathComponent("source")
        _ = try AttachmentCipher.seal(Self.plaintext, to: source, key: sourceKey, nonce: sourceNonce)
        let mediaKey = try BackupKeys(recoveryKey: BackupRestoreFixture.vectorKey).mediaKey(attachmentId: Self.id)
        let destination = directory.appendingPathComponent("object")
        let completion = try BackupPaidMedia.reencrypt(
            BackupMediaSourceFile(
                url: source, key: sourceKey, nonce: sourceNonce, expectedSize: Int64(Self.plaintext.count)
            ),
            mediaKey: mediaKey, nonce: AttachmentCipher.generateNonce(), to: destination
        )
        let pointer = ContentDocument.Attachment(
            attachmentId: Self.id, contentType: "application/octet-stream", digest: completion.digest,
            key: mediaKey, nonce: completion.nonce, size: completion.plaintextLength, viewOnce: false
        )
        return try (pointer, Data(contentsOf: destination))
    }

    /// The shell's downloader, device-authenticated against the relay (which holds no such object: 404).
    private func downloader(_ rig: Rig) -> AttachmentDownloader {
        let relay = MsgrClient(
            baseURL: rig.server.baseURL,
            credential: DeviceCredential(aci: Self.localAci, deviceId: 1, password: "test"),
            session: rig.server.session
        )
        return AttachmentDownloader(
            messages: MessageStore(database: rig.database), client: relay, transport: rig.server.transport,
            store: rig.files, claims: rig.claims, isProtectedDataAvailable: { true }
        )
    }

    private var relayRequests: (Rig) -> Int {
        { rig in rig.server.requests.filter { ($0.url?.path() ?? "").hasPrefix("/v1/attachments/") }.count }
    }

    func testTheDownloaderNeverTouchesAReservedPointerBeforeTheMediaPassRestoresIt() async throws {
        let rig = try rig()
        let outcome = try await rig.restorer.restore(
            recoveryKey: BackupRestoreFixture.vectorKey, localAci: Self.localAci
        )
        // Registration continued: the shell's downloader runs before the detached media pass started.
        let early = await downloader(rig).downloadPending()
        XCTAssertEqual(early, AttachmentDownloadReport(), "the downloader processed a reserved restored pointer")
        XCTAssertEqual(relayRequests(rig), 0, "a paid backup object was fetched from the relay")
        let report = await outcome.media.run()
        XCTAssertEqual(report, BackupMediaRestoreReport(restored: 1))
        let rows = try RestoredAttachmentRow.all(rig.database)
        XCTAssertEqual(rows.map(\.state), [AttachmentState.stored.rawValue])
        XCTAssertEqual(try rig.files.read(XCTUnwrap(rows.first?.file)), Self.plaintext)
    }

    func testACancelledMediaPassReleasesEveryReservation() async throws {
        let rig = try rig()
        let outcome = try await rig.restorer.restore(
            recoveryKey: BackupRestoreFixture.vectorKey, localAci: Self.localAci
        )
        let key = try AttachmentDownloadClaims.key(messageID: pendingMessageID(rig), position: 0)
        XCTAssertFalse(rig.claims.claim(key, ignoringCooldown: true), "restore returned without reserving the pointer")
        let media = outcome.media
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return await media.run()
        }
        let report = await task.value
        XCTAssertEqual(report, BackupMediaRestoreReport())
        XCTAssertEqual(try RestoredAttachmentRow.all(rig.database).map(\.state), [AttachmentState.pending.rawValue])
        XCTAssertTrue(rig.claims.claim(key, ignoringCooldown: true), "a stopped media pass left the pointer claimed")
        rig.claims.release(key)
    }

    func testReleasingAnUnrunReservationFreesThePointers() async throws {
        let rig = try rig()
        let outcome = try await rig.restorer.restore(
            recoveryKey: BackupRestoreFixture.vectorKey, localAci: Self.localAci
        )
        let key = try AttachmentDownloadClaims.key(messageID: pendingMessageID(rig), position: 0)
        outcome.media.releaseReservation()
        XCTAssertTrue(rig.claims.claim(key, ignoringCooldown: true), "a dropped media pass left the pointer claimed")
        rig.claims.release(key)
    }

    private func pendingMessageID(_ rig: Rig) throws -> String {
        try XCTUnwrap(MessageStore(database: rig.database).pendingDownloads(conversationID: nil).first?.messageID)
    }
}
