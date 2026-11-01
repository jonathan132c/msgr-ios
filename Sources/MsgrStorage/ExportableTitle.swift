import GRDB
import MsgrCore

/// The ONE rule for a direct conversation's title as it may leave the phone (MSGR-2.12-IOS), shared by every exporter
/// of `conversations.title` — the linked initial-state snapshot (`LinkedStateInventoryStore`) and the history transfer
/// (`MessageStore.historyExport`) — so they cannot drift. The title is nil when it is only the address-book name of the
/// contact the user picked (`peer_profiles.contact_name`): that name is local-only and never exported. A title the
/// profile name or username resolves to (`DisplayNameRule` without the contact name) is kept, as is any other title.
enum ExportableTitle {
    /// The SQL select list a caller adds beside `c.title`, over `peer_profiles p` LEFT JOINed on the direct peer.
    static let peerColumns = "p.name AS peer_name, p.username AS peer_username, p.contact_name AS peer_contact_name"

    /// The join a caller adds to `conversations c`.
    static let peerJoin = "LEFT JOIN peer_profiles p ON c.kind = 'direct' AND p.aci = c.recipient_aci"

    static func resolve(title: String?, contactName: String?, profileName: String?, username: String?) -> String? {
        guard let title, let contactName, title == contactName else { return title }
        let shared = DisplayNameRule.resolve(profileName: profileName, username: username)
        return shared == title ? title : nil
    }

    /// `resolve` over a row carrying `title` and the `peerColumns` aliases.
    static func resolve(_ row: Row) -> String? {
        resolve(
            title: row["title"],
            contactName: row["peer_contact_name"],
            profileName: row["peer_name"],
            username: row["peer_username"]
        )
    }
}
