import Foundation
import MsgrAPI
import MsgrStorage
#if canImport(UIKit)
    import UIKit
#endif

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
/// screen's) never fetch the same file at once or bypass a transient failure's exponential cooldown. Protected data
/// must be available before fetching: iOS cannot write the complete-protected store while locked. Nothing here logs.
public actor AttachmentDownloader {
    let messages: MessageStore
    let client: MsgrClient
    let transport: any AttachmentObjectTransport
    let store: EncryptedAttachmentStore
    let claims: AttachmentDownloadClaims
    let isProtectedDataAvailable: @Sendable () async -> Bool

    public init(
        messages: MessageStore,
        client: MsgrClient,
        transport: any AttachmentObjectTransport,
        store: EncryptedAttachmentStore,
        claims: AttachmentDownloadClaims = AttachmentDownloadClaims(),
        isProtectedDataAvailable: @escaping @Sendable () async -> Bool = {
            #if canImport(UIKit)
                return await MainActor.run { UIApplication.shared.isProtectedDataAvailable }
            #else
                return true
            #endif
        }
    ) {
        self.messages = messages
        self.client = client
        self.transport = transport
        self.store = store
        self.claims = claims
        self.isProtectedDataAvailable = isProtectedDataAvailable
    }

    /// Downloads every pending file (of `conversationID` when given). Never throws: what it could not do is counted.
    @discardableResult
    public func downloadPending(conversationID: String? = nil) async -> AttachmentDownloadReport {
        var report = AttachmentDownloadReport()
        guard await isProtectedDataAvailable() else { return report }
        guard let pending = try? messages.pendingDownloads(conversationID: conversationID) else {
            report.deferred = 1
            return report
        }
        for record in pending {
            let claim = AttachmentDownloadClaims.key(messageID: record.messageID, position: record.position)
            guard claims.claim(claim) else { continue }
            defer { claims.release(claim) }
            guard await isProtectedDataAvailable() else { break }
            switch await download(record) {
            case .stored:
                claims.clearRetry(claim)
                report.stored += 1
            case .failed:
                claims.clearRetry(claim)
                report.failed += 1
            case .deferred:
                claims.deferRetry(claim)
                report.deferred += 1
            }
        }
        return report
    }

    private enum Outcome {
        case stored
        case failed
        case deferred
    }

    /// An explicit retry of one ordinary incoming photo after a transient failure. Permanent failures
    /// have erased transport keys and remain unavailable; active claims always win over a retry tap.
    @discardableResult
    public func retryPending(messageID: String, position: Int) async -> AttachmentDownloadReport {
        guard await isProtectedDataAvailable(),
              let record = try? messages.attachment(messageID: messageID, position: position),
              record.direction == .incoming, record.state == .pending, !record.viewOnce,
              record.contentType.lowercased().hasPrefix("image/")
        else { return AttachmentDownloadReport() }
        let claim = AttachmentDownloadClaims.key(messageID: messageID, position: position)
        guard claims.claim(claim, ignoringCooldown: true) else { return AttachmentDownloadReport() }
        defer { claims.release(claim) }
        // Another downloader can complete between the first read and this shared claim. The
        // protected-data hop can also suspend, so read the authoritative row after it returns.
        guard await isProtectedDataAvailable(),
              let current = try? messages.attachment(messageID: messageID, position: position),
              current.direction == .incoming, current.state == .pending, !current.viewOnce,
              current.contentType.lowercased().hasPrefix("image/"),
              current.remoteID != nil, current.transportKey != nil, current.transportNonce != nil
        else { return AttachmentDownloadReport() }
        switch await download(current) {
        case .stored:
            claims.clearRetry(claim)
            return AttachmentDownloadReport(stored: 1)
        case .failed:
            claims.clearRetry(claim)
            return AttachmentDownloadReport(failed: 1)
        case .deferred:
            claims.deferRetry(claim)
            return AttachmentDownloadReport(deferred: 1)
        }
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
        guard await isProtectedDataAvailable() else { return .deferred }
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
        guard await isProtectedDataAvailable() else { return .deferred }
        return ingest(record, downloaded: downloaded, key: key, nonce: nonce)
    }

    private func ingest(_ record: AttachmentRecord, downloaded: URL, key: Data, nonce: Data) -> Outcome {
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
    private struct Retry {
        let failures: Int
        let next: Date
    }

    private var retries: [String: Retry] = [:]
    private let now: @Sendable () -> Date

    /// One clock for the shared cooldown, including every downloader using these claims.
    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    static func key(messageID: String, position: Int) -> String {
        "\(messageID)#\(position)"
    }

    /// True when `key` was free and is now claimed; false when another pass holds it.
    func claim(_ key: String, ignoringCooldown: Bool = false) -> Bool {
        let date = now()
        return lock.withLock {
            guard !inFlight.contains(key),
                  ignoringCooldown || (retries[key].map { date >= $0.next } ?? true)
            else { return false }
            inFlight.insert(key)
            if ignoringCooldown {
                retries.removeValue(forKey: key)
            }
            return true
        }
    }

    /// Transient failures wait 5, 10, 20, ... seconds, capped at five minutes; healthy rows stay independent.
    func deferRetry(_ key: String) {
        let date = now()
        lock.withLock {
            let failures = min((retries[key]?.failures ?? 0) + 1, 7)
            let delay = min(5 * pow(2, Double(failures - 1)), 300)
            retries[key] = Retry(failures: failures, next: date.addingTimeInterval(delay))
        }
    }

    func clearRetry(_ key: String) {
        lock.withLock { _ = retries.removeValue(forKey: key) }
    }

    func release(_ key: String) {
        lock.withLock { _ = inFlight.remove(key) }
    }
}
