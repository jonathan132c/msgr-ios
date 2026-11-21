import Foundation
import MsgrAPI
import MsgrCore
import MsgrStorage

/// Why a restore imported nothing. Payload-free: no case carries a key, a URL, a byte or a server body.
public enum BackupRestoreFailure: Error, Equatable, Sendable {
    /// The archive's FIRST chunk did not open: the recovery key is not the one this backup was made with.
    case wrongKey
    /// The server holds no backup for the key's backupId (404 / 401 on `GET /backups/info`): a key from another
    /// backup, or one that was turned off or expired. Shown the same as `wrongKey`.
    case noBackupForKey
    /// The backup exists but no archive was ever uploaded to it.
    case noArchive
    /// `GET /backups/info` or the archive download failed (offline, a 5xx, an unusable URL). Retryable.
    case downloadFailed
    /// A later chunk did not open — including the final one — so the downloaded archive is damaged.
    case corrupted
    /// Every chunk opened but the archive is not one this app can import: broken gzip, a bad header, a line the strict
    /// schema refuses, or a record that names something the archive does not hold.
    case invalidArchive
    /// The protected staging file or the encrypted store could not be written.
    case storeUnavailable
    /// A backup, tier change or another restore is running.
    case busy
    /// The restore was cancelled. Distinct from every failure: the user stopped it.
    case cancelled
}

/// What a restore imported.
public struct BackupRestoreOutcome: Sendable {
    public let tier: BackupTier
    public let conversations: Int
    public let messages: Int
    public let pointers: Int
    /// The media pass for the imported pointers; run it after registration continued (`BackupMediaRestore.run`).
    public let media: BackupMediaRestore
}

/// The secure-backup restore coordinator (MSGR-9.6-IOS; docs/secure-backups.md "Restore").
///
/// One `restore(recoveryKey:localAci:)`: derive the keys from the typed recovery key (`BackupKeys`), `GET
/// /backups/info` signed with the derived auth key (`BackupRequestSigner`; never a device credential), download the
/// archive from the presigned URL it returned through the attachment object transport — that GET signed with the same
/// derived auth key (`signedBackupGet`) — then `BackupReader` verifies
/// and decrypts it chunk by chunk while every record is STAGED as a line in a protected file of a fresh `restore-*`
/// run directory. Only after the whole archive verified (final chunk, gzip trailer, every line) is the staging file
/// imported in ONE transaction (`MessageStore.importRestoredBackup`).
///
/// Invariants:
/// - A wrong key, a corrupted or invalid archive, a failed download or a cancellation imports NOTHING: either the
///   failure happens before the transaction begins or it rolls the transaction back.
/// - Sessions, prekeys, identity keys, preferences and Keychain items are never written: registration regenerates the
///   protocol material afterwards (MSGR-4.4-IOS's `PreKeySetupModel`).
/// - Working memory is bounded: the archive streams from disk to the staging file and from there into the database.
/// - The run directory (staged plaintext lines included) and the downloaded object are deleted on every exit; a
///   process killed mid-restore skips that `defer`, so every restore first sweeps the `restore-*` / `backup-*`
///   directories an earlier killed run left behind (`BackupWorkDirectory`, while holding the ownership).
/// - One backup operation at a time per process (`BackupOperationOwnership`, `.busy`). Nothing here logs.
public struct BackupRestorer: Sendable {
    let database: MsgrDatabase
    private let client: MsgrClient
    private let transport: any AttachmentObjectTransport
    private let attachments: EncryptedAttachmentStore
    private let relayClient: MsgrClient?
    private let workDirectory: URL
    private let now: BackupRequestSigner.Clock
    private let claims: AttachmentDownloadClaims

    /// `client` needs no credential (backup routes never carry one). `relayClient` is the device-authenticated client
    /// the free tier's pointers are fetched through (nil: they stay `pending` for the regular attachment downloader).
    /// `workDirectory` holds each restore's protected run directory. `claims` are the process's shared attachment
    /// download claims, in which the media pass reserves the restored pointers before `restore` returns.
    public init(
        database: MsgrDatabase,
        client: MsgrClient,
        transport: any AttachmentObjectTransport,
        attachments: EncryptedAttachmentStore,
        relayClient: MsgrClient? = nil,
        workDirectory: URL,
        now: @escaping BackupRequestSigner.Clock = BackupRequestSigner.systemClock,
        claims: AttachmentDownloadClaims = AttachmentDownloadClaims()
    ) {
        self.database = database
        self.client = client
        self.transport = transport
        self.attachments = attachments
        self.relayClient = relayClient
        self.workDirectory = workDirectory
        self.now = now
        self.claims = claims
    }

    /// Restores the backup `recoveryKey` opens into this store; `localAci` is this account's aci, so the archive's
    /// messages from it become outgoing rows.
    public func restore(
        recoveryKey: RecoveryKey,
        localAci: String
    ) async throws(BackupRestoreFailure) -> BackupRestoreOutcome {
        guard BackupOperationOwnership.acquire() else { throw .busy }
        defer { BackupOperationOwnership.release() }
        // Holding the ownership, no live run exists: a killed earlier run's staged plaintext goes before anything else.
        BackupWorkDirectory.sweepAbandonedRuns(in: workDirectory)
        let keys: BackupKeys
        do {
            keys = try BackupKeys(recoveryKey: recoveryKey)
        } catch {
            throw .wrongKey
        }
        let signer = BackupRequestSigner(keys: keys, now: now)
        let url = try await archiveURL(signer: signer)
        try checkCancelled()
        let downloaded: URL
        do {
            downloaded = try await transport.signedBackupGet(from: url, signer: signer)
        } catch {
            try checkCancelled()
            throw .downloadFailed
        }
        defer { try? FileManager.default.removeItem(at: downloaded) }
        let runDirectory = workDirectory.appendingPathComponent("restore-\(UUID().uuidString.lowercased())")
        defer { try? FileManager.default.removeItem(at: runDirectory) }
        let staging = runDirectory.appendingPathComponent("records", isDirectory: false)
        let summary = try stage(downloaded, archiveKey: keys.archiveKey, to: staging)
        let counts = try importStaged(staging, summary: summary, localAci: localAci.lowercased())
        let media = BackupMediaRestore(
            tier: summary.tier, keys: keys, database: database, client: client, transport: transport,
            attachments: attachments, relayClient: relayClient, now: now, claims: claims
        )
        // Before returning, so before registration continues and the shell's attachment downloader can start.
        media.reserve()
        return BackupRestoreOutcome(
            tier: summary.tier,
            conversations: counts.conversations,
            messages: counts.messages,
            pointers: counts.pointers,
            media: media
        )
    }

    /// `GET /backups/info` (signed) and the archive's validated presigned URL.
    private func archiveURL(signer: BackupRequestSigner) async throws(BackupRestoreFailure) -> URL {
        let info: BackupInfoResponse
        do throws(MsgrAPIError) {
            info = try await client.backupInfo(signer: signer)
        } catch .http(status: 404, body: _), .unauthorized {
            throw .noBackupForKey
        } catch {
            try checkCancelled()
            throw .downloadFailed
        }
        let url: URL?
        do {
            url = try info.archiveDownloadURL()
        } catch {
            throw .downloadFailed
        }
        guard let url else { throw .noArchive }
        return url
    }

    /// Verifies the whole object, writing every record's line to a new protected staging file.
    private func stage(
        _ object: URL, archiveKey: Data, to staging: URL
    ) throws(BackupRestoreFailure) -> BackupArchiveSummary {
        let output: FileHandle
        do {
            output = try ProtectedFile.create(at: staging)
        } catch {
            throw .storeUnavailable
        }
        defer { try? output.close() }
        do {
            return try BackupReader(archiveKey: archiveKey).read(objectAt: object) { record throws(BackupReadFailure) in
                do {
                    try ProtectedFile.write(Data((record.line + "\n").utf8), to: output)
                } catch {
                    throw .io
                }
            }
        } catch .wrongKey {
            throw .wrongKey
        } catch .corrupted {
            throw .corrupted
        } catch .invalidArchive {
            throw .invalidArchive
        } catch .cancelled {
            throw .cancelled
        } catch {
            throw .storeUnavailable
        }
    }

    private func checkCancelled() throws(BackupRestoreFailure) {
        if Task.isCancelled {
            throw .cancelled
        }
    }
}
