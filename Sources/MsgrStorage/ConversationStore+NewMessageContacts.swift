import Foundation
import GRDB

/// One person the iPad New message sheet lists under "Contacts" (MSGR-32.6-IOS): the direct conversation's id and
/// stored title, and the validated username this device learned for them (nil when none) — no aci, avatar, message
/// body or key.
public struct NewMessageContactRecord: Equatable, Sendable {
    public let id: String
    public let title: String?
    public let username: String?
    /// MSGR-33.7-IOS: the peer's published "allows screenshots" flag (`peer_profiles.screenshots_allowed`).
    public let screenshotsAllowed: Bool

    public init(id: String, title: String?, username: String?, screenshotsAllowed: Bool = false) {
        self.screenshotsAllowed = screenshotsAllowed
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
            return try database.queue.read { db in try Self.fetchNewMessageContacts(db) }
        } catch {
            throw .readFailed
        }
    }

    /// MSGR-33.7-IOS: `newMessageContacts()` now and after every committed change to what it reads (a title, a block,
    /// a peer's "allows screenshots" flag), duplicates removed, so the open sheet redraws without reopening. A failed
    /// read ends the stream with `.readFailed`; cancelling its consumer stops it.
    func newMessageContactUpdates() -> AsyncThrowingStream<[NewMessageContactRecord], any Error> {
        database.observedUpdates(label: "msgr.storage.new-message-contacts-observation") { db in
            try Self.fetchNewMessageContacts(db)
        }
    }
}

extension ConversationStore {
    static func fetchNewMessageContacts(_ db: Database) throws -> [NewMessageContactRecord] {
        try Row.fetchAll(
            db,
            sql: """
            SELECT c.id, c.title, p.username, p.screenshots_allowed
            FROM conversations c
            LEFT JOIN peer_profiles p ON p.aci = c.recipient_aci
            WHERE c.kind = 'direct' AND c.request_state = 'accepted' AND COALESCE(c.blocked, 0) = 0
            ORDER BY c.title IS NULL, c.title COLLATE NOCASE, c.id
            """
        ).map { row in
            NewMessageContactRecord(
                id: row["id"],
                title: row["title"],
                username: row["username"],
                screenshotsAllowed: row["screenshots_allowed"] as Bool? ?? false
            )
        }
    }
}
