import Foundation
import GRDB

/// One person the iPad New message sheet lists under "Contacts" (MSGR-32.6-IOS): the direct conversation's id and
/// stored title, and the validated username this device learned for them (nil when none) — no aci, avatar, message
/// body or key.
public struct NewMessageContactRecord: Equatable, Sendable {
    public let id: String
    public let title: String?
    public let username: String?

    public init(id: String, title: String?, username: String?) {
        self.id = id
        self.title = title
        self.username = username
    }
}

public extension ConversationStore {
    /// The New message sheet's contacts: every ACCEPTED, UNBLOCKED direct conversation, by title (case-insensitive,
    /// untitled last, then id), read once with the peer's username joined from `peer_profiles`. Groups, Note to Self,
    /// message requests and blocked chats are never listed, and the chat list's folder filter and search never apply.
    /// A narrow read: it decodes no avatar and joins no message.
    func newMessageContacts() throws(MsgrStorageError) -> [NewMessageContactRecord] {
        do {
            return try database.queue.read { db in
                try Row.fetchAll(
                    db,
                    sql: """
                    SELECT c.id, c.title, p.username
                    FROM conversations c
                    LEFT JOIN peer_profiles p ON p.aci = c.recipient_aci
                    WHERE c.kind = 'direct' AND c.request_state = 'accepted' AND COALESCE(c.blocked, 0) = 0
                    ORDER BY c.title IS NULL, c.title COLLATE NOCASE, c.id
                    """
                ).map { row in
                    NewMessageContactRecord(id: row["id"], title: row["title"], username: row["username"])
                }
            }
        } catch {
            throw .readFailed
        }
    }
}
