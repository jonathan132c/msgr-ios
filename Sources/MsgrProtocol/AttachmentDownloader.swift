import Foundation
import MsgrAPI
import MsgrStorage

/// What one download pass did.
public struct AttachmentDownloadReport: Equatable, Sendable {
    /// Files now in the store.
    public var stored = 0
    /// Files whose digest or tag did not verify, or that the server no longer has: "Couldn't open attachment".
    public var failed = 0
    /// Files left `pending` (offline, a 5xx, a locked device), retried by the next pass.
    public var deferred = 0

    public init(stored: Int = 0, failed: Int = 0, deferred: Int = 0) {
        self.stored = stored
        self.failed = failed
        self.deferred = deferred
    }
}

/// Fetches incoming attachments into the encrypted store (MSGR-5.5-IOS), AFTER their envelopes were applied and acked:
/// it never runs inside `EnvelopeProcessor`'s transaction, so live delivery's ack-after-commit contract is unchanged.
///
/// For each `pending` file: `GET /attachments/{id}/download-url`, download the ciphertext to a temp file, then
/// `EncryptedAttachmentStore.ingest` (digest verified BEFORE decrypting, re-sealed under a per-file key) and
/// `markStored` (which drops the transport key). A digest or tag failure, an invalid id or a 404 marks the file
/// `failed`; a network error, a 5xx or an object-store 403 (an expired presigned URL) leaves it `pending`. The
/// downloaded temp file is deleted on every path.
///
/// Passes overlap: an actor is reentrant at every `await`, and a row stays `pending` until `markStored`, so a second
/// pass would see the same rows. Each file is therefore CLAIMED in `claims` (synchronously, before the first await)
/// for the length of its download and released after; a pass skips a claimed file without counting it. Downloaders
/// that share one `AttachmentDownloadClaims` (the shell passes the same instance to delivery's and the conversation
/// screen's) never fetch the same file at once. Nothing here logs.
public actor AttachmentDownloader {
    let messages: MessageStore
    let client: MsgrClient
    let transport: any AttachmentObjectTransport
    let store: EncryptedAttachmentStore
    let claims: AttachmentDownloadClaims

    public init(
        messages: MessageStore,
        client: MsgrClient,
        transport: any AttachmentObjectTransport,
        store: EncryptedAttachmentStore,
        claims: AttachmentDownloadClaims = AttachmentDownloadClaims()
    ) {
        self.messages = messages
        self.client = client
        self.transport = transport
        self.store = store
        self.claims = claims
    }

    /// Downloads every pending file (of `conversationID` when given). Never throws: what it could not do is counted.
    @discardableResult
    public func downloadPending(conversationID: String? = nil) async -> AttachmentDownloadReport {
        var report = AttachmentDownloadReport()
        guard let pending = try? messages.pendingDownloads(conversationID: conversationID) else {
            report.deferred = 1
            return report
        }
        for record in pending {
            let claim = AttachmentDownloadClaims.key(messageID: record.messageID, position: record.position)
            guard claims.claim(claim) else { continue }
            defer { claims.release(claim) }
            switch await download(record) {
            case .stored: report.stored += 1
            case .failed: report.failed += 1
            case .deferred: report.deferred += 1
            }
        }
        return report
    }

    private enum Outcome {
        case stored
        case failed
        case deferred
    }

    private func download(_ record: AttachmentRecord) async -> Outcome {
        guard let remoteID = record.remoteID, let key = record.transportKey, let nonce = record.transportNonce else {
            return fail(record)
        }
        let url: URL
        do throws(MsgrAPIError) {
            url = try await client.attachmentDownloadURL(attachmentId: remoteID)
        } catch .invalidAttachmentID, .insecureObjectURL, .http(status: 404, body: _) {
            return fail(record)
        } catch {
            return .deferred
        }
        let downloaded: URL
        do throws(MsgrAPIError) {
            downloaded = try await transport.get(from: url)
        } catch .http(status: 404, body: _) {
            return fail(record)
        } catch {
            // A 403 is an expired presigned URL (valid 10 minutes, and a background session may start the GET later):
            // the row stays pending with its key and the next pass re-mints the URL.
            return .deferred
        }
        defer { try? FileManager.default.removeItem(at: downloaded) }
        let file: AttachmentLocalFile
        do throws(AttachmentStoreError) {
            file = try store.ingest(
                transportCiphertextAt: downloaded,
                transportKey: key,
                transportNonce: nonce,
                digest: record.digest
            )
        } catch .digestMismatch, .authenticationFailed, .invalidFileID {
            return fail(record)
        } catch {
            return .deferred
        }
        do {
            guard try messages.markStored(messageID: record.messageID, position: record.position, file: file) else {
                try? store.delete(fileID: file.fileID)
                return .deferred
            }
            return .stored
        } catch {
            try? store.delete(fileID: file.fileID)
            return .deferred
        }
    }

    private func fail(_ record: AttachmentRecord) -> Outcome {
        guard (try? messages.markFailed(messageID: record.messageID, position: record.position)) != nil else {
            return .deferred
        }
        return .failed
    }
}

/// The files being downloaded right now, shared by every `AttachmentDownloader` of the process so overlapping passes
/// (delivery drains, the conversation screen) fetch each file once. A lock, not an actor: claiming must not suspend.
public final class AttachmentDownloadClaims: @unchecked Sendable {
    private let lock = NSLock()
    private var inFlight: Set<String> = []

    public init() {}

    static func key(messageID: String, position: Int) -> String {
        "\(messageID)#\(position)"
    }

    /// True when `key` was free and is now claimed; false when another pass holds it.
    func claim(_ key: String) -> Bool {
        lock.withLock { inFlight.insert(key).inserted }
    }

    func release(_ key: String) {
        lock.withLock { _ = inFlight.remove(key) }
    }
}
