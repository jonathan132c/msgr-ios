import Foundation
import GRDB
import LibSignalClient
import MsgrCore

/// Where an incoming typing indicator belongs (MSGR-22.4-IOS): the conversation whose chat-list entry it updates, read
/// inside the envelope's own transaction so it agrees with what the apply wrote.
public extension MessageStore {
    /// The conversation a typing indicator from `sourceAci` belongs to, or nil when it belongs to none:
    /// - without `groupID`, the sender's direct conversation (nil when there is none);
    /// - with `groupID`, that group's conversation, but only when this device holds the group AND the sender is an
    ///   active member (`admin` / `member`) — an unknown group, a stranger, a pending joiner or a removed member is
    ///   nil. A group signal is never resolved to a direct conversation.
    func typingConversation(
        sourceAci: String,
        groupID: String?,
        context: StoreContext = NullContext()
    ) throws(MsgrStorageError) -> String? {
        do {
            return try database.withProtocolDatabase(context: context) { db in
                let aci = sourceAci.lowercased()
                guard let groupID else { return try Self.directConversation(db, of: aci) }
                let id = groupID.lowercased()
                guard let conversationID = try GroupStore.conversationID(db, groupID: id) else { return nil }
                let role = try String.fetchOne(
                    db,
                    sql: "SELECT role FROM group_members WHERE group_id = ? AND aci = ?",
                    arguments: [id, aci]
                )
                let active = role == GroupRole.admin.rawValue || role == GroupRole.member.rawValue
                return active ? conversationID : nil
            }
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .readFailed
        }
    }
}
