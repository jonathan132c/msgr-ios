import Foundation
import GRDB

/// Folder management for the Chat folders screen (MSGR-4.18-IOS): rename and reorder, and (MSGR-4.15-IOS) delete and
/// its undo, each a local write in ONE transaction. Creating a folder stays `ConversationStore.createFolder`.
///
/// A conversation is filed by the folder's id (`conversations.folder` holds `folders.id`, v4), never by a copy of its
/// name, so a rename touches only the folder row and every conversation filed under it follows at once: its chip,
/// its filter and its count all read the new name with no conversation row rewritten.
extension ConversationStore {
    /// Renames the folder `id` to `name` (trimmed). A blank name is `.invalidFolderName`; a name ANOTHER folder
    /// already has (case-insensitively) is `.folderNameTaken` — the folder's own name, in any case, is allowed; an
    /// unknown id is `.writeFailed`. Nothing is written when it throws.
    @discardableResult
    public func renameFolder(id: String, to name: String) throws(MsgrStorageError) -> ChatFolder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .invalidFolderName }
        return try write { db in
            let taken = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM folders WHERE name = ? COLLATE NOCASE AND id != ?)",
                arguments: [trimmed, id]
            ) ?? false
            if taken {
                throw MsgrStorageError.folderNameTaken
            }
            try db.execute(sql: "UPDATE folders SET name = ? WHERE id = ?", arguments: [trimmed, id])
            guard db.changesCount == 1,
                  let folder = try Row.fetchOne(
                      db,
                      sql: "SELECT \(Self.folderColumnsSQL) FROM folders f WHERE f.id = ?",
                      arguments: [id]
                  ).map(Self.folder)
            else {
                throw MsgrStorageError.writeFailed
            }
            return folder
        }
    }

    /// The columns `folder(_:)` reads from `folders f`: the folder and its count — accepted conversations only, so a
    /// message request filed under it is never counted (exactly what the folder's chip lists unfiltered).
    static let folderColumnsSQL = """
    f.id, f.name, f.position,
        (SELECT count(*) FROM conversations c WHERE c.folder = f.id AND c.request_state = 'accepted') AS chat_count
    """

    /// Every folder with its count, in chip order (position, then id).
    static func fetchFolders(_ db: Database) throws -> [ChatFolder] {
        try Row.fetchAll(db, sql: "SELECT \(folderColumnsSQL) FROM folders f ORDER BY f.position, f.id").map(folder)
    }

    /// The sidebar's All chats and Unread counts (MSGR-32.12-IOS): over exactly the conversations the UNFILTERED chat
    /// list shows — `request_state = 'accepted'`, so a message request (filed under a folder or not) is never counted
    /// and Note to Self is — with Unread meaning `unread_count > 0`, the list's own unread filter. A blocked
    /// conversation follows the list's rule too: it is listed (and so counted) while accepted.
    static func fetchListCounts(_ db: Database) throws -> (all: Int, unread: Int) {
        let row = try Row.fetchOne(
            db,
            sql: """
            SELECT count(*) AS total, COALESCE(SUM(CASE WHEN unread_count > 0 THEN 1 ELSE 0 END), 0) AS unread
            FROM conversations WHERE request_state = 'accepted'
            """
        )
        return (all: row?["total"] ?? 0, unread: row?["unread"] ?? 0)
    }

    /// A folder from a row selected with `folderColumnsSQL`.
    static func folder(_ row: Row) -> ChatFolder {
        ChatFolder(id: row["id"], name: row["name"], position: row["position"], chatCount: row["chat_count"])
    }

    /// Stores `ids` as the folders' order: positions become exactly 0 … n-1 in `ids` order. `ids` must name every
    /// folder exactly once (a stale list from a screen that missed a create is refused rather than half-applied);
    /// anything else is `.writeFailed` and nothing is written.
    public func reorderFolders(ids: [String]) throws(MsgrStorageError) {
        try write { db in
            let stored = try String.fetchAll(db, sql: "SELECT id FROM folders")
            guard ids.count == stored.count, Set(ids) == Set(stored) else {
                throw MsgrStorageError.writeFailed
            }
            try Self.storePositions(db, ids: ids)
        }
    }

    // MARK: - Delete and restore (MSGR-4.15-IOS)

    /// Deletes the folder `id` in ONE write transaction: every conversation filed under it (a message request
    /// included) loses its `folder`, the folders row goes, and the remaining folders are renumbered 0 … n-1 in their
    /// order. No conversation is deleted — each stays in All chats. An unknown id is `.writeFailed` and nothing is
    /// written. Returns what `restoreFolder(_:)` needs to undo it: the folder's row, its place in the order and the
    /// exact conversations it held.
    @discardableResult
    public func deleteFolder(id: String) throws(MsgrStorageError) -> DeletedFolder {
        try write { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT id, name, position, created_at FROM folders WHERE id = ?",
                arguments: [id]
            ) else {
                throw MsgrStorageError.writeFailed
            }
            let order = try Self.orderedFolderIDs(db)
            let members = try String.fetchAll(
                db,
                sql: "SELECT id FROM conversations WHERE folder = ? ORDER BY id",
                arguments: [id]
            )
            try db.execute(sql: "UPDATE conversations SET folder = NULL WHERE folder = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM folders WHERE id = ?", arguments: [id])
            guard db.changesCount == 1 else {
                throw MsgrStorageError.writeFailed
            }
            try Self.storePositions(db, ids: order.filter { $0 != id })
            return DeletedFolder(
                id: row["id"],
                name: row["name"],
                position: order.firstIndex(of: id) ?? order.count,
                createdAtMs: row["created_at"],
                conversationIDs: members
            )
        }
    }

    /// Undoes `deleteFolder` in ONE write transaction: the folder comes back with its id, name and creation time at
    /// its old place in the order (the folders after it move down one; positions stay 0 … n-1), and exactly the
    /// conversations it held at delete time are filed under it again — one deleted meanwhile is skipped, one filed
    /// elsewhere meanwhile returns to it. Nothing is written when it throws: `.folderNameTaken` when a folder with the
    /// same name (case-insensitively) was created since, `.writeFailed` when the folder already exists again.
    @discardableResult
    public func restoreFolder(_ folder: DeletedFolder) throws(MsgrStorageError) -> ChatFolder {
        try write { db in
            let exists = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM folders WHERE id = ?)",
                arguments: [folder.id]
            ) ?? false
            if exists {
                throw MsgrStorageError.writeFailed
            }
            let taken = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM folders WHERE name = ? COLLATE NOCASE)",
                arguments: [folder.name]
            ) ?? false
            if taken {
                throw MsgrStorageError.folderNameTaken
            }
            var order = try Self.orderedFolderIDs(db)
            order.insert(folder.id, at: min(max(folder.position, 0), order.count))
            try db.execute(
                sql: "INSERT INTO folders (id, name, position, created_at) VALUES (?, ?, ?, ?)",
                arguments: [folder.id, folder.name, folder.position, folder.createdAtMs]
            )
            try Self.storePositions(db, ids: order)
            for conversationID in folder.conversationIDs {
                try db.execute(
                    sql: "UPDATE conversations SET folder = ? WHERE id = ?",
                    arguments: [folder.id, conversationID]
                )
            }
            guard let restored = try Row.fetchOne(
                db,
                sql: "SELECT \(Self.folderColumnsSQL) FROM folders f WHERE f.id = ?",
                arguments: [folder.id]
            ).map(Self.folder) else {
                throw MsgrStorageError.writeFailed
            }
            return restored
        }
    }

    /// Every folder id in chip order (position, then id).
    static func orderedFolderIDs(_ db: Database) throws -> [String] {
        try String.fetchAll(db, sql: "SELECT id FROM folders ORDER BY position, id")
    }

    /// Stores `ids` as positions 0 … n-1, in order.
    static func storePositions(_ db: Database, ids: [String]) throws {
        for (position, id) in ids.enumerated() {
            try db.execute(sql: "UPDATE folders SET position = ? WHERE id = ?", arguments: [position, id])
        }
    }
}

/// A folder `ConversationStore.deleteFolder` removed, as `restoreFolder` puts it back (MSGR-4.15-IOS's Undo): the row
/// itself, its index in the chip order at delete time and EVERY conversation that was filed under it then — a message
/// request too, which `ChatFolder.chatCount` never counts — so Undo restores membership exactly, never by count.
public struct DeletedFolder: Equatable, Sendable {
    public let id: String
    public let name: String
    /// The folder's index in the order (0 = first) when it was deleted.
    public let position: Int
    /// `folders.created_at` (ms-epoch), kept so the restored row is the same row.
    public let createdAtMs: Int64
    /// The ids of the conversations filed under it at delete time, sorted.
    public let conversationIDs: [String]
}
