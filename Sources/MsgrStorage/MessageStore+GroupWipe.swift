import Foundation
import GRDB
import LibSignalClient

/// What `MessageStore.wipeGroup` removed: the ids of every message the group's conversation held (so the shell can
/// remove their delivered and pending notifications) — empty when the device did not hold the group.
public struct GroupWipe: Equatable, Sendable {
    /// Every deleted message id of the group's conversation, oldest first.
    public let messageIDs: [String]
    /// Whether this device held the group (a conversation was deleted).
    public let heldGroup: Bool

    public init(messageIDs: [String], heldGroup: Bool) {
        self.messageIDs = messageIDs
        self.heldGroup = heldGroup
    }
}

/// The ONE group wipe (MSGR-33.15-IOS; MSGR-33.4-IOS's admin disband reuses it) and the disband bookkeeping
/// (`v33_group_wipe`).
///
/// Invariants:
/// - The database part of a wipe is ONE transaction: the group's conversation goes (its `ON DELETE CASCADE`s take the
///   `groups` row, roster, owed keys, photo, every message and with them reactions, pins, edits, attachment rows, link
///   previews and owed reaction notifications, plus the draft column, typing row, call history, chat background and
///   pending shares), the group's sender keys and extension-notified markers are deleted, the group is recorded in
///   `wiped_groups` and any pending disband for it is cleared. No system row is written. All or none.
/// - Attachment FILES are removed only after that commit, through `attachmentFiles` (their ids read before the
///   delete), so a failed transaction never loses a file whose row survives.
/// - A wipe is idempotent: wiping a group this device does not hold (or already wiped) deletes nothing and only makes
///   sure the tombstone exists.
/// - A group-tagged envelope — or a 1:1 `groupKey` / `senderKeyDistribution` — naming a wiped group is never applied
///   (`isGroupWiped`, `MessageStore+Groups`), so nothing recreates it as a placeholder.
/// - Nothing here logs.
public extension MessageStore {
    /// Wipes `groupID` from this device (see the extension's invariants) and returns what it removed.
    @discardableResult
    func wipeGroup(id groupID: String, now: Date = Date()) throws(MsgrStorageError) -> GroupWipe {
        let id = groupID.lowercased()
        let wiped: (wipe: GroupWipe, files: [(messageID: String, fileIDs: [String])]) = try write { db in
            var messageIDs: [String] = []
            var files: [(messageID: String, fileIDs: [String])] = []
            let conversationID = try GroupStore.conversationID(db, groupID: id)
            if let conversationID {
                messageIDs = try String.fetchAll(
                    db,
                    sql: "SELECT id FROM messages WHERE conversation_id = ? ORDER BY timestamp, rowid",
                    arguments: [conversationID]
                )
                if !messageIDs.isEmpty {
                    // Read before the delete: the cascade takes the rows that name the files. Every statement here is
                    // conversation-scoped (one bound argument), never one variable per message, so a group longer
                    // than SQLite's bound-variable limit is still wiped (MSGR-11.32-IOS / MSGR-11.73-IOS).
                    files = try ConversationStore.localFiles(conversationID: conversationID, db: db)
                    try AccountStateVersions.prune(db, conversationID: conversationID)
                    try db.execute(
                        sql: """
                        DELETE FROM extension_notified
                        WHERE message_id IN (SELECT id FROM messages WHERE conversation_id = ?)
                        """,
                        arguments: [conversationID]
                    )
                }
                try db.execute(sql: "DELETE FROM conversations WHERE id = ?", arguments: [conversationID])
            }
            try db.execute(sql: "DELETE FROM groups WHERE id = ?", arguments: [id])
            try GroupStore.clearSenderKeys(db, groupID: id)
            try db.execute(sql: "DELETE FROM group_disband_pending WHERE group_id = ?", arguments: [id])
            try db.execute(
                sql: "INSERT OR IGNORE INTO wiped_groups (group_id, wiped_at) VALUES (?, ?)",
                arguments: [id, Self.milliseconds(now)]
            )
            return (GroupWipe(messageIDs: messageIDs, heldGroup: conversationID != nil), files)
        }
        for entry in wiped.files {
            attachmentFiles.removeAttachmentFiles(messageID: entry.messageID, fileIDs: entry.fileIDs)
        }
        return wiped.wipe
    }

    /// Whether `groupID` was wiped here. Inside an envelope's protocol transaction pass its `context`.
    func isGroupWiped(
        _ groupID: String,
        context: StoreContext = NullContext()
    ) throws(MsgrStorageError) -> Bool {
        do {
            return try database.withProtocolDatabase(context: context) { db in
                try Self.isGroupWiped(db, groupID: groupID)
            }
        } catch {
            throw .readFailed
        }
    }

    /// Whether this device holds `groupID` AND `aci` is an active member (`admin` / `member`) of it — the only sender
    /// whose `groupDisband` is recorded (a stranger, a pending joiner, a removed member or a group this device does not
    /// hold is dropped, so no hint can make the device ask about, or tombstone, a group it never held). Inside an
    /// envelope's protocol transaction pass its `context`.
    func isActiveGroupMember(
        _ aci: String,
        groupID: String,
        context: StoreContext = NullContext()
    ) throws(MsgrStorageError) -> Bool {
        do {
            return try database.withProtocolDatabase(context: context) { db in
                let id = groupID.lowercased()
                guard try GroupStore.conversationID(db, groupID: id) != nil else { return false }
                let role = try String.fetchOne(
                    db,
                    sql: "SELECT role FROM group_members WHERE group_id = ? AND aci = ?",
                    arguments: [id, aci.lowercased()]
                )
                return role == GroupRole.admin.rawValue || role == GroupRole.member.rawValue
            }
        } catch {
            throw .readFailed
        }
    }

    /// Records a received `groupDisband` for `groupID` as awaiting its `GET /groups/{id}` confirmation, inside the
    /// envelope's protocol transaction (`context`) so it commits with the decrypt and the guid.
    func recordGroupDisbandPending(
        _ groupID: String,
        receivedAt: Int64,
        context: StoreContext = NullContext()
    ) throws(MsgrStorageError) {
        do {
            try database.withProtocolDatabase(context: context) { db in
                try db.execute(
                    sql: "INSERT OR IGNORE INTO group_disband_pending (group_id, received_at) VALUES (?, ?)",
                    arguments: [groupID.lowercased(), receivedAt]
                )
            }
        } catch {
            throw .writeFailed
        }
    }

    /// The groups whose disband still awaits confirmation, oldest first.
    func pendingGroupDisbands() throws(MsgrStorageError) -> [String] {
        try read { db in
            try String.fetchAll(db, sql: "SELECT group_id FROM group_disband_pending ORDER BY received_at, group_id")
        }
    }

    /// Drops a pending disband without wiping (its `GET /groups/{id}` answered 200 or 403).
    func clearGroupDisbandPending(_ groupID: String) throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: "DELETE FROM group_disband_pending WHERE group_id = ?",
                arguments: [groupID.lowercased()]
            )
        }
    }

    internal static func isGroupWiped(_ db: Database, groupID: String) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS (SELECT 1 FROM wiped_groups WHERE group_id = ?)",
            arguments: [groupID.lowercased()]
        ) ?? false
    }
}
