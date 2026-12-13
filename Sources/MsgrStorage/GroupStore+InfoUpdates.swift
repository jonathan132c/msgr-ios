import Foundation
import GRDB

/// The Group info screen's live read (MSGR-33.7-IOS): the same snapshot `info(conversationID:localAci:)` returns, now
/// and after every committed change to what it reads — the roster's `peer_profiles` join included — so a profile fetch
/// that changes a member's screenshot flag (or name) reaches an open screen without reopening it.
public extension GroupStore {
    /// `info(conversationID:localAci:)` now and after every committed change to it (GRDB `ValueObservation`,
    /// duplicates removed). A read that finds no group (left, disbanded, wiped) yields nothing; a failed read ends the
    /// stream with `.readFailed`. Cancelling the consuming task stops it.
    func infoUpdates(conversationID: String, localAci: String) -> AsyncThrowingStream<GroupInfoSnapshot, any Error> {
        let observation = ValueObservation
            .tracking { db in try Self.infoSnapshot(db, conversationID: conversationID, localAci: localAci) }
            .removeDuplicates()
        let queue = database.queue
        let scheduler = DispatchQueue(label: "msgr.storage.group-info-observation")
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let cancellable = observation.start(
                in: queue,
                scheduling: .async(onQueue: scheduler),
                onError: { _ in continuation.finish(throwing: MsgrStorageError.readFailed) },
                onChange: { snapshot in
                    if let snapshot {
                        continuation.yield(snapshot)
                    }
                }
            )
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }
}

extension GroupStore {
    /// The info screen's snapshot inside an open transaction; nil when `conversationID` is no group.
    static func infoSnapshot(_ db: Database, conversationID: String, localAci: String) throws -> GroupInfoSnapshot? {
        guard let record = try fetch(db, sql: "g.conversation_id = ?", argument: conversationID) else {
            return nil
        }
        let members = try rosterMembers(db, groupID: record.id, own: localAci.lowercased())
        return try GroupInfoSnapshot(
            groupID: record.id,
            conversationID: conversationID,
            name: record.name,
            description: record.description,
            timerSeconds: record.timerSeconds,
            permissions: record.permissions,
            inviteLinkId: record.inviteLinkId,
            inviteLinkApproval: record.inviteLinkApproval,
            membership: record.membership,
            members: members.filter(\.isSelf) + members.filter { !$0.isSelf },
            avatar: Data.fetchOne(
                db,
                sql: "SELECT avatar FROM group_avatars WHERE group_id = ?",
                arguments: [record.id]
            ),
            blockScreenshotters: record.blockScreenshotters
        )
    }
}
