import Foundation
import GRDB

/// MSGR-23.14-IOS: who a "My story" post goes to.
public extension MessageStore {
    /// The lowercased acis of every accepted, unblocked DIRECT conversation, ascending: the "Everyone you have a chat
    /// with" audience. Message requests, blocked peers, group conversations, Note to Self and `ownAci` itself never
    /// appear. Read locally; nothing here touches the network.
    func storyAudience(excludingAci ownAci: String) throws(MsgrStorageError) -> [String] {
        try read { db in
            try String.fetchAll(
                db,
                sql: """
                SELECT DISTINCT recipient_aci FROM conversations
                WHERE kind = 'direct' AND request_state = 'accepted' AND blocked = 0
                    AND recipient_aci IS NOT NULL AND recipient_aci != ?
                ORDER BY recipient_aci
                """,
                arguments: [ownAci.lowercased()]
            )
        }
    }

    /// MSGR-23.16-IOS: who a custom-list post goes to — `storyAudience(excludingAci:)`, the SAME accepted / unblocked
    /// direct-conversation filter, intersected with the list's stored `acis` (any case). A member since blocked, now a
    /// pending request, without a direct conversation, or this account itself is dropped here, at send time.
    func storyAudience(limitedTo acis: [String], excludingAci ownAci: String) throws(MsgrStorageError) -> [String] {
        let members = Set(acis.map { $0.lowercased() })
        guard !members.isEmpty else { return [] }
        return try storyAudience(excludingAci: ownAci).filter { members.contains($0) }
    }
}
