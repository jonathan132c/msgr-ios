import Foundation
import GRDB

/// One conversation the share extension may share into (MSGR-28.4-IOS): its id and stored title only — no avatar, no
/// message body, no aci.
public struct ShareTarget: Equatable, Sendable {
    public let id: String
    public let title: String?

    public init(id: String, title: String?) {
        self.id = id
        self.title = title
    }
}

public extension ConversationStore {
    /// The chat list's conversations minus blocked ones, in the chat list's order (pinned first, then newest first with
    /// message-less conversations last, then by id; message requests never listed), read once. A narrow read for the
    /// share extension: it decodes no peer avatar and joins no message, so the extension's tight memory budget is spent
    /// on the share itself.
    func shareTargets() throws(MsgrStorageError) -> [ShareTarget] {
        do {
            return try database.queue.read { db in
                try Row.fetchAll(
                    db,
                    sql: """
                    SELECT id, title FROM conversations
                    WHERE request_state = 'accepted' AND COALESCE(blocked, 0) = 0
                    ORDER BY pinned DESC, last_message_at IS NULL, last_message_at DESC, id
                    """
                ).map { row in ShareTarget(id: row["id"], title: row["title"]) }
            }
        } catch {
            throw .readFailed
        }
    }
}
