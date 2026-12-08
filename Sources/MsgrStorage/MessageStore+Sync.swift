import Foundation
import GRDB
import MsgrCore

/// Own-device sync (MSGR-7.3-IOS): a text this account sent from another of its devices, applied inside
/// `MessageStore.apply`'s one transaction (the guid row and the message commit together).
extension MessageStore {
    /// Inserts `text` as an OUTGOING row, status `sent`, in the direct conversation with `destinationAci`. It carries
    /// the sending device's timer and, like any outgoing row, expires that long after it was sent. No unread bump and
    /// no typing change: it is ours. A destination that is not a UUID records only the guid (`.ignored`), and so does
    /// a copy of a text already held at that timestamp (MSGR-7.5-IOS: exactly once).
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
        guard let id = try insertSentCopy(text, conversationID: conversationID, from: source, db: db) else {
            return .ignored
        }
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

    /// The row both own-device copies share (MSGR-11.229-IOS: one body for `applySentText` and `applySentGroupText`,
    /// which differ only in how they resolve `conversationID`): `text` inserted as an OUTGOING row, status `sent`,
    /// carrying the sending device's timer and expiring that long after it was sent. Returns the new message id, or
    /// nil — nothing written — when the account's own text at that timestamp is already held in that conversation
    /// (MSGR-7.5-IOS: a copy replayed under a new guid converges exactly once; the caller records only the guid).
    static func insertSentCopy(
        _ text: IncomingText,
        conversationID: String,
        from source: EnvelopeSource,
        db: Database
    ) throws -> String? {
        let held = try Bool.fetchOne(
            db,
            sql: """
            SELECT EXISTS (SELECT 1 FROM messages
                WHERE conversation_id = ? AND direction = 'outgoing' AND kind = 'text' AND timestamp = ?)
            """,
            arguments: [conversationID, text.timestamp]
        ) ?? false
        guard !held else { return nil }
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
        return id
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
