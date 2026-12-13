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
    /// MSGR-6.18-IOS (Jira MSGR-637): `typing` is admitted too — msgr-desktop's group typing tags every item `typing`
    /// (MSGR-22.3-DESKTOP), and such an item applies only a typing document (`decryptedContent`'s guard).
    ///
    /// The relay's `groupId` tag is untrusted: the SenderKeyMessage's own distribution id (the group it was encrypted
    /// for) must equal it, checked BEFORE decrypting, or a relay could re-tag group A's ciphertext into group B's
    /// transcript. A mismatch is refused like any other undecryptable message and never advances the sender-key chain.
    func decryptGroup(
        _ envelope: IncomingEnvelope,
        from source: ProtocolAddress,
        context: StoreContext
    ) throws(EnvelopeFailure) -> Data {
        guard [MessageSender.groupEnvelopeType, Self.storyType, TypingEnvelope.type].contains(envelope.type) else {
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

    /// What a decrypted group item becomes: a typing document goes to `groupTyping`; MSGR-6.18-IOS AC2: anything
    /// else in a `typing`-tagged item (msgr-desktop's tag) is Unsupported — `.unsupportedEnvelopeType`, thrown after
    /// decrypting, so the envelope's transaction writes nothing (no message row, no Unsupported system row) and
    /// `DeliveryCoordinator` marks its guid processed and acks it as poison; every other document is `groupContent`.
    func groupDecrypted(
        _ document: ContentDocument,
        groupID: String,
        _ envelope: IncomingEnvelope,
        context: StoreContext
    ) throws -> Decrypted {
        if case let .typing(action, _, documentGroup) = document {
            return try groupTyping(action, groupID: groupID, documentGroup: documentGroup, envelope, context)
        }
        if envelope.type == TypingEnvelope.type {
            throw EnvelopeFailure.unsupportedEnvelopeType
        }
        return .content(Self.groupContent(document, groupID: groupID, envelope: envelope))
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
        // MSGR-33.15-IOS: a wiped group's sender key is never stored again; storage records the guid only.
        if try storage({ try messages.isGroupWiped(groupID, context: context) }) {
            return .senderKeyDistribution(groupID: groupID)
        }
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

    /// What a decrypted group document means for storage: a text or (MSGR-6.12-IOS) an attachment goes to the group's
    /// conversation — an attachment with the `groupId` its document names, which storage re-checks against the tag —
    /// and anything else a group fan-out cannot carry is Unsupported. A group text's link preview (MSGR-5.13-IOS) is
    /// not stored: group sends carry none, so the text alone is kept.
    static func groupContent(
        _ document: ContentDocument,
        groupID: String,
        envelope: IncomingEnvelope
    ) -> IncomingContent {
        switch document {
        case let .text(timestamp, body, quote, _, timer, _, _, _):
            .groupText(
                groupID: groupID.lowercased(),
                timestamp: timestamp,
                body: body,
                quote: quote.map { QuoteReference(timestamp: $0.timestamp, authorAci: $0.authorAci, text: $0.text) },
                expireTimerSeconds: timer
            )
        case let .attachment(timestamp, body, files, timer, documentGroup):
            .groupAttachment(
                groupID: groupID.lowercased(),
                documentGroupID: documentGroup,
                timestamp: timestamp,
                body: body,
                attachments: files.map(pendingAttachment),
                expireTimerSeconds: timer
            )
        case let .unsupported(timestamp):
            .unsupported(timestamp: timestamp ?? envelope.timestamp)
        default:
            .unsupported(timestamp: envelope.timestamp)
        }
    }
}
