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

/// The group photo's columns (`groups.avatar` / `avatar_loaded_id`, v32). Only these two writers touch them, so
/// `save` (every rename, roster or permission change) keeps the photo; the chat list, the conversation header and
/// Group info read it.
public extension GroupStore {
    /// The stored photo of `groupID`, or nil (none stored yet, removed, or an unknown group).
    func avatar(groupID: String) throws(MsgrStorageError) -> GroupAvatar? {
        try read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT avatar, avatar_loaded_id FROM groups WHERE id = ?",
                arguments: [groupID.lowercased()]
            ), let jpeg: Data = row["avatar"], let id: String = row["avatar_loaded_id"] else { return nil }
            return GroupAvatar(jpeg: jpeg, attachmentId: id)
        }
    }

    /// The attachment id the stored photo of `groupID` was opened from, or nil (none stored, or an unknown group).
    /// Reads only `avatar_loaded_id`, never the photo BLOB: the refresh's equality check runs before every group send.
    /// The two writers below set or clear both columns together, so an id here always has its bytes.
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
                sql: "SELECT avatar FROM groups WHERE conversation_id = ?",
                arguments: [conversationID]
            )
        }
    }

    private func writeAvatar(groupID: String, jpeg: Data?, attachmentId: String?) throws(MsgrStorageError) {
        do {
            try database.queue.write { db in
                try db.execute(
                    sql: "UPDATE groups SET avatar = ?, avatar_loaded_id = ? WHERE id = ?",
                    arguments: [jpeg, attachmentId, groupID.lowercased()]
                )
                guard db.changesCount > 0 else { throw MsgrStorageError.conversationNotFound }
            }
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .writeFailed
        }
    }
}
