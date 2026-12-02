import Foundation
import GRDB

/// One piece of content the share extension handed to the app (MSGR-28.4-IOS): what it is, and which conversation's
/// composer it goes to. An image carries only the sealed file's name and key material, never its bytes.
public struct PendingShare: Equatable, Sendable, Identifiable {
    /// What was shared.
    public enum Content: Equatable, Sendable {
        /// Plain text, exactly as shared.
        case text(String)
        /// A web link, as its absolute string.
        case url(String)
        /// An image sealed in the encrypted attachment store, with its MIME type and plaintext size.
        case image(file: AttachmentLocalFile, contentType: String, byteCount: Int64)
    }

    /// The row's id (a lowercased UUID).
    public let id: String
    public let conversationID: String
    public let content: Content
    /// When the extension wrote it (ms epoch).
    public let createdAt: Int64

    public init(id: String, conversationID: String, content: Content, createdAt: Int64) {
        self.id = id.lowercased()
        self.conversationID = conversationID
        self.content = content
        self.createdAt = createdAt
    }
}

/// MSGR-28.4-IOS: the stored form of the share extension's hand-off — the `pending_shares` table of
/// `v30_pending_shares`, inside the SQLCipher database the app and its extensions share in the App Group container.
///
/// Invariants:
/// - `insert` is the ONE writer and writes a whole share in ONE transaction (all of its items, or none); its only
///   caller is the extension's `ShareOutbox`. Every share entry route goes through that outbox, so nothing else ever
///   writes shared content.
/// - Nothing readable leaves the database: text and links live only in their row, and an image's per-file key and
///   nonce only in its row (the sealed bytes are in the encrypted attachment store).
/// - A share into a conversation that no longer exists, is a message request or is blocked (the picker's
///   `shareTargets` rule, MSGR-11.207-IOS) is refused (`.conversationNotFound`), and nothing of that share is written.
/// - The app reads with `pending()` and removes a row only after it placed it (`delete`); `delete` of a row already
///   gone succeeds, so a re-run drain is idempotent.
/// - Nothing here logs.
public struct PendingShareStore: Sendable {
    let database: MsgrDatabase
    private let now: @Sendable () -> Int64

    public init(
        database: MsgrDatabase,
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.database = database
        self.now = now
    }

    /// Writes `contents` as pending shares for `conversationID` in ONE transaction and returns them, in order. Throws
    /// `.conversationNotFound` (nothing written) for an unknown, request or blocked conversation, `.writeFailed` for
    /// any other failure.
    @discardableResult
    public func insert(
        _ contents: [PendingShare.Content],
        conversationID: String
    ) throws(MsgrStorageError) -> [PendingShare] {
        let createdAt = now()
        let shares = contents.map { content in
            PendingShare(
                id: UUID().uuidString.lowercased(),
                conversationID: conversationID,
                content: content,
                createdAt: createdAt
            )
        }
        var missing = false
        do {
            try database.queue.write { db in
                // MSGR-11.207-IOS (MSGR-28.4-IOS review nit): the picker's `shareTargets` rule, re-checked in this
                // write — a conversation that became a message request or was blocked after it was listed is refused.
                let shareable = try Bool.fetchOne(
                    db,
                    sql: """
                    SELECT 1 FROM conversations
                    WHERE id = ? AND request_state = 'accepted' AND COALESCE(blocked, 0) = 0
                    """,
                    arguments: [conversationID]
                ) == true
                guard shareable else {
                    missing = true
                    throw MsgrStorageError.conversationNotFound
                }
                for (position, share) in shares.enumerated() {
                    try Self.insertRow(share, position: position, db: db)
                }
            }
        } catch {
            throw missing ? .conversationNotFound : .writeFailed
        }
        return shares
    }

    /// Every pending share, oldest first (ties by id).
    public func pending() throws(MsgrStorageError) -> [PendingShare] {
        do {
            return try database.queue.read { db in
                try Row.fetchAll(
                    db,
                    sql: """
                    SELECT id, conversation_id, kind, body, content_type, byte_count, local_file, local_key,
                           local_nonce, created_at
                    FROM pending_shares ORDER BY created_at, position, id
                    """
                ).compactMap(Self.share(from:))
            }
        } catch {
            throw .readFailed
        }
    }

    /// Removes the pending share `id` (placed by the app). Succeeds when it is already gone.
    public func delete(id: String) throws(MsgrStorageError) {
        do {
            try database.queue.write { db in
                try db.execute(sql: "DELETE FROM pending_shares WHERE id = ?", arguments: [id.lowercased()])
            }
        } catch {
            throw .writeFailed
        }
    }

    /// Every sealed file a pending image still names, lowercased: the shell's orphan sweep keeps these.
    public func referencedLocalFileIDs() throws(MsgrStorageError) -> Set<String> {
        do {
            let ids = try database.queue.read { db in
                try String.fetchAll(db, sql: "SELECT local_file FROM pending_shares WHERE local_file IS NOT NULL")
            }
            return Set(ids.map { $0.lowercased() })
        } catch {
            throw .readFailed
        }
    }

    private static func insertRow(_ share: PendingShare, position: Int, db: Database) throws {
        var body: String?
        var contentType: String?
        var byteCount: Int64?
        var file: AttachmentLocalFile?
        let kind: String
        switch share.content {
        case let .text(text):
            kind = "text"
            body = text
        case let .url(url):
            kind = "url"
            body = url
        case let .image(sealed, type, count):
            kind = "image"
            contentType = type
            byteCount = count
            file = sealed
        }
        try db.execute(
            sql: """
            INSERT INTO pending_shares (
                id, conversation_id, kind, body, content_type, byte_count, local_file, local_key, local_nonce,
                created_at, position
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            arguments: [
                share.id, share.conversationID, kind, body, contentType, byteCount, file?.fileID, file?.key,
                file?.nonce, share.createdAt, position,
            ]
        )
    }

    private static func share(from row: Row) -> PendingShare? {
        let content: PendingShare.Content
        switch row["kind"] as String? {
        case "text":
            guard let body: String = row["body"] else { return nil }
            content = .text(body)
        case "url":
            guard let body: String = row["body"] else { return nil }
            content = .url(body)
        case "image":
            guard let fileID: String = row["local_file"], let key: Data = row["local_key"],
                  let nonce: Data = row["local_nonce"], let type: String = row["content_type"],
                  let count: Int64 = row["byte_count"] else { return nil }
            content = .image(
                file: AttachmentLocalFile(fileID: fileID, key: key, nonce: nonce), contentType: type, byteCount: count
            )
        default:
            return nil
        }
        return PendingShare(
            id: row["id"], conversationID: row["conversation_id"], content: content, createdAt: row["created_at"]
        )
    }
}
