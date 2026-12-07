import GRDB

public extension GroupStore {
    /// Every group conversation's non-pending member count, keyed by conversation id, in ONE read (MSGR-11.223-IOS:
    /// the camera's Send to sheet counts members without loading each roster). A group with no non-pending member
    /// maps to 0; a conversation that is not a group is absent.
    func memberCountsByConversation() throws(MsgrStorageError) -> [String: Int] {
        try read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT g.conversation_id AS conversation_id, COUNT(m.aci) AS members
                FROM groups g JOIN conversations c ON c.id = g.conversation_id
                LEFT JOIN group_members m ON m.group_id = g.id AND m.role != ?
                GROUP BY g.conversation_id
                """,
                arguments: [GroupRole.pending.rawValue]
            )
            var counts: [String: Int] = [:]
            for row in rows {
                counts[row["conversation_id"]] = row["members"]
            }
            return counts
        }
    }
}
