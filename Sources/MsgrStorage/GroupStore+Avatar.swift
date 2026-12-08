import Foundation
import GRDB

/// A group's stored photo (MSGR-6.16-IOS, v32): the decrypted JPEG and the attachment id it was opened from.
public struct GroupAvatar: Equatable, Sendable {
    public let jpeg: Data
    /// The `avatarAttachmentId` these bytes came from: equal to the state's id = nothing to download.
    public let attachmentId: String

    public init(jpeg: Data, attachmentId: String) {
        self.jpeg = jpeg
        self.attachmentId = attachmentId
    }
}

/// The group photo (`group_avatars.avatar` + its token `groups.avatar_loaded_id`, v32). Only these two writers touch
/// them, so `save` (every rename, roster or permission change) keeps the photo; the chat list, the conversation header
/// and Group info read it. The bytes stay out of the `groups` row, so no group read or update carries them.
public extension GroupStore {
    /// The stored photo of `groupID`, or nil (none stored yet, removed, or an unknown group).
    func avatar(groupID: String) throws(MsgrStorageError) -> GroupAvatar? {
        try read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                SELECT a.avatar, g.avatar_loaded_id FROM groups g JOIN group_avatars a ON a.group_id = g.id
                WHERE g.id = ?
                """,
                arguments: [groupID.lowercased()]
            ), let jpeg: Data = row["avatar"], let id: String = row["avatar_loaded_id"] else { return nil }
            return GroupAvatar(jpeg: jpeg, attachmentId: id)
        }
    }

    /// The attachment id the stored photo of `groupID` was opened from, or nil (none stored, or an unknown group).
    /// Reads only `avatar_loaded_id`, never the photo BLOB: the refresh's equality check runs before every group send.
    /// The two writers below set or clear the token and the photo row together, so an id here always has its bytes.
    func avatarLoadedID(groupID: String) throws(MsgrStorageError) -> String? {
        try read { db in
            try String.fetchOne(
                db,
                sql: "SELECT avatar_loaded_id FROM groups WHERE id = ?",
                arguments: [groupID.lowercased()]
            )
        }
    }

    /// Stores `jpeg` as the photo of `groupID`, opened from `attachmentId`, replacing any older one.
    func setAvatar(groupID: String, jpeg: Data, attachmentId: String) throws(MsgrStorageError) {
        try writeAvatar(groupID: groupID, jpeg: jpeg, attachmentId: attachmentId)
    }

    /// Forgets the photo of `groupID` (its state no longer names one): every surface falls back to the initials.
    func clearAvatar(groupID: String) throws(MsgrStorageError) {
        try writeAvatar(groupID: groupID, jpeg: nil, attachmentId: nil)
    }

    /// The stored photo of the group whose conversation is `conversationID` (Group info's header), or nil.
    func avatar(conversationID: String) throws(MsgrStorageError) -> Data? {
        try read { db in
            try Data.fetchOne(
                db,
                sql: """
                SELECT a.avatar FROM groups g JOIN group_avatars a ON a.group_id = g.id WHERE g.conversation_id = ?
                """,
                arguments: [conversationID]
            )
        }
    }

    /// The token and the photo row in ONE transaction; the token's `UPDATE` must find the group first.
    private func writeAvatar(groupID: String, jpeg: Data?, attachmentId: String?) throws(MsgrStorageError) {
        let id = groupID.lowercased()
        do {
            try database.queue.write { db in
                try db.execute(
                    sql: "UPDATE groups SET avatar_loaded_id = ? WHERE id = ?",
                    arguments: [attachmentId, id]
                )
                guard db.changesCount > 0 else { throw MsgrStorageError.conversationNotFound }
                if let jpeg {
                    try db.execute(
                        sql: "INSERT OR REPLACE INTO group_avatars (group_id, avatar) VALUES (?, ?)",
                        arguments: [id, jpeg]
                    )
                } else {
                    try db.execute(sql: "DELETE FROM group_avatars WHERE group_id = ?", arguments: [id])
                }
            }
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .writeFailed
        }
    }
}
