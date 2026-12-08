import Foundation
import GRDB
import MsgrCore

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
        let held = try Bool.fetchOne(
            db,
            sql: """
            SELECT EXISTS (SELECT 1 FROM messages
                WHERE conversation_id = ? AND direction = 'outgoing' AND kind = 'text' AND timestamp = ?)
            """,
            arguments: [conversationID, text.timestamp]
        ) ?? false
        guard !held else { return .ignored }
        let timer = DisappearingTimer.isOn(text.expireTimerSeconds)
            ? DisappearingTimer.normalized(text.expireTimerSeconds) : nil
        let id = UUID().uuidString.lowercased()
        let quote = text.quote
        try insert(
            db,
            NewMessage(
                id: id,
                conversationID: conversationID,
                timestamp: text.timestamp,
                body: text.body,
                direction: .outgoing,
                status: .sent,
                guid: source.guid,
                quoteTimestamp: quote?.timestamp,
                quoteAuthorAci: quote?.authorAci?.lowercased(),
                quoteText: quote?.text,
                expireTimerSeconds: timer,
                expiresAt: ExpiryRule.outgoingExpiry(sentAt: Self.date(text.timestamp), timerSeconds: timer)
                    .map(Self.milliseconds)
            ),
            senderDeviceId: source.deviceId
        )
        return .storedSentSync(messageID: id, conversationID: conversationID)
    }
}
