import Foundation
import GRDB

/// An eligible file, including local encrypted-file material or its still-usable relay pointer.
/// Keys remain below the feature layer and only in the encrypted database.
public struct BackupMediaRow: Sendable {
    public let rowID: Int64
    public let messageID: String
    public let attachmentID: String?
    public let size: Int64
    public let contentType: String
    public let fileName: String?
    public let durationMs: Int64?
    public let width: Int?
    public let height: Int?
    public let localFile: AttachmentLocalFile?
    public let transportKey: Data?
    public let transportNonce: Data?
    public let transportDigest: Data

    /// The requested backup's durable acknowledgement, when present. Unacknowledged files remain in the inventory.
    /// Nil when no backup id was requested.
    public let completion: BackupMediaCompletion?
}

/// Durable acknowledgement of a paid media object. Digest covers the entire uploaded object, nonce prefix included.
public struct BackupMediaCompletion: Equatable, Sendable {
    public let nonce: Data
    public let digest: Data
    public let sealedLength: Int64
    public let plaintextLength: Int64
    public let completedAt: Int64

    public init(nonce: Data, digest: Data, sealedLength: Int64, plaintextLength: Int64, completedAt: Int64) {
        self.nonce = nonce
        self.digest = digest
        self.sealedLength = sealedLength
        self.plaintextLength = plaintextLength
        self.completedAt = completedAt
    }
}

/// Paid media inventory and acknowledged uploads, scoped to the recovery-key-derived backup id.
public struct BackupMediaStore: Sendable {
    private let database: MsgrDatabase

    public init(database: MsgrDatabase) {
        self.database = database
    }

    /// Pages the same ordinary files and message eligibility the archive uses. Unavailable required files remain
    /// visible so the provider fails rather than silently dropping them from a successful paid archive.
    public func eligible(
        after rowID: Int64 = 0, limit: Int = 100, backupID: Data? = nil
    ) throws(MsgrStorageError) -> [BackupMediaRow] {
        try rows(
            whereSQL: "a.rowid > ?", arguments: [rowID, max(1, limit)], suffixSQL: " ORDER BY a.rowid LIMIT ?",
            backupID: backupID
        )
    }

    /// The files currently belonging to one archived message, in content-document order.
    public func files(messageID: String) throws(MsgrStorageError) -> [BackupMediaRow] {
        try rows(whereSQL: "a.message_id = ?", arguments: [messageID], suffixSQL: " ORDER BY a.position")
    }

    /// One archive page's files and acknowledgements in one read, ordered within each message. A LEFT JOIN keeps
    /// missing acknowledgements visible so an incomplete paid archive fails instead of falling back to relay pointers.
    public func files(messageIDs: [String], backupID: Data) throws(MsgrStorageError) -> [BackupMediaRow] {
        guard !messageIDs.isEmpty else { return [] }
        return try rows(
            whereSQL: "a.message_id IN (\(MessageStore.placeholders(messageIDs.count)))",
            arguments: StatementArguments(messageIDs), suffixSQL: " ORDER BY a.message_id, a.position",
            backupID: backupID
        )
    }

    private func rows(
        whereSQL: String, arguments: StatementArguments, suffixSQL: String, backupID: Data? = nil
    ) throws(MsgrStorageError) -> [BackupMediaRow] {
        do {
            return try database.queue.read { db in
                var boundArguments: StatementArguments = [backupID]
                boundArguments += arguments
                return try Row.fetchAll(db, sql: """
                SELECT a.rowid AS row_id, a.*, u.nonce AS completed_nonce, u.digest AS completed_digest,
                    u.sealed_length, u.plaintext_length, u.completed_at
                FROM attachments a JOIN messages m ON m.id = a.message_id
                LEFT JOIN backup_media_uploads u ON u.backup_id = ? AND u.attachment_id = LOWER(a.remote_id)
                WHERE a.role = '\(MessageStore.fileRole)' AND \(MessageStore.backupEligibleSQL("m"))
                    AND \(whereSQL)
                \(suffixSQL)
                """, arguments: boundArguments).map { row in
                    let fileID: String? = row["local_file"]
                    let fileKey: Data? = row["file_key"]
                    let fileNonce: Data? = row["file_nonce"]
                    let local = fileID.flatMap { id in
                        fileKey.flatMap { key in
                            fileNonce.map { AttachmentLocalFile(fileID: id, key: key, nonce: $0) }
                        }
                    }
                    let completion: BackupMediaCompletion? = if let nonce: Data = row["completed_nonce"] {
                        BackupMediaCompletion(
                            nonce: nonce, digest: row["completed_digest"], sealedLength: row["sealed_length"],
                            plaintextLength: row["plaintext_length"], completedAt: row["completed_at"]
                        )
                    } else {
                        nil
                    }
                    return BackupMediaRow(
                        rowID: row["row_id"], messageID: row["message_id"], attachmentID: row["remote_id"],
                        size: row["size"], contentType: row["content_type"], fileName: row["file_name"],
                        durationMs: row["duration_ms"], width: row["width"], height: row["height"], localFile: local,
                        transportKey: row["transport_key"], transportNonce: row["transport_nonce"],
                        transportDigest: row["digest"], completion: completion
                    )
                }
            }
        } catch { throw .readFailed }
    }

    /// Only a durable successful PUT is reusable. The caller checks this before opening or downloading a source.
    public func completion(backupID: Data, attachmentID: String) throws(MsgrStorageError) -> BackupMediaCompletion? {
        do {
            return try database.queue.read { db in
                guard let row = try Row.fetchOne(db, sql: """
                SELECT * FROM backup_media_uploads WHERE backup_id = ? AND attachment_id = ?
                """, arguments: [backupID, attachmentID]) else { return nil }
                return BackupMediaCompletion(
                    nonce: row["nonce"], digest: row["digest"], sealedLength: row["sealed_length"],
                    plaintextLength: row["plaintext_length"], completedAt: row["completed_at"]
                )
            }
        } catch { throw .readFailed }
    }

    /// Called only after the object store acknowledges PUT. A retry never overwrites a completed object's nonce.
    /// Only the duplicate identity is ignored; invalid metadata still reports a failed accounting write.
    public func record(
        _ completion: BackupMediaCompletion, backupID: Data, attachmentID: String
    ) throws(MsgrStorageError) {
        do {
            try database.queue.write { db in
                try db.execute(sql: """
                INSERT INTO backup_media_uploads
                    (backup_id, attachment_id, nonce, digest, sealed_length, plaintext_length, completed_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (backup_id, attachment_id) DO NOTHING
                """, arguments: [
                    backupID, attachmentID, completion.nonce, completion.digest, completion.sealedLength,
                    completion.plaintextLength, completion.completedAt,
                ])
            }
        } catch { throw .writeFailed }
    }
}
