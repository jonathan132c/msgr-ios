import CryptoKit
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
///   auth key), the presigned GET, then — streamed, one chunk in memory — `BackupPaidMedia.open`'s checks under the
///   CONTRACT-DERIVED media key (`BackupKeys.mediaKey(attachmentId:)` — never the key the pointer carries): the
///   object's digest and nonce prefix are checked against the pointer before anything is decrypted, and the plaintext
///   must be the pointer's size. The bytes are re-sealed into the encrypted attachment store under a fresh per-file key
///   (`ingest`).
/// - Free tier: every pointer is a relay attachment that lives 45 days. With the device credential (`relayClient`) it
///   is fetched like a received file (`EncryptedAttachmentStore.ingest`, digest verified before decrypting); a 404 —
///   the relay no longer holds it — marks it unavailable. Without one, or on a transient failure, it stays `pending`.
/// - A file that cannot come back is `failed`, never deleted with its message: restored text is never lost to media.
/// - The restored rows are also what the regular `AttachmentDownloader` selects (pending, incoming, with a transport
///   key), so the pass shares the process's `AttachmentDownloadClaims`: `BackupRestorer.restore` RESERVES every
///   restored pointer (`reserve()`) before it returns — before registration continues and the shell's downloader can
///   start — and the pass releases each one once it decided it. The downloader therefore never fetches a paid backup
///   object as a relay attachment (whose 404 would fail the row), nor a free one a second time.
/// - Cancellation stops the pass; what it did not reach stays `pending` and every reservation is released, so the
///   downloader picks it up. A pass that is never run releases its reservation in `releaseReservation()` (or when the
///   last copy is dropped). Nothing here logs.
public struct BackupMediaRestore: Sendable {
    let tier: BackupTier
    let keys: BackupKeys
    let database: MsgrDatabase
    let client: MsgrClient
    let transport: any AttachmentObjectTransport
    let attachments: EncryptedAttachmentStore
    let relayClient: MsgrClient?
    let now: BackupRequestSigner.Clock
    let reservation: BackupMediaReservation

    init(
        tier: BackupTier,
        keys: BackupKeys,
        database: MsgrDatabase,
        client: MsgrClient,
        transport: any AttachmentObjectTransport,
        attachments: EncryptedAttachmentStore,
        relayClient: MsgrClient?,
        now: @escaping BackupRequestSigner.Clock,
        claims: AttachmentDownloadClaims
    ) {
        self.tier = tier
        self.keys = keys
        self.database = database
        self.client = client
        self.transport = transport
        self.attachments = attachments
        self.relayClient = relayClient
        self.now = now
        reservation = BackupMediaReservation(claims: claims)
    }

    /// Claims every restored pointer still pending in the shared download claims, synchronously; the pass works on
    /// exactly these. Called by `BackupRestorer.restore` right after the import.
    func reserve() {
        guard let pending = try? MessageStore(database: database).pendingRestoredPointers() else { return }
        reservation.reserve(pending)
    }

    /// Releases every pointer this pass still holds without fetching anything (the pass will not run).
    public func releaseReservation() {
        reservation.releaseAll()
    }

    /// Restores every reserved pointer, oldest message first.
    @discardableResult
    public func run() async -> BackupMediaRestoreReport {
        let store = MessageStore(database: database)
        var report = BackupMediaRestoreReport()
        let pending = reservation.take()
        defer { reservation.releaseAll() }
        for record in pending {
            if Task.isCancelled {
                break
            }
            defer { reservation.release(record) }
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
        // Streamed, one chunk in memory: the object's nonce and digest are verified while its ciphertext body is copied
        // out (ciphertext only), then `ingest` decrypts and re-seals that body chunk by chunk.
        let body = downloaded.appendingPathExtension("body")
        defer { try? FileManager.default.removeItem(at: body) }
        let sealedLength = try? Self.verifiedBody(
            ofObjectAt: downloaded, nonce: nonce, digest: record.digest, to: body
        )
        guard let sealedLength, Self.plaintextLength(ofSealedLength: sealedLength) == record.size,
              let bodyDigest = try? AttachmentCipher.digest(ofFileAt: body)
        else { return .unavailable }
        let file = try? attachments.ingest(
            transportCiphertextAt: body, transportKey: mediaKey, transportNonce: nonce, digest: bodyDigest
        )
        return file.map(Outcome.stored) ?? .unavailable
    }

    /// Copies the paid object at `object` minus its nonce prefix to `destination`, window by window, requiring the
    /// prefix to equal `nonce` and the SHA-256 of the WHOLE object to equal `digest` (`BackupPaidMedia.open`'s checks).
    /// Returns the copied length; on any failure `destination` is removed.
    static func verifiedBody(
        ofObjectAt object: URL, nonce: Data, digest: Data, to destination: URL
    ) throws(AttachmentCipherError) -> Int64 {
        var hasher = SHA256()
        var prefix = Data()
        var length: Int64 = 0
        var verified = false
        let output = try ProtectedFile.create(at: destination)
        defer {
            try? output.close()
            if !verified {
                try? FileManager.default.removeItem(at: destination)
            }
        }
        try AttachmentCipher.forEachWindow(
            of: object, size: AttachmentCipher.sealedChunkSize
        ) { window, _ throws(AttachmentCipherError) in
            hasher.update(data: window)
            var rest = window[...]
            if prefix.count < AttachmentCipher.nonceSize {
                let take = rest.prefix(AttachmentCipher.nonceSize - prefix.count)
                prefix.append(take)
                rest = rest.dropFirst(take.count)
            }
            length += Int64(rest.count)
            try ProtectedFile.write(Data(rest), to: output)
        }
        guard prefix == nonce, Data(hasher.finalize()) == digest else { throw .authenticationFailed }
        verified = true
        return length
    }

    /// The plaintext length a chunked-AEAD body of `sealedLength` bytes carries (one tag per chunk, at least one).
    static func plaintextLength(ofSealedLength sealedLength: Int64) -> Int64 {
        let sealedChunk = Int64(AttachmentCipher.sealedChunkSize)
        let chunks = max(1, (sealedLength + sealedChunk - 1) / sealedChunk)
        return sealedLength - chunks * Int64(AttachmentCipher.tagSize)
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

/// The restored pointers one media pass holds in the shared `AttachmentDownloadClaims`. A lock, not an actor: the
/// reservation is taken synchronously inside `restore`. Whatever is still held when the last copy goes is released.
final class BackupMediaReservation: @unchecked Sendable {
    private let lock = NSLock()
    private let claims: AttachmentDownloadClaims
    private var records: [AttachmentRecord] = []
    private var held: Set<String> = []

    init(claims: AttachmentDownloadClaims) {
        self.claims = claims
    }

    deinit {
        for key in held {
            claims.release(key)
        }
    }

    private static func key(_ record: AttachmentRecord) -> String {
        AttachmentDownloadClaims.key(messageID: record.messageID, position: record.position)
    }

    /// Claims each of `pending` (a pointer another pass holds right now is left to it).
    func reserve(_ pending: [AttachmentRecord]) {
        lock.withLock {
            for record in pending {
                let key = Self.key(record)
                guard !held.contains(key), claims.claim(key, ignoringCooldown: true) else { continue }
                held.insert(key)
                records.append(record)
            }
        }
    }

    /// The reserved records, handed out once.
    func take() -> [AttachmentRecord] {
        lock.withLock {
            defer { records = [] }
            return records
        }
    }

    func release(_ record: AttachmentRecord) {
        let key = Self.key(record)
        lock.withLock {
            if held.remove(key) != nil {
                claims.release(key)
            }
        }
    }

    func releaseAll() {
        lock.withLock {
            for key in held {
                claims.release(key)
            }
            held = []
            records = []
        }
    }
}
