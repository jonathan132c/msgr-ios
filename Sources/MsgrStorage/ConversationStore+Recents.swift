import Foundation
import GRDB

/// One person this account has a 1:1 chat with, as Add members' Recent chats lists them (MSGR-6.5-IOS). The aci stays
/// inside the shell, which hands the screen only an opaque handle.
public struct RecentDirectPeer: Equatable, Sendable {
    public let conversationID: String
    /// Lowercased.
    public let aci: String
    /// The conversation's title (`DisplayNameRule`), or nil when no name is known.
    public let title: String?
    /// The newest message's ms-epoch time.
    public let lastMessageAt: Int64

    public init(conversationID: String, aci: String, title: String?, lastMessageAt: Int64) {
        self.conversationID = conversationID
        self.aci = aci
        self.title = title
        self.lastMessageAt = lastMessageAt
    }
}

public extension ConversationStore {
    /// The people of accepted, unblocked direct conversations that hold at least one message, newest first (ties by
    /// conversation id). Message requests, blocked peers, Note to Self and a direct conversation with `ownAci` itself
    /// never appear. Read locally; nothing here touches the network.
    func recentDirectPeers(excludingAci ownAci: String) throws(MsgrStorageError) -> [RecentDirectPeer] {
        do {
            return try database.queue.read { db in
                try Row.fetchAll(
                    db,
                    sql: """
                    SELECT id, recipient_aci, title, last_message_at FROM conversations
                    WHERE kind = 'direct' AND request_state = 'accepted' AND blocked = 0
                        AND recipient_aci IS NOT NULL AND recipient_aci != ? AND last_message_at IS NOT NULL
                    ORDER BY last_message_at DESC, id
                    """,
                    arguments: [ownAci.lowercased()]
                ).map { row in
                    let title: String? = row["title"]
                    let named = title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    return RecentDirectPeer(
                        conversationID: row["id"],
                        aci: row["recipient_aci"],
                        title: named ? title : nil,
                        lastMessageAt: row["last_message_at"]
                    )
                }
            }
        } catch {
            throw .readFailed
        }
    }

    /// Every peer whose direct conversation is blocked (lowercased acis): Add members never offers them.
    func blockedDirectAcis() throws(MsgrStorageError) -> Set<String> {
        do {
            return try database.queue.read { db in
                try Set(String.fetchAll(
                    db,
                    sql: """
                    SELECT recipient_aci FROM conversations
                    WHERE kind = 'direct' AND blocked = 1 AND recipient_aci IS NOT NULL
                    """
                ))
            }
        } catch {
            throw .readFailed
        }
    }

    /// The title of the direct conversation with `aci` (`DisplayNameRule`), or nil when there is none or it is blank.
    func directTitle(aci: String) throws(MsgrStorageError) -> String? {
        do {
            return try database.queue.read { db in
                try String.fetchOne(
                    db,
                    sql: """
                    SELECT NULLIF(TRIM(title), '') FROM conversations WHERE kind = 'direct' AND recipient_aci = ?
                    """,
                    arguments: [aci.lowercased()]
                )
            }
        } catch {
            throw .readFailed
        }
    }
}
