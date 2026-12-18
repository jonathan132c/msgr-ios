import Foundation
import GRDB
import MsgrCore

public extension StoryStore {
    func snapshot() throws(MsgrStorageError) -> [StoryListRow] {
        try read { try Self.fetchRows($0, now: now()) }
    }

    /// Any writer's committed inserts, deletions, view changes and conversation title changes reach this stream.
    /// Cancelling its consumer cancels GRDB. Clock changes are also filtered by the presenter on every render.
    func updates() -> AsyncThrowingStream<[StoryListRow], any Error> {
        let now = now
        let observation = ValueObservation.tracking { db in try Self.fetchRows(db, now: now()) }.removeDuplicates()
        return AsyncThrowingStream { continuation in
            let cancellable = observation.start(
                in: database.queue, scheduling: .async(onQueue: observationQueue),
                onError: { _ in continuation.finish(throwing: MsgrStorageError.readFailed) },
                onChange: { continuation.yield($0) }
            )
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }
}

extension StoryStore {
    static func fetchRows(_ db: Database, now: Int64) throws -> [StoryListRow] {
        let records = try Row.fetchAll(db, sql: """
        SELECT s.timestamp, s.expiresAt, s.viewed, s.groupId,
            COALESCE(g.conversation_id, c.id) AS handle,
            COALESCE(gc.title, c.title, 'Unknown') AS name,
            (SELECT p.screenshots_allowed FROM peer_profiles p WHERE s.groupId IS NULL AND p.aci = s.authorAci)
                AS peer_screenshots_allowed
        FROM stories s
        LEFT JOIN conversations c ON s.groupId IS NULL AND c.kind = 'direct' AND c.recipient_aci = s.authorAci
        LEFT JOIN groups g ON g.id = s.groupId
        LEFT JOIN conversations gc ON gc.id = g.conversation_id
        WHERE s.expiresAt > ? AND (SELECT stories FROM preferences WHERE id = 1) = 1
        ORDER BY s.timestamp DESC, s.authorAci
        """, arguments: [now])
        var grouped: [String: StoryRowAccumulator] = [:]
        for record in records {
            guard let handle: String = record["handle"] else { continue }
            let group: String? = record["groupId"]
            let id = (group == nil ? "direct-" : "group-") + handle
            let update = StoryUpdate(
                timestamp: record["timestamp"], expiresAt: record["expiresAt"], viewed: record["viewed"]
            )
            // Mutate the dictionary's stored array in place so each append is amortized constant time.
            grouped[id, default: StoryRowAccumulator(
                name: record["name"], isGroup: group != nil,
                tintIndex: AvatarMonogram.tintIndex(for: handle, count: 5),
                screenshotsAllowed: group == nil && (record["peer_screenshots_allowed"] as Bool? ?? false)
            )].updates.append(update)
        }
        return grouped.map { id, group in
            StoryListRow(
                id: id,
                name: group.name,
                isGroup: group.isGroup,
                tintIndex: group.tintIndex,
                updates: group.updates,
                peerScreenshotsAllowed: group.screenshotsAllowed
            )
        }.sorted {
            // The query already orders each group's updates newest first.
            let lhs = $0.updates.first?.timestamp ?? 0
            let rhs = $1.updates.first?.timestamp ?? 0
            return lhs == rhs ? $0.id < $1.id : lhs > rhs
        }
    }
}

private struct StoryRowAccumulator {
    let name: String
    let isGroup: Bool
    let tintIndex: Int
    /// MSGR-33.7-IOS: the author's `peer_profiles` flag (read inside the observation, so it follows live); false for
    /// a group.
    let screenshotsAllowed: Bool
    var updates: [StoryUpdate] = []
}
