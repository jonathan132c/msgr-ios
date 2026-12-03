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

/// The share extension's eligibility rule, stated once (MSGR-11.209-IOS): an accepted, unblocked conversation.
private let shareTargetEligibility = "request_state = 'accepted' AND COALESCE(blocked, 0) = 0"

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
                    WHERE \(shareTargetEligibility)
                    ORDER BY pinned DESC, last_message_at IS NULL, last_message_at DESC, id
                    """
                ).map { row in ShareTarget(id: row["id"], title: row["title"]) }
            }
        } catch {
            throw .readFailed
        }
    }

    /// The one share target with `id`, or nil when the share extension would not list it (unknown, a message request
    /// or blocked) — the same rule as `shareTargets()`, read as one row (MSGR-11.209-IOS: an accepted send's donation
    /// checks one conversation without reading and sorting every target).
    func shareTarget(id: String) throws(MsgrStorageError) -> ShareTarget? {
        do {
            return try database.queue.read { db in
                try Row.fetchOne(
                    db,
                    sql: "SELECT id, title FROM conversations WHERE id = ? AND \(shareTargetEligibility)",
                    arguments: [id]
                ).map { row in ShareTarget(id: row["id"], title: row["title"]) }
            }
        } catch {
            throw .readFailed
        }
    }
}
