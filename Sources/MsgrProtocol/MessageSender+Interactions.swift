import Foundation
import LibSignalClient
import MsgrCore
import MsgrStorage

/// MSGR-5.7-IOS: reactions, edits and pins (docs/content-schema.md), and the message-request gate on everything this
/// device would otherwise tell a peer it has not accepted (or has blocked).
///
/// Each interaction is written locally first (the same SQL the receive path uses), then encrypted and submitted like a
/// text; a submission that fails leaves the local write and throws. None is sent to a conversation that is pending or
/// blocked (`.conversationNotAccepted`, nothing written).
public extension MessageSender {
    /// Reacts to `messageID` in `conversationID` with `emoji` (replacing this device's earlier reaction), or takes the
    /// reaction back (`remove`).
    func sendReaction(
        conversationID: String,
        messageID: String,
        emoji: String,
        remove: Bool
    ) async throws(MessageSendFailure) {
        let local = try localAddress()
        let recipient = try acceptedRecipient(conversationID)
        let target = try storage { try messages.quoteReference(messageID: messageID) }
        let timestamp = nextTimestamp()
        try storage {
            try messages.recordOwnReaction(
                messageID: messageID,
                emoji: emoji,
                remove: remove,
                localAci: local.name,
                at: timestamp
            )
        }
        let document = ContentDocument.reaction(
            timestamp: timestamp,
            target: ContentDocument.Target(timestamp: target.timestamp, authorAci: target.authorAci ?? local.name),
            emoji: emoji,
            remove: remove
        )
        try await submit(document, timestamp: timestamp, to: recipient)
        // MSGR-7.5-IOS: the account's other devices apply it too (a `sentSync` of the reaction; never fails the send).
        await syncSent(document, to: recipient, timestamp: timestamp)
    }

    /// Replaces the body of this device's own text `messageID` with `body` (within 24 h of it; else
    /// `.editNotAllowed`), keeping the old body in the Edited history.
    func sendEdit(conversationID: String, messageID: String, body: String) async throws(MessageSendFailure) {
        let recipient = try acceptedRecipient(conversationID)
        let timestamp = nextTimestamp()
        let targetTimestamp = try storage {
            try messages.recordOwnEdit(messageID: messageID, body: body, at: timestamp)
        }
        let document = ContentDocument.edit(timestamp: timestamp, targetTimestamp: targetTimestamp, body: body)
        try await submit(document, timestamp: timestamp, to: recipient)
        await syncSent(document, to: recipient, timestamp: timestamp)
    }

    /// Pins (at most 3 per chat: the oldest pin is released) or unpins `messageID` for both sides.
    func sendPin(conversationID: String, messageID: String, unpin: Bool) async throws(MessageSendFailure) {
        let local = try localAddress()
        let recipient = try acceptedRecipient(conversationID)
        let target = try storage { try messages.quoteReference(messageID: messageID) }
        let timestamp = nextTimestamp()
        try storage { try messages.recordOwnPin(messageID: messageID, unpin: unpin, at: timestamp) }
        let document = ContentDocument.pin(
            timestamp: timestamp,
            target: ContentDocument.Target(timestamp: target.timestamp, authorAci: target.authorAci ?? local.name),
            unpin: unpin
        )
        try await submit(document, timestamp: timestamp, to: recipient)
        await syncSent(document, to: recipient, timestamp: timestamp)
    }

    /// A typing indicator for `conversationID`'s peer: false without sending anything while the conversation is a
    /// pending request or blocked, or Typing indicators is off.
    @discardableResult
    func sendTyping(_ action: TypingAction, conversationID: String) async throws(MessageSendFailure) -> Bool {
        let recipient = try storage { try messages.recipientAci(conversationID: conversationID) }
        let access = try storage { try messages.access(conversationID: conversationID) }
        guard access.allowsReceiptsAndTyping else { return false }
        return try await sendTyping(action, to: recipient)
    }

    /// Accept's second half: sends the delivery receipts held while `conversationID` was a pending request — one per
    /// sender, naming every incoming text whose receipt was never submitted — and marks those rows delivered. Returns
    /// how many receipts were submitted. Nothing is sent while the conversation is still pending or blocked.
    @discardableResult
    func sendHeldDeliveryReceipts(conversationID: String) async throws(MessageSendFailure) -> Int {
        let access = try storage { try messages.access(conversationID: conversationID) }
        guard access.allowsReceiptsAndTyping else { return 0 }
        let held = try storage { try messages.undeliveredIncoming(conversationID: conversationID) }
        var order: [String] = []
        var bySender: [String: [UnreadIncoming]] = [:]
        for row in held {
            if bySender[row.senderAci] == nil {
                order.append(row.senderAci)
            }
            bySender[row.senderAci, default: []].append(row)
        }
        var submitted = 0
        for aci in order {
            let rows = bySender[aci] ?? []
            if try await sendReceipt(.delivery, timestamps: rows.map(\.timestamp), to: aci) {
                submitted += 1
            }
            try storage { try messages.markIncomingDelivered(messageIDs: rows.map(\.id)) }
        }
        // MSGR-7.5-IOS: the account's other devices learn these rows are delivered (a `readSync` of type delivery).
        if !held.isEmpty {
            await syncMessageState(.delivery, rows: held, at: nextTimestamp())
        }
        return submitted
    }
}

extension MessageSender {
    /// The peer of an accepted, unblocked `conversationID`; `.conversationNotAccepted` otherwise. Also gates
    /// `sendTimerUpdate` (MessageSender+Timer).
    func acceptedRecipient(_ conversationID: String) throws(MessageSendFailure) -> String {
        let recipient = try storage { try messages.recipientAci(conversationID: conversationID) }
        let access = try storage { try messages.access(conversationID: conversationID) }
        guard access.allowsReceiptsAndTyping else { throw .conversationNotAccepted }
        return recipient
    }
}
