import Foundation
import GRDB
import MsgrCore

/// Own-device sync (MSGR-7.3-IOS): a text this account sent from another of its devices, applied inside
/// `MessageStore.apply`'s one transaction (the guid row and the message commit together).
extension MessageStore {
    /// Inserts `text` as an OUTGOING row, status `sent`, in the direct conversation with `destinationAci`. It carries
    /// the sending device's timer and, like any outgoing row, expires that long after it was sent. No unread bump and
    /// no typing change: it is ours. A destination that is not a UUID records only the guid (`.ignored`).
    static func applySentText(
        _ text: IncomingText,
        to destinationAci: String,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        guard let destination = UUID(uuidString: destinationAci).map({ $0.uuidString.lowercased() }) else {
            return .ignored
        }
        let conversationID = try sentConversation(db, with: destination)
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
        // MSGR-5.13-IOS: the card (never its thumbnail) is stored with the copy, in the same transaction.
        if let preview = text.linkPreview {
            try insertLinkPreview(
                db,
                messageID: id,
                NewLinkPreview(url: preview.url, title: preview.title, description: preview.description, thumbnail: nil)
            )
        }
        return .storedSentSync(messageID: id, conversationID: conversationID)
    }

    /// The direct conversation with `aci`, created when none exists. Unlike the receive path's
    /// `directConversation(_:creatingFor:)` it is created `accepted`, never a message request (MSGR-5.7-IOS): this
    /// account itself started it, from another device, exactly as `ConversationStore.openOrCreateDirectConversation`
    /// would on this one. An existing conversation keeps its request state.
    private static func sentConversation(_ db: Database, with aci: String) throws -> String {
        if let existing = try directConversation(db, of: aci) {
            return existing
        }
        let id = UUID().uuidString.lowercased()
        try db.execute(
            sql: """
            INSERT INTO conversations (id, kind, recipient_aci, request_state, timer_seconds)
            VALUES (?, 'direct', ?, 'accepted', \(defaultTimerSQL))
            """,
            arguments: [id, aci]
        )
        try PeerProfileStore.refreshTitle(db, aci: aci)
        return id
    }
}
