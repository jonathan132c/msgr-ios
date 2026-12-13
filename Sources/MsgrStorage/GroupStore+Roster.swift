import Foundation
import GRDB
import MsgrCore

extension GroupStore {
    /// The roster of `groupID` in position order, each member named by `DisplayNameRule` (nickname first) from name
    /// sources joined into the ONE roster query, else the direct chat's title / the roster's own display name.
    ///
    /// MSGR-33.7-IOS: the same join carries each member's `peer_profiles.screenshots_allowed` (v34), so the member's
    /// warning dot follows the flag a profile fetch stored; a member without a profile row, and this account's own row
    /// (no peer profile of itself), read false — the shell supplies the own row's local setting.
    ///
    /// (Moved out of GroupStore.swift, unchanged apart from that column, for its file_length.)
    static func rosterMembers(_ db: Database, groupID: String, own: String) throws -> [GroupMemberSnapshot] {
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
            let flagged: Bool = row["screenshots_allowed"]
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
                allowsScreenshots: aci != own && flagged
            )
        }
    }
}
