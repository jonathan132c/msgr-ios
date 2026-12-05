import Foundation
import GRDB

/// One conversation a camera-scanned safety number is compared against (MSGR-11.218-IOS): its id and stored title
/// only — no aci, no key, no message.
public struct SafetyScanCandidate: Equatable, Sendable {
    public let id: String
    public let title: String?

    public init(id: String, title: String?) {
        self.id = id
        self.title = title
    }
}

public extension ConversationStore {
    /// The accepted, unblocked DIRECT conversations in the chat list's order (pinned first, then newest first with
    /// message-less ones last, then by id), at most `limit` of them, read once (MSGR-11.218-IOS, a MSGR-31.12-IOS
    /// review nit). The same set and order the camera's scan took from the whole chat-list snapshot before, without
    /// its previews, avatars or message joins: Note to Self, groups, message requests and blocked chats are never
    /// candidates.
    func safetyScanCandidates(limit: Int) throws(MsgrStorageError) -> [SafetyScanCandidate] {
        do {
            return try database.queue.read { db in
                try Row.fetchAll(
                    db,
                    sql: """
                    SELECT id, title FROM conversations
                    WHERE kind = 'direct' AND request_state = 'accepted' AND COALESCE(blocked, 0) = 0
                    ORDER BY pinned DESC, last_message_at IS NULL, last_message_at DESC, id
                    LIMIT ?
                    """,
                    arguments: [max(limit, 0)]
                ).map { row in SafetyScanCandidate(id: row["id"], title: row["title"]) }
            }
        } catch {
            throw .readFailed
        }
    }
}
