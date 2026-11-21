import Foundation
import LibSignalClient
import MsgrAPI
import MsgrStorage

// MARK: - Groups (MSGR-6.3-IOS)

/// The group half of `EnvelopeProcessor`: sender-key decryption and the 1:1 sender-key hand-off. Kept apart so the
/// actor's file stays within the length limit; every call still runs inside the envelope's one transaction.
extension EnvelopeProcessor {
    /// `groupDecrypt` of a group fan-out envelope (type `ciphertext`, or `story` for a group story — MSGR-23.15-IOS)
    /// through the sender-key store; a refusal (no sender key from that sender yet, a key that was rotated away) is
    /// `.decryptionFailed`, recorded as Undecryptable (a story's guid alone, `.story(.decryptionRefused)`).
    ///
    /// The relay's `groupId` tag is untrusted: the SenderKeyMessage's own distribution id (the group it was encrypted
    /// for) must equal it, checked BEFORE decrypting, or a relay could re-tag group A's ciphertext into group B's
    /// transcript. A mismatch is refused like any other undecryptable message and never advances the sender-key chain.
    func decryptGroup(
        _ envelope: IncomingEnvelope,
        from source: ProtocolAddress,
        context: StoreContext
    ) throws(EnvelopeFailure) -> Data {
        guard [MessageSender.groupEnvelopeType, Self.storyType].contains(envelope.type) else {
            throw .unsupportedEnvelopeType
        }
        guard let tagged = envelope.groupId.flatMap(UUID.init(uuidString:)),
              let message = try? SenderKeyMessage(bytes: envelope.content),
              message.distributionId == tagged
        else { throw .decryptionFailed }
        do {
            return try groupDecrypt(envelope.content, from: source, store: store, context: context)
        } catch is SignalError {
            throw .decryptionFailed
        } catch {
            throw .storage
        }
    }

    /// Processes a 1:1 `senderKeyDistribution` document into the sender-key store (LibSignalClient, inside the
    /// envelope's
    /// transaction) and returns what to record; nil for any other document. A message that does not parse or names a
    /// different distribution id than its group returns nil, so it is stored as Unsupported.
    func receiveSenderKey(
        _ document: ContentDocument,
        from source: ProtocolAddress,
        context: StoreContext
    ) throws(EnvelopeFailure) -> IncomingContent? {
        guard case let .senderKeyDistribution(groupID, bytes) = document else { return nil }
        let message: SenderKeyDistributionMessage
        do {
            message = try SenderKeyDistributionMessage(bytes: bytes)
        } catch {
            return nil
        }
        guard let expected = UUID(uuidString: groupID), message.distributionId == expected else { return nil }
        do {
            try processSenderKeyDistributionMessage(message, from: source, store: store, context: context)
        } catch is SignalError {
            return nil
        } catch {
            throw .storage
        }
        return .senderKeyDistribution(groupID: groupID)
    }

    /// What a decrypted group document means for storage: a text goes to the group's conversation; anything else a
    /// group fan-out cannot carry is Unsupported. A group text's link preview (MSGR-5.13-IOS) is not stored: group
    /// sends carry none, so the text alone is kept.
    static func groupContent(
        _ document: ContentDocument,
        groupID: String,
        envelope: IncomingEnvelope
    ) -> IncomingContent {
        switch document {
        case let .text(timestamp, body, quote, _, timer, _, _):
            .groupText(
                groupID: groupID.lowercased(),
                timestamp: timestamp,
                body: body,
                quote: quote.map { QuoteReference(timestamp: $0.timestamp, authorAci: $0.authorAci, text: $0.text) },
                expireTimerSeconds: timer
            )
        case let .unsupported(timestamp):
            .unsupported(timestamp: timestamp ?? envelope.timestamp)
        default:
            .unsupported(timestamp: envelope.timestamp)
        }
    }
}
