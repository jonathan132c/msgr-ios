import Foundation
import LibSignalClient
import MsgrAPI
import MsgrStorage

/// What happened to the delivery receipt for a stored text.
public enum DeliveryReceiptOutcome: Equatable, Sendable {
    /// Submitted; the row is marked delivered.
    case sent
    /// Could not be submitted; the message is still stored and the row stays unacknowledged.
    case failed
    /// Not sent because the conversation is a pending message request or the peer is blocked (MSGR-5.7-IOS); Accept
    /// sends it later, derived from the still-unacknowledged row.
    case held
}

/// What processing one envelope did.
public enum EnvelopeOutcome: Equatable, Sendable {
    /// The envelope guid was already processed; nothing was decrypted or written.
    case duplicate
    /// A text was stored as `messageID`; `deliveryReceipt` says whether its delivery receipt went out.
    case storedText(messageID: String, deliveryReceipt: DeliveryReceiptOutcome)
    /// An attachment message was stored as `messageID` with its files pending download (MSGR-5.5-IOS); acknowledged
    /// like a text (its delivery receipt is held for a pending request exactly as a text's). Nothing was downloaded:
    /// `AttachmentDownloader` fetches the files after the envelope is acked.
    case storedAttachment(messageID: String, deliveryReceipt: DeliveryReceiptOutcome)
    /// A receipt, typing indicator, reaction, edit, pin, unsupported document or undecryptable envelope was applied
    /// (see `IncomingApplyOutcome`).
    case applied(IncomingApplyOutcome)
    /// The sender is blocked (MSGR-5.7-IOS): the envelope was decrypted only to keep the session in step, its content
    /// was NOT applied, and its guid was recorded, so the caller acks it and no row exists for it.
    case droppedFromBlocked
}

/// Decrypts and applies incoming envelopes (MSGR-4.6-IOS). It takes an `IncomingEnvelope` however it was fetched;
/// `DeliveryCoordinator` (MSGR-4.7-IOS) feeds it from the websocket and the `GET /messages` pull path, one at a time.
///
/// Invariants:
/// - A guid already in `processed_envelopes` returns `.duplicate` BEFORE decrypting: a second decrypt of the same
///   ciphertext would fail on the advanced ratchet, and a replay must be a no-op, not an error.
/// - `prekey` envelopes go through `signalDecryptPreKey`, `ciphertext` through `signalDecrypt`, both over the
///   MSGR-4.3-IOS stores; any other type is `.unsupportedEnvelopeType`. The plaintext is unpadded and parsed as a
///   `ContentDocument`; an unknown kind becomes an Unsupported system row, never dropped.
/// - Decryption's protocol-state changes, message / receipt / typing write and processed guid share ONE transaction.
///   A failed save or crash rolls them all back, so the same ciphertext can be decrypted on redelivery. Scoped
///   StoreContext callbacks reuse that transaction's connection without re-entering the database queue.
/// - Poison-proof (MSGR-4.7-IOS): an envelope LibSignalClient refuses (`.decryptionFailed`) is NOT thrown; it is
///   applied as an Undecryptable system row with its guid, in one transaction, and returns
///   `.applied(.storedUndecryptable)`, so the caller acks it and the queue moves on. A store callback failing inside
///   decryption (`identityKeyPair()` reading a locked Keychain) is NOT a refusal: it throws `.storage`, never acked, so
///   a message that can still be decrypted is never deleted from the server. Other failures still throw:
///   `.storage` / `.missingCredential` are transient (never ack them); `.unsupportedEnvelopeType` / `.invalidEnvelope`
///   are poison the caller records with `MessageStore.markProcessed` and acks.
/// - A text's shared profile key (MSGR-2.9-IOS) is learned inside that same `MessageStore.apply` transaction.
/// - After a text or an attachment message commits, a delivery receipt goes back to the sender (never gated on a
///   preference); a receipt that fails is reported, not thrown, because the message itself is stored. MSGR-5.7-IOS:
///   the receipt is HELD while the conversation is a pending message request (or the peer is blocked) — Accept sends
///   it from the unacknowledged row.
/// - An attachment document's transport keys and digests are written in the same transaction as the guid (rows
///   `pending`); no download runs here or before the caller's ack (MSGR-5.5-IOS).
/// - MSGR-5.7-IOS: an envelope from a blocked aci is decrypted (so the ratchet stays in step for a later unblock) but
///   never applied: only its guid is recorded (`markProcessed`, in the decryption's transaction), so the caller acks
///   it and no message row exists — an undecryptable one included. A transient store failure still throws and is never
///   acked.
/// - An actor; nothing here logs.
public actor EnvelopeProcessor {
    let store: MsgrSignalProtocolStore
    let messages: MessageStore
    let sender: MessageSender
    let clock: PreKeyClock
    let localAci: String
    let localDeviceId: Int

    /// `localAci` / `localDeviceId` are this device's credential identifiers (the address envelopes are encrypted to).
    public init(
        store: MsgrSignalProtocolStore,
        messages: MessageStore,
        sender: MessageSender,
        localAci: String,
        localDeviceId: Int,
        clock: PreKeyClock = .system
    ) {
        self.store = store
        self.messages = messages
        self.sender = sender
        self.localAci = localAci.lowercased()
        self.localDeviceId = localDeviceId
        self.clock = clock
    }

    /// Decrypts `envelope`, applies its content in one transaction, and acknowledges a text with a delivery receipt.
    public func process(_ envelope: IncomingEnvelope) async throws(EnvelopeFailure) -> EnvelopeOutcome {
        let applied: IncomingApplyOutcome
        let timestamp: Int64?
        switch try applyAtomically(envelope) {
        case .droppedFromBlocked:
            return .droppedFromBlocked
        case let .applied(outcome, contentTimestamp):
            applied = outcome
            timestamp = contentTimestamp
        }
        switch applied {
        case .duplicate:
            return .duplicate
        case let .storedText(messageID, conversationID):
            // A group text (MSGR-6.3-IOS) carries no 1:1 content timestamp here: no delivery receipt is sent for it.
            guard let timestamp else { return .storedText(messageID: messageID, deliveryReceipt: .failed) }
            let receipt = try await deliveryReceipt(
                messageID: messageID,
                conversationID: conversationID,
                timestamp: timestamp,
                to: envelope.sourceAci
            )
            return .storedText(messageID: messageID, deliveryReceipt: receipt)
        case let .storedAttachment(messageID, conversationID):
            guard let timestamp else { return .applied(applied) }
            let receipt = try await deliveryReceipt(
                messageID: messageID,
                conversationID: conversationID,
                timestamp: timestamp,
                to: envelope.sourceAci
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

    /// What `applyAtomically` committed: an applied envelope with its text / attachment content timestamp (nil for
    /// every other content), or a blocked sender's envelope recorded without being applied (MSGR-5.7-IOS).
    private enum AtomicApply {
        case applied(IncomingApplyOutcome, timestamp: Int64?)
        case droppedFromBlocked
    }

    /// No await or network work inside this boundary: every protocol callback and message write uses its context.
    /// An envelope from a blocked aci is decrypted (the ratchet stays in step) and only its guid is recorded.
    private func applyAtomically(_ envelope: IncomingEnvelope) throws(EnvelopeFailure) -> AtomicApply {
        do {
            return try store.withTransaction { context in
                if try messages.isProcessed(guid: envelope.guid, context: context) {
                    return .applied(.duplicate, timestamp: nil)
                }
                let source = try address(envelope.sourceAci.lowercased(), envelope.sourceDeviceId)
                let local = try address(localAci, localDeviceId)
                let receivedAt = Int64(clamping: clock.nowMilliseconds)
                let content: IncomingContent
                if let groupID = envelope.groupId {
                    let plaintext = try decryptGroup(envelope, from: source, context: context)
                    if try messages.isBlocked(aci: envelope.sourceAci, context: context) {
                        try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
                        return .droppedFromBlocked
                    }
                    content = Self.groupContent(
                        ContentDocument.decode(ContentPadding.unpad(plaintext)), groupID: groupID, envelope: envelope
                    )
                } else {
                    let plaintext = try decrypt(envelope, from: source, to: local, context: context)
                    if try messages.isBlocked(aci: envelope.sourceAci, context: context) {
                        try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
                        return .droppedFromBlocked
                    }
                    let document = ContentDocument.decode(ContentPadding.unpad(plaintext))
                    content = try receiveSenderKey(document, from: source, context: context)
                        ?? Self.content(document, envelope: envelope)
                }
                let applied = try messages.apply(
                    content,
                    guid: envelope.guid,
                    sourceAci: envelope.sourceAci,
                    sourceDeviceId: envelope.sourceDeviceId,
                    receivedAt: receivedAt,
                    context: context
                )
                let timestamp: Int64? = switch content {
                case let .text(value, _, _, _, _), let .attachment(value, _, _, _): value
                default: nil
                }
                return .applied(applied, timestamp: timestamp)
            }
        } catch EnvelopeFailure.decryptionFailed {
            // First roll back any callbacks the refused ciphertext ran, then record a poison placeholder alone — or,
            // for a blocked sender, only the guid (MSGR-5.7-IOS: nothing from a blocked aci is ever applied).
            return try storage {
                let receivedAt = Int64(clamping: clock.nowMilliseconds)
                if try messages.isBlocked(aci: envelope.sourceAci) {
                    let recorded = try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt)
                    return recorded ? .droppedFromBlocked : .applied(.duplicate, timestamp: nil)
                }
                return try .applied(
                    messages.apply(
                        .undecryptable(timestamp: envelope.timestamp),
                        guid: envelope.guid,
                        sourceAci: envelope.sourceAci,
                        sourceDeviceId: envelope.sourceDeviceId,
                        receivedAt: receivedAt
                    ),
                    timestamp: nil
                )
            }
        } catch let failure as EnvelopeFailure {
            throw failure
        } catch {
            throw .storage
        }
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

    private func decrypt(
        _ envelope: IncomingEnvelope,
        from source: ProtocolAddress,
        to local: ProtocolAddress,
        context: StoreContext
    ) throws(EnvelopeFailure) -> Data {
        do {
            switch envelope.type {
            case "prekey":
                return try signalDecryptPreKey(
                    message: PreKeySignalMessage(bytes: envelope.content),
                    from: source,
                    localAddress: local,
                    sessionStore: store,
                    identityStore: store,
                    preKeyStore: store,
                    signedPreKeyStore: store,
                    kyberPreKeyStore: store,
                    context: context
                )
            case "ciphertext":
                return try signalDecrypt(
                    message: SignalMessage(bytes: envelope.content),
                    from: source,
                    to: local,
                    sessionStore: store,
                    identityStore: store,
                    context: context
                )
            default:
                throw EnvelopeFailure.unsupportedEnvelopeType
            }
        } catch let failure as EnvelopeFailure {
            throw failure
        } catch is SignalError {
            // LibSignalClient refused the ciphertext itself (bad MAC, unknown prekey, replayed counter): poison.
            throw .decryptionFailed
        } catch {
            // LibSignalClient rethrows a store callback's own error unchanged, so anything that is not a SignalError
            // came from the stores (a Keychain read while the device is locked, a database failure). That is
            // transient: the envelope must stay unrecorded and unacked so it still decrypts once the store recovers.
            throw .storage
        }
    }

    /// What `document` means for storage; an unsupported document without a timestamp of its own takes the envelope's.
    static func content(_ document: ContentDocument, envelope: IncomingEnvelope) -> IncomingContent {
        switch document {
        case let .text(timestamp, body, quote, profileKey, timer):
            .text(
                timestamp: timestamp,
                body: body,
                quote: quote.map { QuoteReference(timestamp: $0.timestamp, authorAci: $0.authorAci, text: $0.text) },
                profileKey: profileKey,
                expireTimerSeconds: timer
            )
        case let .attachment(timestamp, body, attachments, timer):
            .attachment(
                timestamp: timestamp,
                body: body,
                attachments: attachments.map(pendingAttachment),
                expireTimerSeconds: timer
            )
        case let .timerUpdate(timestamp, seconds):
            .timerUpdate(timestamp: timestamp, expireTimerSeconds: seconds)
        case let .receipt(type, timestamps):
            .receipt(type, timestamps: timestamps)
        case let .typing(action, _):
            .typing(started: action == .started)
        case let .reaction(timestamp, target, emoji, remove):
            .reaction(
                target: InteractionTarget(timestamp: target.timestamp, authorAci: target.authorAci),
                emoji: emoji,
                remove: remove,
                timestamp: timestamp
            )
        case let .edit(timestamp, targetTimestamp, body):
            .edit(targetTimestamp: targetTimestamp, body: body, timestamp: timestamp)
        case let .pin(timestamp, target, unpin):
            .pin(
                target: InteractionTarget(timestamp: target.timestamp, authorAci: target.authorAci),
                unpin: unpin,
                timestamp: timestamp
            )
        case let .groupKey(groupID, key, revision):
            .groupKey(groupID: groupID, key: key, revision: revision)
        case .senderKeyDistribution:
            // Only reached when `receiveSenderKey` refused it; kept as Unsupported, never dropped.
            .unsupported(timestamp: envelope.timestamp)
        case let .unsupported(timestamp):
            .unsupported(timestamp: timestamp ?? envelope.timestamp)
        }
    }

    /// One received attachment as a `pending` row: downloaded only after the ack (`AttachmentDownloader`).
    private static func pendingAttachment(_ file: ContentDocument.Attachment) -> NewAttachment {
        NewAttachment(
            remoteID: file.attachmentId,
            contentType: file.contentType,
            fileName: file.fileName,
            size: file.size,
            durationMs: file.duration,
            width: file.width,
            height: file.height,
            viewOnce: file.viewOnce,
            digest: file.digest,
            transportKey: file.key,
            transportNonce: file.nonce,
            state: .pending
        )
    }

    private func address(_ name: String, _ deviceId: Int) throws(EnvelopeFailure) -> ProtocolAddress {
        guard let id = UInt32(exactly: deviceId), let address = try? ProtocolAddress(name: name, deviceId: id) else {
            throw .invalidEnvelope
        }
        return address
    }

    private func storage<T>(_ body: () throws -> T) throws(EnvelopeFailure) -> T {
        do {
            return try body()
        } catch {
            throw .storage
        }
    }
}

// MARK: - Groups (MSGR-6.3-IOS)

extension EnvelopeProcessor {
    /// `groupDecrypt` of a group fan-out envelope (type `ciphertext`) through the sender-key store; a refusal (no
    /// sender key from that sender yet, a key that was rotated away) is `.decryptionFailed`, recorded as Undecryptable.
    ///
    /// The relay's `groupId` tag is untrusted: the SenderKeyMessage's own distribution id (the group it was encrypted
    /// for) must equal it, checked BEFORE decrypting, or a relay could re-tag group A's ciphertext into group B's
    /// transcript. A mismatch is refused like any other undecryptable message and never advances the sender-key chain.
    private func decryptGroup(
        _ envelope: IncomingEnvelope,
        from source: ProtocolAddress,
        context: StoreContext
    ) throws(EnvelopeFailure) -> Data {
        guard envelope.type == "ciphertext" else { throw .unsupportedEnvelopeType }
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
    private func receiveSenderKey(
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
    /// group fan-out cannot carry is Unsupported.
    static func groupContent(
        _ document: ContentDocument,
        groupID: String,
        envelope: IncomingEnvelope
    ) -> IncomingContent {
        switch document {
        case let .text(timestamp, body, quote, _, timer):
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
