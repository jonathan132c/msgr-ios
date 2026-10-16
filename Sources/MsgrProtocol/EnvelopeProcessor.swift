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
/// - The message / receipt / typing write and the guid's `processed_envelopes` row are ONE transaction
///   (`MessageStore.apply`). Decryption commits its own session writes first (LibSignalClient never runs inside a
///   database transaction here), so a crash between the two loses that one message: its redelivery fails to decrypt
///   and is recorded as Undecryptable.
/// - Poison-proof (MSGR-4.7-IOS): an envelope LibSignalClient refuses (`.decryptionFailed`) is NOT thrown; it is
///   applied as an Undecryptable system row with its guid, in one transaction, and returns
///   `.applied(.storedUndecryptable)`, so the caller acks it and the queue moves on. A store callback failing inside
///   decryption (`identityKeyPair()` reading a locked Keychain) is NOT a refusal: it throws `.storage`, never acked, so
///   a message that can still be decrypted is never deleted from the server. Other failures still throw:
///   `.storage` / `.missingCredential` are transient (never ack them); `.unsupportedEnvelopeType` / `.invalidEnvelope`
///   are poison the caller records with `MessageStore.markProcessed` and acks.
/// - After a text or an attachment message commits, a delivery receipt goes back to the sender (never gated on a
///   preference); a receipt that fails is reported, not thrown, because the message itself is stored. MSGR-5.7-IOS:
///   the receipt is HELD while the conversation is a pending message request (or the peer is blocked) — Accept sends
///   it from the unacknowledged row.
/// - An attachment document's transport keys and digests are written in the same transaction as the guid (rows
///   `pending`); no download runs here or before the caller's ack (MSGR-5.5-IOS).
/// - MSGR-5.7-IOS: an envelope from a blocked aci is decrypted (so the ratchet stays in step for a later unblock) but
///   never applied: only its guid is recorded (`markProcessed`), so the caller acks it and no message row exists. A
///   transient store failure still throws and is never acked.
/// - An actor; nothing here logs.
public actor EnvelopeProcessor {
    let store: MsgrSignalProtocolStore
    let messages: MessageStore
    let sender: MessageSender
    let clock: PreKeyClock
    let localAci: String
    let localDeviceId: Int
    private let context = NullContext()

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
        if try storage({ try messages.isProcessed(guid: envelope.guid) }) {
            return .duplicate
        }
        let source = try address(envelope.sourceAci.lowercased(), envelope.sourceDeviceId)
        let local = try address(localAci, localDeviceId)
        let blocked = try storage { try messages.isBlocked(aci: envelope.sourceAci) }
        let content = try decryptedContent(envelope, from: source, to: local)
        let receivedAt = Int64(clamping: clock.nowMilliseconds)
        if blocked {
            let recorded = try storage { try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt) }
            return recorded ? .droppedFromBlocked : .duplicate
        }
        let applied = try storage {
            try messages.apply(
                content,
                guid: envelope.guid,
                sourceAci: envelope.sourceAci,
                sourceDeviceId: envelope.sourceDeviceId,
                receivedAt: receivedAt
            )
        }
        switch applied {
        case .duplicate:
            return .duplicate
        case let .storedText(messageID, conversationID):
            guard case let .text(timestamp, _, _, _) = content else { return .applied(applied) }
            let receipt = try await deliveryReceipt(
                messageID: messageID,
                conversationID: conversationID,
                timestamp: timestamp,
                to: envelope.sourceAci
            )
            return .storedText(messageID: messageID, deliveryReceipt: receipt)
        case let .storedAttachment(messageID, conversationID):
            guard case let .attachment(timestamp, _, _, _) = content else { return .applied(applied) }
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

    /// The decrypted, decoded content of `envelope`, or an Undecryptable row's content when LibSignalClient refused it.
    private func decryptedContent(
        _ envelope: IncomingEnvelope,
        from source: ProtocolAddress,
        to local: ProtocolAddress
    ) throws(EnvelopeFailure) -> IncomingContent {
        do throws(EnvelopeFailure) {
            let plaintext = try decrypt(envelope, from: source, to: local)
            return Self.content(ContentDocument.decode(ContentPadding.unpad(plaintext)), envelope: envelope)
        } catch .decryptionFailed {
            // Poison-proof: the envelope is recorded (and so acked by the caller) as an Undecryptable row instead of
            // being redelivered forever. Nothing of the ciphertext is stored.
            return .undecryptable(timestamp: envelope.timestamp)
        }
    }

    private func decrypt(
        _ envelope: IncomingEnvelope,
        from source: ProtocolAddress,
        to local: ProtocolAddress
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
        case let .text(timestamp, body, quote, timer):
            .text(
                timestamp: timestamp,
                body: body,
                quote: quote.map { QuoteReference(timestamp: $0.timestamp, authorAci: $0.authorAci, text: $0.text) },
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
