import Foundation
import GRDB

/// Folder management for the Chat folders screen (MSGR-4.18-IOS): rename and reorder, both local writes in ONE
/// transaction each. Creating a folder stays `ConversationStore.createFolder`.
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
            for (position, id) in ids.enumerated() {
                try db.execute(sql: "UPDATE folders SET position = ? WHERE id = ?", arguments: [position, id])
            }
        }
    }
}
