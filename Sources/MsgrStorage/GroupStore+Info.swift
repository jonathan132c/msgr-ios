import Foundation
import GRDB
import MsgrCore

/// The Group info screen's read model (MSGR-6.3-IOS), kept apart from GroupStore.swift for its file length.
extension GroupStore {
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
                ),
                blockScreenshotters: record.blockScreenshotters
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
                   COALESCE(p.screenshots_allowed, 0) AS screenshots_allowed,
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
                isSelf: aci == own,
                screenshotsAllowed: aci != own && (row["screenshots_allowed"] as Bool? ?? false)
            )
        }
    }
}
