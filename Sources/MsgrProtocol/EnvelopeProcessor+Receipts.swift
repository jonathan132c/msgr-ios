import MsgrAPI
import MsgrStorage

/// `process`'s post-commit receipt half, kept out of `EnvelopeProcessor.swift` for its length limits.
extension EnvelopeProcessor {
    /// The post-commit half of `process` for an applied envelope: delivery receipts for stored texts / attachments.
    func finish(
        _ applied: IncomingApplyOutcome,
        timestamp: Int64?,
        envelope: IncomingEnvelope
    ) async throws(EnvelopeFailure) -> EnvelopeOutcome {
        switch applied {
        case .duplicate:
            if envelope.type == Self.storyType {
                onStoryDiscard(.duplicate)
            }
            return .duplicate
        case let .storedText(messageID, conversationID):
            // A group text (MSGR-6.3-IOS) carries no 1:1 content timestamp here: no delivery receipt is sent for it.
            guard let timestamp else { return .storedText(messageID: messageID, deliveryReceipt: .failed) }
            let receipt = try await deliveryReceipt(
                messageID: messageID, conversationID: conversationID, timestamp: timestamp, to: envelope.sourceAci
            )
            return .storedText(messageID: messageID, deliveryReceipt: receipt)
        case let .storedAttachment(messageID, conversationID):
            // MSGR-6.12-IOS: a group attachment carries no 1:1 content timestamp either, so no delivery receipt goes to
            // its sender — but it is still reported as a stored attachment, which is what makes the coordinator
            // announce it and download its files after the ack.
            guard let timestamp else { return .storedAttachment(messageID: messageID, deliveryReceipt: .failed) }
            let receipt = try await deliveryReceipt(
                messageID: messageID, conversationID: conversationID, timestamp: timestamp, to: envelope.sourceAci
            )
            return .storedAttachment(messageID: messageID, deliveryReceipt: receipt)
        default:
            return .applied(applied)
        }
    }

    /// Holds the delivery receipt for a pending request or blocked peer (MSGR-5.7-IOS); otherwise sends it.
    private func deliveryReceipt(
        messageID: String,
        conversationID: String,
        timestamp: Int64,
        to aci: String
    ) async throws(EnvelopeFailure) -> DeliveryReceiptOutcome {
        let access = try storage { try messages.access(conversationID: conversationID) }
        guard access.allowsReceiptsAndTyping else { return .held }
        return await acknowledge(messageID: messageID, timestamp: timestamp, to: aci) ? .sent : .failed
    }

    /// Sends the delivery receipt for one stored text and marks the row delivered; false when either step failed.
    private func acknowledge(messageID: String, timestamp: Int64, to aci: String) async -> Bool {
        do {
            try await sender.sendReceipt(.delivery, timestamps: [timestamp], to: aci)
            try messages.markIncomingDelivered(messageIDs: [messageID])
            return true
        } catch {
            return false
        }
    }
}
