import Foundation
import MsgrAPI
import MsgrStorage

/// The paid provider registered on the existing backup runner. Media acknowledgements survive failed archives and
/// recreated services. It owns neither archive generation nor the final backup-success timestamp.
public struct BackupPaidMediaProvider: Sendable {
    private let store: BackupMediaStore
    private let source: BackupPaidMediaSource
    private let client: MsgrClient
    private let transport: any AttachmentObjectTransport
    private let now: BackupRequestSigner.Clock
    private let makeNonce: @Sendable () -> Data

    public init(
        database: MsgrDatabase,
        attachments: EncryptedAttachmentStore,
        client: MsgrClient,
        attachmentClient: MsgrClient? = nil,
        transport: any AttachmentObjectTransport,
        now: @escaping BackupRequestSigner.Clock = BackupRequestSigner.systemClock,
        makeNonce: @escaping @Sendable () -> Data = { AttachmentCipher.generateNonce() }
    ) {
        store = BackupMediaStore(database: database)
        source = BackupPaidMediaSource(
            attachments: attachments, attachmentClient: attachmentClient, transport: transport
        )
        self.client = client
        self.transport = transport
        self.now = now
        self.makeNonce = makeNonce
    }

    /// Uploads only missing eligible objects, recording each after its PUT finishes. A failure aborts the archive.
    public func prepare(keys: BackupKeys, directory: URL) async throws(BackupPaidMediaFailure) {
        var cursor: Int64 = 0
        while true {
            let rows: [BackupMediaRow]
            do { rows = try store.eligible(after: cursor, backupID: keys.backupId) } catch { throw .sourceUnavailable }
            if rows.isEmpty {
                return
            }
            // Several message rows can reference the same object. The page's joined acknowledgements predate
            // its uploads, so retain newly completed lengths until the next page reads durable accounting again.
            var completed: [String: Int64] = [:]
            for row in rows {
                if Task.isCancelled {
                    throw .uploadFailed
                }
                guard let rawID = row.attachmentID, let uuid = UUID(uuidString: rawID) else { throw .sourceUnavailable }
                let id = uuid.uuidString.lowercased()
                if let length = completed[id] {
                    guard length == row.size else { throw .authenticationFailed }
                } else {
                    try await upload(row, id: id, keys: keys, directory: directory)
                    completed[id] = row.size
                }
                cursor = row.rowID
            }
        }
    }

    private func upload(
        _ row: BackupMediaRow, id: String, keys: BackupKeys, directory: URL
    ) async throws(BackupPaidMediaFailure) {
        if let completion = row.completion {
            guard completion.plaintextLength == row.size else { throw .authenticationFailed }
            return
        }
        let mediaKey: Data
        do { mediaKey = try keys.mediaKey(attachmentId: id) } catch { throw .sourceUnavailable }
        let file = directory.appendingPathComponent("media-\(UUID().uuidString.lowercased())")
        defer { try? FileManager.default.removeItem(at: file) }
        let sealed = try await source.seal(row, mediaKey: mediaKey, nonce: makeNonce(), to: file)
        do {
            let target = try await client.requestBackupMediaUpload(
                mediaId: id, contentLength: sealed.sealedLength, signer: BackupRequestSigner(keys: keys, now: now)
            )
            try await transport.put(fileAt: file, to: target.url, headers: target.headers)
        } catch { throw .uploadFailed }
        do {
            try store.record(BackupMediaCompletion(
                nonce: sealed.nonce, digest: sealed.digest, sealedLength: sealed.sealedLength,
                plaintextLength: sealed.plaintextLength, completedAt: now()
            ), backupID: keys.backupId, attachmentID: id)
        } catch { throw .accountingFailed }
    }

    /// Reconstructs content-document pointers exclusively from durable completed objects, including after restart.
    /// A new or unverifiable required file cannot quietly disappear from a successful paid archive.
    public func pointers(messageID: String, keys: BackupKeys) throws -> [ContentDocument.Attachment] {
        try pointers(messageIDs: [messageID], keys: keys)[messageID] ?? []
    }

    /// Resolves one archive page with one inventory/accounting read, including messages with no relay pointer.
    public func pointers(messageIDs: [String], keys: BackupKeys) throws -> [String: [ContentDocument.Attachment]] {
        var byMessage: [String: [ContentDocument.Attachment]] = [:]
        for row in try store.files(messageIDs: messageIDs, backupID: keys.backupId) {
            guard let rawID = row.attachmentID, let uuid = UUID(uuidString: rawID) else {
                throw BackupPaidMediaFailure.accountingFailed
            }
            let id = uuid.uuidString.lowercased()
            guard let completion = row.completion,
                  completion.plaintextLength == row.size else { throw BackupPaidMediaFailure.accountingFailed }
            let pointer = try ContentDocument.Attachment(
                attachmentId: id, contentType: row.contentType, digest: completion.digest, duration: row.durationMs,
                fileName: row.fileName, height: row.height,
                key: keys.mediaKey(attachmentId: id), nonce: completion.nonce,
                size: row.size, viewOnce: false, width: row.width
            )
            byMessage[row.messageID, default: []].append(pointer)
        }
        return byMessage
    }
}
