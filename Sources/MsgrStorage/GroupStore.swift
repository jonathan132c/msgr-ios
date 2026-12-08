import Foundation
import GRDB
import MsgrCore

/// Groups over the encrypted database (MSGR-6.3-IOS, v10): the decrypted group state, the server's roster and
/// permissions, the group key, and the group conversation they belong to.
///
/// Invariants:
/// - A group's conversation is a `conversations` row of kind `group`: its title is the group name and its
///   `timer_seconds` the group's disappearing-message timer, so every existing reader (chat list, conversation screen,
///   expiry job) works unchanged.
/// - The group key lives only in `groups.group_key` (SQLCipher). `rotateKey` (and `forgetSenderKeys`, keeping the
///   key, for a member who left) deletes EVERY `sender_keys` row of the group and clears `sender_key_distributed`.
/// - `server_confirmed` (v11) is 0 only for a placeholder seeded by an unverified 1:1 sender (see `applyGroupKey`).
/// - Every read and write is one transaction on the one `MsgrDatabase.queue`; no GRDB type crosses this API.
/// - Screens get `GroupInfoSnapshot` (opaque `memberID`s, never an aci). Nothing here logs; errors are payload-free.
public final class GroupStore: Sendable {
    let database: MsgrDatabase

    public init(database: MsgrDatabase) {
        self.database = database
    }

    // MARK: - Writes

    /// Creates or replaces the local copy of `record` (state, roster, permissions, key, revision) and its group
    /// conversation, created on first save (with `conversationID` when given, a fresh id otherwise). Members already on
    /// the roster keep their `memberID`, display name and label unless `record` names new ones. Returns the
    /// conversation id.
    @discardableResult
    public func save(_ record: GroupRecord, conversationID: String? = nil) throws(MsgrStorageError) -> String {
        try write { db in try Self.save(record, db: db, newConversationID: conversationID) }
    }

    /// Replaces a placeholder group (one this account never joined, seeded by an unverified 1:1 `groupKey` or text)
    /// with `record` and forgets every sender key of the group, in one transaction, so nothing the seeding sender chose
    /// survives a real join. Returns the conversation id.
    @discardableResult
    public func resetPlaceholder(_ record: GroupRecord) throws(MsgrStorageError) -> String {
        try write { db in
            let conversationID = try Self.save(record, db: db)
            try Self.clearSenderKeys(db, groupID: record.id)
            return conversationID
        }
    }

    /// Replaces the group key with `key` at `revision` and forgets every sender key of the group (this device's and
    /// every member's), so the next send redistributes under a fresh chain.
    public func rotateKey(groupID: String, key: Data, revision: Int) throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: "UPDATE groups SET group_key = ?, revision = ?, sender_key_distributed = 0 WHERE id = ?",
                arguments: [key, revision, groupID.lowercased()]
            )
            guard db.changesCount > 0 else { throw MsgrStorageError.conversationNotFound }
            try Self.clearSenderKeys(db, groupID: groupID)
        }
    }

    /// Forgets every sender key of the group and clears `sender_key_distributed`, keeping the group key: an active
    /// member left, so the next send redistributes a chain the leaver never received.
    public func forgetSenderKeys(groupID: String) throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: "UPDATE groups SET sender_key_distributed = 0 WHERE id = ?",
                arguments: [groupID.lowercased()]
            )
            try Self.clearSenderKeys(db, groupID: groupID)
        }
    }

    /// Records whether this device's current sender key reached every member.
    public func setSenderKeyDistributed(groupID: String, _ distributed: Bool) throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: "UPDATE groups SET sender_key_distributed = ? WHERE id = ?",
                arguments: [distributed ? 1 : 0, groupID.lowercased()]
            )
        }
    }

    /// Records that `acis` are owed the group's current key (before a key fan-out starts).
    public func addPendingKeyRecipients(groupID: String, _ acis: [String]) throws(MsgrStorageError) {
        try write { db in
            for aci in acis {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO group_key_pending (group_id, aci) VALUES (?, ?)",
                    arguments: [groupID.lowercased(), aci.lowercased()]
                )
            }
        }
    }

    /// Clears `acis` from the members owed the group's key (their `groupKey` was accepted, or they left the roster).
    public func removePendingKeyRecipients(groupID: String, _ acis: [String]) throws(MsgrStorageError) {
        try write { db in
            for aci in acis {
                try db.execute(
                    sql: "DELETE FROM group_key_pending WHERE group_id = ? AND aci = ?",
                    arguments: [groupID.lowercased(), aci.lowercased()]
                )
            }
        }
    }

    /// Inserts a group system row ("You changed the group name", "Ines added Priya") into the group's conversation.
    /// Returns its id.
    @discardableResult
    public func insertSystemRow(
        groupID: String,
        text: String,
        timestamp: Int64,
        direction: MessageDirection = .outgoing
    ) throws(MsgrStorageError) -> String {
        let id = UUID().uuidString.lowercased()
        try write { db in
            guard let conversationID = try Self.conversationID(db, groupID: groupID) else {
                throw MsgrStorageError.conversationNotFound
            }
            try MessageStore.insert(
                db,
                NewMessage(
                    id: id,
                    conversationID: conversationID,
                    timestamp: timestamp,
                    body: text,
                    kind: .system,
                    direction: direction,
                    status: direction == .outgoing ? .sent : nil
                )
            )
        }
        return id
    }

    // MARK: - Reads

    /// The group `groupID`, or nil.
    public func group(id groupID: String) throws(MsgrStorageError) -> GroupRecord? {
        try read { db in try Self.fetch(db, sql: "g.id = ?", argument: groupID.lowercased()) }
    }

    /// The group whose conversation is `conversationID`, or nil (a direct conversation, an unknown id).
    public func group(conversationID: String) throws(MsgrStorageError) -> GroupRecord? {
        try read { db in try Self.fetch(db, sql: "g.conversation_id = ?", argument: conversationID) }
    }

    /// The members still owed the group's current key (an earlier fan-out did not reach them), sorted.
    public func pendingKeyRecipients(groupID: String) throws(MsgrStorageError) -> [String] {
        try read { db in
            try String.fetchAll(
                db,
                sql: "SELECT aci FROM group_key_pending WHERE group_id = ? ORDER BY aci",
                arguments: [groupID.lowercased()]
            )
        }
    }

    /// The conversation of `groupID`, or nil.
    public func conversationID(groupID: String) throws(MsgrStorageError) -> String? {
        try read { db in try Self.conversationID(db, groupID: groupID) }
    }

    /// The roster row's aci behind an opaque `memberID` (what the info screen's Approve / Reject name), or nil.
    public func aci(memberID: String) throws(MsgrStorageError) -> String? {
        try read { db in
            try String.fetchOne(db, sql: "SELECT aci FROM group_members WHERE member_id = ?", arguments: [memberID])
        }
    }

    /// The group info screen's data for `conversationID`; `localAci` marks this account's row (listed first).
    public func info(conversationID: String, localAci: String) throws(MsgrStorageError) -> GroupInfoSnapshot {
        let snapshot: GroupInfoSnapshot? = try read { db in
            guard let record = try Self.fetch(db, sql: "g.conversation_id = ?", argument: conversationID) else {
                return nil
            }
            let members = try Self.rosterMembers(db, groupID: record.id, own: localAci.lowercased())
            return try GroupInfoSnapshot(
                groupID: record.id,
                conversationID: conversationID,
                name: record.name,
                description: record.description,
                timerSeconds: record.timerSeconds,
                permissions: record.permissions,
                inviteLinkId: record.inviteLinkId,
                inviteLinkApproval: record.inviteLinkApproval,
                membership: record.membership,
                members: members.filter(\.isSelf) + members.filter { !$0.isSelf },
                avatar: Data.fetchOne(
                    db,
                    sql: "SELECT avatar FROM group_avatars WHERE group_id = ?",
                    arguments: [record.id]
                )
            )
        }
        guard let snapshot else { throw .conversationNotFound }
        return snapshot
    }

    /// The roster of `groupID` in position order, each member named by `DisplayNameRule` (nickname first) from name
    /// sources joined into the ONE roster query, else the direct chat's title / the roster's own display name.
    private static func rosterMembers(_ db: Database, groupID: String, own: String) throws -> [GroupMemberSnapshot] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT m.member_id, m.aci, m.role, m.label,
                   p.nickname, p.name AS profile_name, p.username, p.contact_name,
                   COALESCE(NULLIF(TRIM(d.title), ''), NULLIF(TRIM(m.display_name), '')) AS fallback_name
            FROM group_members m
            LEFT JOIN peer_profiles p ON p.aci = m.aci
            LEFT JOIN conversations d ON d.kind = 'direct' AND d.recipient_aci = m.aci
            WHERE m.group_id = ? ORDER BY m.position
            """,
            arguments: [groupID]
        )
        return try rows.map { row -> GroupMemberSnapshot in
            guard let role = GroupRole(rawValue: row["role"]) else { throw MsgrStorageError.corruptRecord }
            let aci: String = row["aci"]
            // All name sources arrived with the roster; resolving a member must not read the database again.
            let fallbackName: String? = row["fallback_name"]
            let name = DisplayNameRule.resolve(
                nickname: row["nickname"],
                profileName: row["profile_name"],
                username: row["username"],
                deviceContactName: row["contact_name"]
            ) ?? fallbackName
            return GroupMemberSnapshot(
                memberID: row["member_id"],
                name: name,
                label: row["label"],
                role: role,
                isSelf: aci == own
            )
        }
    }

    // MARK: - Transactions

    func read<T>(_ body: (Database) throws -> T) throws(MsgrStorageError) -> T {
        do {
            return try database.queue.read(body)
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .readFailed
        }
    }

    private func write<T>(_ body: (Database) throws -> T) throws(MsgrStorageError) -> T {
        do {
            return try database.queue.write(body)
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .writeFailed
        }
    }
}

/// GroupStore's SQL: every statement runs inside a transaction the public API (or `MessageStore.apply`) opened.
extension GroupStore {
    static func conversationID(_ db: Database, groupID: String) throws -> String? {
        try String.fetchOne(
            db,
            sql: "SELECT conversation_id FROM groups WHERE id = ?",
            arguments: [groupID.lowercased()]
        )
    }

    /// Deletes every sender key (any sender, any device) of `groupID`'s distribution id. The protocol store writes the
    /// distribution id as `UUID.uuidString` (uppercase), so the id is normalised the same way.
    static func clearSenderKeys(_ db: Database, groupID: String) throws {
        guard let distribution = UUID(uuidString: groupID)?.uuidString else { return }
        try db.execute(sql: "DELETE FROM sender_keys WHERE distribution_id = ?", arguments: [distribution])
    }

    static func save(_ record: GroupRecord, db: Database, newConversationID: String? = nil) throws -> String {
        let timer = DisappearingTimer.normalized(record.timerSeconds)
        let conversationID: String
        if let existing = try Self.conversationID(db, groupID: record.id) {
            conversationID = existing
            try db.execute(
                sql: "UPDATE conversations SET title = ?, timer_seconds = ? WHERE id = ?",
                arguments: [record.name, timer > 0 ? timer : nil, conversationID]
            )
        } else {
            conversationID = newConversationID ?? UUID().uuidString.lowercased()
            try db.execute(
                sql: "INSERT INTO conversations (id, kind, title, timer_seconds) VALUES (?, 'group', ?, ?)",
                arguments: [conversationID, record.name, timer > 0 ? timer : nil]
            )
        }
        try db.execute(
            sql: """
            INSERT INTO groups (
                id, conversation_id, group_key, revision, description, avatar_attachment_id, add_members,
                send_messages, edit_info, pin_messages, invite_link_id, invite_link_approval, membership,
                sender_key_distributed, server_confirmed
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT (id) DO UPDATE SET
                group_key = excluded.group_key, revision = excluded.revision, description = excluded.description,
                avatar_attachment_id = excluded.avatar_attachment_id, add_members = excluded.add_members,
                send_messages = excluded.send_messages, edit_info = excluded.edit_info,
                pin_messages = excluded.pin_messages, invite_link_id = excluded.invite_link_id,
                invite_link_approval = excluded.invite_link_approval, membership = excluded.membership,
                sender_key_distributed = excluded.sender_key_distributed,
                server_confirmed = excluded.server_confirmed
            """,
            arguments: [
                record.id, conversationID, record.key, record.revision, record.description,
                record.avatarAttachmentId, record.permissions.addMembers.rawValue,
                record.permissions.sendMessages.rawValue, record.permissions.editInfo.rawValue,
                record.permissions.pinMessages.rawValue, record.inviteLinkId, record.inviteLinkApproval ? 1 : 0,
                record.membership.rawValue, record.senderKeyDistributed ? 1 : 0, record.serverConfirmed ? 1 : 0,
            ]
        )
        try replaceMembers(record, db: db)
        return conversationID
    }

    private static func replaceMembers(_ record: GroupRecord, db: Database) throws {
        let existing = try Row.fetchAll(
            db,
            sql: "SELECT aci, member_id, display_name, label FROM group_members WHERE group_id = ?",
            arguments: [record.id]
        )
        var kept: [String: Row] = [:]
        for row in existing {
            kept[row["aci"]] = row
        }
        try db.execute(sql: "DELETE FROM group_members WHERE group_id = ?", arguments: [record.id])
        for (position, member) in record.members.enumerated() {
            let previous = kept[member.aci]
            let memberID: String = previous?["member_id"] ?? UUID().uuidString.lowercased()
            let name: String? = member.displayName ?? previous?["display_name"]
            let label: String? = member.label ?? previous?["label"]
            try db.execute(
                sql: """
                INSERT INTO group_members (group_id, aci, member_id, role, position, display_name, label)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [record.id, member.aci, memberID, member.role.rawValue, position, name, label]
            )
        }
    }

    /// The record matching `sql` (a predicate over `groups g`), or nil.
    static func fetch(_ db: Database, sql predicate: String, argument: String) throws -> GroupRecord? {
        guard let row = try Row.fetchOne(
            db,
            sql: """
            SELECT g.*, c.title, c.timer_seconds FROM groups g JOIN conversations c ON c.id = g.conversation_id
            WHERE \(predicate)
            """,
            arguments: [argument]
        ) else { return nil }
        let id: String = row["id"]
        let members = try Row.fetchAll(
            db,
            sql: "SELECT aci, role, display_name, label FROM group_members WHERE group_id = ? ORDER BY position",
            arguments: [id]
        ).map { member -> GroupMember in
            guard let role = GroupRole(rawValue: member["role"]) else { throw MsgrStorageError.corruptRecord }
            return GroupMember(
                aci: member["aci"],
                role: role,
                displayName: member["display_name"],
                label: member["label"]
            )
        }
        guard let addMembers = GroupAccess(rawValue: row["add_members"]),
              let sendMessages = GroupAccess(rawValue: row["send_messages"]),
              let editInfo = GroupAccess(rawValue: row["edit_info"]),
              let pinMessages = GroupAccess(rawValue: row["pin_messages"]),
              let membership = GroupMembership(rawValue: row["membership"])
        else { throw MsgrStorageError.corruptRecord }
        let timer: Int? = row["timer_seconds"]
        return GroupRecord(
            id: id,
            key: row["group_key"],
            revision: row["revision"],
            name: row["title"],
            description: row["description"],
            avatarAttachmentId: row["avatar_attachment_id"],
            timerSeconds: timer ?? 0,
            permissions: GroupPermissions(
                addMembers: addMembers,
                sendMessages: sendMessages,
                editInfo: editInfo,
                pinMessages: pinMessages
            ),
            inviteLinkId: row["invite_link_id"],
            inviteLinkApproval: row["invite_link_approval"],
            membership: membership,
            members: members,
            senderKeyDistributed: row["sender_key_distributed"],
            serverConfirmed: row["server_confirmed"]
        )
    }
}
