import Foundation
import MsgrStorage

/// Note to Self (MSGR-4.23-IOS): a text sent into the pinned note-to-self conversation is stored and marked `sent` on
/// this device and never leaves it as a peer submit.
///
/// Invariants:
/// - Note to Self has no peer (`recipient_aci` is NULL, `MessageStore.recipientAci` throws for it), so `sendText`
///   asks `MessageStore.isNoteToSelf` BEFORE resolving a peer and comes here instead: there is nobody to encrypt for,
///   so nothing is submitted to the relay — no `GET /keys`, no `PUT /messages`.
/// - The row is the same one the direct path writes (`insertOutgoingText`: the timer, the quote and the card in one
///   transaction, with a timestamp reserved through `nextTimestamp()` so it orders with every other send), but written
///   `sent` in that same transaction: its "server accepted" moment is the local commit, so it is never committed
///   pending and the commit-driven observations fire once.
/// - A link-preview card keeps its thumbnail only as the local re-sealed copy (`localLinkPreview`): nobody will ever
///   fetch an uploaded one, so it is never uploaded and the send never waits on the network.
/// - No own-device `sentSync` fan-out (MSGR-7.3-IOS): `MessageStore.applySentText` files a copy under the DIRECT
///   conversation with its `destinationAci`, so a copy naming this account's own aci would create a bogus self-direct
///   chat on every linked device. Syncing Note to Self to linked devices needs a destination the receiving side maps
///   to its own note-to-self conversation — a follow-up to MSGR-7.3-IOS, not a reason for this send to fail.
/// - Nothing logs.
extension MessageSender {
    /// Stores `body` in the note-to-self conversation `conversationID` as an outgoing `sent` row and returns its id.
    /// A link-preview card is bounded and checked exactly as on the direct path, so the sender sees the same card.
    func sendNoteToSelf(
        _ conversationID: String,
        _ body: String,
        _ quoteMessageID: String?,
        _ linkPreview: OutgoingLinkPreview?,
        _ messageID: String?
    ) async throws(MessageSendFailure) -> String {
        var quote: QuoteReference?
        if let quoteMessageID {
            let reference = try storage { try messages.quoteReference(messageID: quoteMessageID) }
            // Every message of Note to Self is this account's; the author is recorded as the own aci when known.
            let author = try? localAddress().name
            quote = QuoteReference(
                timestamp: reference.timestamp,
                authorAci: reference.authorAci ?? author,
                text: reference.text
            )
        }
        let timestamp = nextTimestamp()
        return try insertOutgoingText(
            conversationID: conversationID,
            body: body,
            quote: quote,
            timestamp: timestamp,
            card: localLinkPreview(linkPreview, body: body),
            status: .sent,
            messageID: messageID
        ).id
    }
}
