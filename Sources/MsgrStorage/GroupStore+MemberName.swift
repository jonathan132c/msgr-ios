import GRDB

/// A group member's name (moved out of GroupStore.swift for its length limit when MSGR-18.5-IOS put the private
/// nickname first).
public extension GroupStore {
    /// The name this device knows for `aci` in `groupID` (the private nickname this account gave it, MSGR-18.5-IOS,
    /// then the other DisplayNameRule sources). A legacy direct title or roster name is used only when the shared
    /// resolver knows nothing. The same helper supplies info-screen member rows.
    func memberName(groupID: String, aci: String) throws(MsgrStorageError) -> String? {
        try read { db in
            try Self.memberName(db, groupID: groupID.lowercased(), aci: aci.lowercased())
        }
    }

    internal static func memberName(_ db: Database, groupID: String, aci: String) throws -> String? {
        if let name = try PeerProfileStore.displayName(db, aci: aci) {
            return name
        }
        return try String.fetchOne(
            db,
            sql: """
            SELECT COALESCE(
                (SELECT NULLIF(TRIM(d.title), '') FROM conversations d
                 WHERE d.kind = 'direct' AND d.recipient_aci = ?1),
                (SELECT NULLIF(TRIM(display_name), '') FROM group_members WHERE group_id = ?2 AND aci = ?1)
            )
            """,
            arguments: [aci, groupID]
        )
    }
}
