import Foundation
import MsgrAPI
import MsgrCore
import MsgrStorage

/// What one media pass did with the restored pointers.
public struct BackupMediaRestoreReport: Equatable, Sendable {
    /// Files now in the encrypted attachment store.
    public var restored = 0
    /// Files that will never come back — an expired free-tier relay object, a paid object the backup does not hold, or
    /// one whose digest, nonce or tag did not verify. Their rows are `failed` (shown as unavailable media); the message
    /// text around them is untouched.
    public var unavailable = 0
    /// Free-tier files left `pending` (offline, a 5xx, no device credential yet) for the regular attachment downloader.
    public var deferred = 0

    public init(restored: Int = 0, unavailable: Int = 0, deferred: Int = 0) {
        self.restored = restored
        self.unavailable = unavailable
        self.deferred = deferred
    }
}

/// The restore's media pass (MSGR-9.6-IOS; docs/secure-backups.md "Restore"), run after the archive was imported.
///
/// - Paid tier: every pointer is a backup media object. `GET /backups/media/{id}/download-url` (signed with the derived
///   auth key), the presigned GET, then `BackupPaidMedia.open` under the CONTRACT-DERIVED media key
///   (`BackupKeys.mediaKey(attachmentId:)` — never the key the pointer carries): the object's digest and nonce prefix
///   are checked against the pointer before anything is decrypted, and the plaintext must be the pointer's size. The
///   bytes are sealed into the encrypted attachment store under a fresh per-file key (`storeOutgoing`).
/// - Free tier: every pointer is a relay attachment that lives 45 days. With the device credential (`relayClient`) it
///   is fetched like a received file (`EncryptedAttachmentStore.ingest`, digest verified before decrypting); a 404 —
///   the relay no longer holds it — marks it unavailable. Without one, or on a transient failure, it stays `pending`.
/// - A file that cannot come back is `failed`, never deleted with its message: restored text is never lost to media.
/// - Cancellation stops the pass; what it did not reach stays `pending`. Nothing here logs.
public struct BackupMediaRestore: Sendable {
    let tier: BackupTier
    let keys: BackupKeys
    let database: MsgrDatabase
    let client: MsgrClient
    let transport: any AttachmentObjectTransport
    let attachments: EncryptedAttachmentStore
    let relayClient: MsgrClient?
    let now: BackupRequestSigner.Clock

    /// Restores every pending pointer, oldest message first.
    @discardableResult
    public func run() async -> BackupMediaRestoreReport {
        let store = MessageStore(database: database)
        var report = BackupMediaRestoreReport()
        guard let pending = try? store.pendingRestoredPointers() else { return report }
        for record in pending {
            if Task.isCancelled {
                break
            }
            let outcome = switch tier {
            case .paid: await paid(record)
            case .free: await free(record)
            }
            switch outcome {
            case let .stored(file):
                if (try? store.markStored(messageID: record.messageID, position: record.position, file: file)) == true {
                    report.restored += 1
                } else {
                    try? attachments.delete(fileID: file.fileID)
                    report.deferred += 1
                }
            case .unavailable:
                guard (try? store.markFailed(messageID: record.messageID, position: record.position)) != nil else {
                    report.deferred += 1
                    continue
                }
                report.unavailable += 1
            case .deferred:
                report.deferred += 1
            }
        }
        return report
    }

    private enum Outcome {
        case stored(AttachmentLocalFile)
        case unavailable
        case deferred
    }

    private func paid(_ record: AttachmentRecord) async -> Outcome {
        guard let id = record.remoteID, let nonce = record.transportNonce,
              let mediaKey = try? keys.mediaKey(attachmentId: id.lowercased())
        else { return .unavailable }
        let downloaded: URL
        do {
            let url = try await client.backupMediaDownloadURL(
                mediaId: id, signer: BackupRequestSigner(keys: keys, now: now)
            )
            downloaded = try await transport.get(from: url)
        } catch {
            return Task.isCancelled ? .deferred : .unavailable
        }
        defer { try? FileManager.default.removeItem(at: downloaded) }
        guard let object = try? Data(contentsOf: downloaded),
              let plaintext = try? BackupPaidMedia.open(object, key: mediaKey, nonce: nonce, digest: record.digest),
              Int64(plaintext.count) == record.size,
              let file = try? attachments.storeOutgoing(plaintext: plaintext)
        else { return .unavailable }
        return .stored(file)
    }

    private func free(_ record: AttachmentRecord) async -> Outcome {
        guard let relayClient, let id = record.remoteID, let key = record.transportKey,
              let nonce = record.transportNonce
        else { return .deferred }
        let downloaded: URL
        do throws(MsgrAPIError) {
            let url = try await relayClient.attachmentDownloadURL(attachmentId: id)
            downloaded = try await transport.get(from: url)
        } catch .invalidAttachmentID, .insecureObjectURL, .http(status: 404, body: _) {
            return .unavailable
        } catch {
            return .deferred
        }
        defer { try? FileManager.default.removeItem(at: downloaded) }
        do throws(AttachmentStoreError) {
            return try .stored(attachments.ingest(
                transportCiphertextAt: downloaded, transportKey: key, transportNonce: nonce, digest: record.digest
            ))
        } catch .digestMismatch, .authenticationFailed, .invalidFileID {
            return .unavailable
        } catch {
            return .deferred
        }
    }
}
