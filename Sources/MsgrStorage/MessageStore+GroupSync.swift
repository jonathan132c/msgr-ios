import Foundation
import GRDB
import LibSignalClient

/// MSGR-6.19-IOS (Jira MSGR-636): a group text this account sent from another of its devices (a group `sentSync`,
/// docs/content-schema.md "Group sent sync"), applied inside `MessageStore.apply`'s one transaction.
///
/// Invariants:
/// - The group must already be held here: an unknown (or non-UUID) group records only the guid (`.ignored`) — no
///   placeholder group and no conversation, unlike a peer's group text (`admitsGroupSender`'s placeholder) and the 1:1
///   copy's `sentConversation`, because a copy of our own message tells us nothing about the group.
/// - Exactly once: a copy of a text already held in that conversation at that timestamp (a replay under a new guid)
///   records only the guid, the `applySentText` rule.
extension MessageStore {
    /// An own-device copy: a 1:1 `sentText` (MSGR-7.3-IOS, `applySentText`; its routing moved here unchanged from
    /// MessageStore+SQL.swift for that file's length limit) or a group `sentGroupText`. Nothing else is routed here.
    static func applySentCopy(
        _ content: IncomingContent,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        switch content {
        case let .sentText(destinationAci, timestamp, body, quote, timer, preview):
            try applySentText(
                IncomingText(
                    timestamp: timestamp, body: body, quote: quote,
                    profileKey: nil, expireTimerSeconds: timer,
                    linkPreview: preview.map {
                        NewLinkPreview(url: $0.url, title: $0.title, description: $0.description, thumbnail: nil)
                    }
                ),
                to: destinationAci,
                from: source,
                db: db
            )
        case let .sentGroupText(groupID, timestamp, body, quote, timer):
            try applySentGroupText(
                IncomingText(
                    timestamp: timestamp, body: body, quote: quote, profileKey: nil, expireTimerSeconds: timer
                ),
                to: groupID,
                from: source,
                db: db
            )
        default:
            .ignored
        }
    }

    /// MSGR-33.17-IOS AC3(b): another own device's group `sentSync` of a `screenshotPolicy` (this account changed group
    /// `groupID`'s `blockScreenshotters` there), inside the envelope's protocol transaction (`context`): records
    /// `guid`, then `GroupStore.applyOwnScreenshotChange` — the "You …" row, never the group form. No notification.
    @discardableResult
    public func applyOwnGroupScreenshotPolicySync(
        groupID: String,
        on: Bool,
        timestamp: Int64,
        guid: String,
        receivedAt: Int64,
        context: StoreContext = NullContext()
    ) throws(MsgrStorageError) -> IncomingApplyOutcome {
        do {
            return try database.withProtocolDatabase(context: context) { db in
                try db.execute(
                    sql: "INSERT OR IGNORE INTO processed_envelopes (guid, processed_at) VALUES (?, ?)",
                    arguments: [guid, receivedAt]
                )
                guard db.changesCount > 0 else { return .duplicate }
                try GroupStore.applyOwnScreenshotChange(db, groupID: groupID, on: on, timestamp: timestamp)
                return .screenshotPolicyApplied
            }
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .writeFailed
        }
    }

    /// Inserts `text` as an OUTGOING row, status `sent`, in the conversation of group `groupID`, carrying the sending
    /// device's timer (expiring that long after it was sent). No unread bump and no typing change: it is ours.
    static func applySentGroupText(
        _ text: IncomingText,
        to groupID: String,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        guard let group = UUID(uuidString: groupID).map({ $0.uuidString.lowercased() }),
              let conversationID = try GroupStore.conversationID(db, groupID: group)
        else { return .ignored }
        // MSGR-11.229-IOS: the row itself is the 1:1 copy's (`insertSentCopy`, MessageStore+Sync.swift).
        guard let id = try insertSentCopy(text, conversationID: conversationID, from: source, db: db) else {
            return .ignored
        }
        return .storedSentSync(messageID: id, conversationID: conversationID)
    }
}
