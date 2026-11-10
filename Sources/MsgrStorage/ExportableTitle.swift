import GRDB
import MsgrCore

/// The ONE rule for a direct conversation's title as it may leave the phone (MSGR-2.12-IOS), shared by every exporter
/// of `conversations.title` — the linked initial-state snapshot (`LinkedStateInventoryStore`), the history transfer
/// (`MessageStore.historyExport`) and secure backups (`MessageStore.backupConversations`) — so they cannot drift.
/// A title that is only a LOCAL name is never exported:
/// - the address-book name of the contact the user picked (`peer_profiles.contact_name`, MSGR-2.12-IOS): nil;
/// - the private nickname this account gave the peer (`peer_profiles.nickname`, MSGR-18.5-IOS): replaced by the name
///   the profile name or username resolves to, or nil — a nickname travels only as its own `nicknameSync` document.
/// A title the profile name or username resolves to (`DisplayNameRule` without the local names) is kept, as is any
/// other title.
enum ExportableTitle {
    /// The SQL select list a caller adds beside `c.title`, over `peer_profiles p` LEFT JOINed on the direct peer.
    static let peerColumns = """
    p.name AS peer_name, p.username AS peer_username, p.contact_name AS peer_contact_name, \
    p.nickname AS peer_nickname
    """

    /// The join a caller adds to `conversations c`.
    static let peerJoin = "LEFT JOIN peer_profiles p ON c.kind = 'direct' AND p.aci = c.recipient_aci"

    static func resolve(
        title: String?,
        contactName: String?,
        profileName: String?,
        username: String?,
        nickname: String? = nil
    ) -> String? {
        let shared = DisplayNameRule.resolve(profileName: profileName, username: username)
        if let title, let nickname = nickname.flatMap(ContactNickname.init), title == nickname.value {
            return shared
        }
        guard let title, let contactName, title == contactName else { return title }
        return shared == title ? title : nil
    }

    /// `resolve` over a row carrying `title` and the `peerColumns` aliases.
    static func resolve(_ row: Row) -> String? {
        resolve(
            title: row["title"],
            contactName: row["peer_contact_name"],
            profileName: row["peer_name"],
            username: row["peer_username"],
            nickname: row["peer_nickname"]
        )
    }
}
