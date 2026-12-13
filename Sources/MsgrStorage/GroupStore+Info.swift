import Foundation
import GRDB
import MsgrCore

/// The Group info screen's read model (MSGR-6.3-IOS), kept apart from GroupStore.swift for its file length. The
/// snapshot itself is `infoSnapshot` (GroupStore+InfoUpdates.swift), shared with the live `infoUpdates` stream; the
/// roster is `rosterMembers` (GroupStore+Roster.swift).
public extension GroupStore {
    /// The group info screen's data for `conversationID`; `localAci` marks this account's row (listed first).
    func info(conversationID: String, localAci: String) throws(MsgrStorageError) -> GroupInfoSnapshot {
        let snapshot = try read { db in try Self.infoSnapshot(db, conversationID: conversationID, localAci: localAci) }
        guard let snapshot else { throw .conversationNotFound }
        return snapshot
    }
}
