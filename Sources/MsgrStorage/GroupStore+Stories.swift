import Foundation
import GRDB

/// One group the story composer may post to (MSGR-23.15-IOS): the group's id, its name and how many members it has.
/// Plain values only — no aci and no key cross into the composer.
public struct StoryGroupAudience: Equatable, Hashable, Sendable, Identifiable {
    /// The server's group id, lowercased (also what a group story's `groupId` names).
    public let id: String
    public let name: String
    /// The roster's members that are not pending, this account included (the Group info screen's count).
    public let memberCount: Int

    public init(id: String, name: String, memberCount: Int) {
        self.id = id.lowercased()
        self.name = name
        self.memberCount = memberCount
    }
}

public extension GroupStore {
    /// The groups a story can go to, by name: only a server-confirmed group this account is a member of (never a
    /// placeholder, a pending join or a group it left) and that has a name to show. One read transaction.
    func storyAudiences() throws(MsgrStorageError) -> [StoryGroupAudience] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT g.id, TRIM(c.title) AS name,
                       (SELECT COUNT(*) FROM group_members m WHERE m.group_id = g.id AND m.role != 'pending')
                           AS member_count
                FROM groups g JOIN conversations c ON c.id = g.conversation_id
                WHERE g.membership = 'member' AND g.server_confirmed = 1 AND NULLIF(TRIM(c.title), '') IS NOT NULL
                ORDER BY TRIM(c.title) COLLATE NOCASE, g.id
                """
            ).map { row in
                StoryGroupAudience(id: row["id"], name: row["name"], memberCount: row["member_count"])
            }
        }
    }
}
