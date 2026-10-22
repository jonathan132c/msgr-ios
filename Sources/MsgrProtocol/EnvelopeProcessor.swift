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
///   MSGR-4.3-IOS stores; `sync` (MSGR-7.3-IOS) only from this account's own aci (see `process`); any other type is
///   `.unsupportedEnvelopeType`. The plaintext is unpadded and parsed as a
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
    /// Where decrypted call signaling goes after its envelope committed (MSGR-8.3-IOS: the shell's `CallCoordinator`).
    var callHandler: (any CallEnvelopeHandling)?

    /// `localAci` / `localDeviceId` are this device's credential identifiers (the address envelopes are encrypted to).
    public init(
        store: MsgrSignalProtocolStore,
        messages: MessageStore,
        sender: MessageSender,
        localAci: String,
        localDeviceId: Int,
        clock: PreKeyClock = .system,
        callHandler: (any CallEnvelopeHandling)? = nil
    ) {
        self.store = store
        self.messages = messages
        self.sender = sender
        self.localAci = localAci.lowercased()
        self.localDeviceId = localDeviceId
        self.clock = clock
        self.callHandler = callHandler
    }

    /// The own-device sync envelope type (MSGR-7.3-IOS).
    static let syncType = "sync"

    /// Decrypts `envelope`, applies its content in one transaction, and acknowledges a text with a delivery receipt.
    ///
    /// Own-device sync (MSGR-7.3-IOS): a `sync` envelope is accepted ONLY from this account's own aci — from anyone
    /// else it is `.unsupportedEnvelopeType` before any decryption (poison, as before). Its ciphertext is a
    /// PreKeySignalMessage or a SignalMessage (the type field says `sync`, not which), so it is read as the former when
    /// it parses as one. The aci is only the relay's claim, so the sender's identity key must also equal this
    /// device's (every real linked device holds it): a PreKeySignalMessage's key is checked before decrypting, a
    /// SignalMessage's session identity after it; a mismatch is a sync that does not decrypt. Its content must be a
    /// `sentSync` wrapping a text, which is stored as an OUTGOING row; any
    /// other content, or a sync that does not decrypt, is only recorded as processed (`.applied(.ignored)`). A
    /// `sentSync` in any other envelope type (so from any other aci) is never applied as ours: it becomes an
    /// Unsupported row like any unknown kind.
    public func process(_ envelope: IncomingEnvelope) async throws(EnvelopeFailure) -> EnvelopeOutcome {
        if envelope.type == Self.syncType, !isOwnAccount(envelope) {
            throw .unsupportedEnvelopeType
        }
        let applied: IncomingApplyOutcome
        let timestamp: Int64?
        switch try applyAtomically(envelope) {
        case .droppedFromBlocked:
            return .droppedFromBlocked
        case let .call(content):
            // Committed (only the guid): the coordinator acts on it now, and the caller acks once this returns.
            await callHandler?.receive(IncomingCallSignal(envelope: envelope, content: content))
            return .applied(.ignored)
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
        /// A call-signaling step (MSGR-8.3-IOS): only its guid was recorded; it goes to `callHandler` after commit.
        case call(CallContent)
    }

    /// No await or network work inside this boundary: every protocol callback and message write uses its context.
    /// An envelope from a blocked aci is decrypted (the ratchet stays in step) and only its guid is recorded.
    private func applyAtomically(_ envelope: IncomingEnvelope) throws(EnvelopeFailure) -> AtomicApply {
        do {
            return try store.withTransaction { context in
                if try messages.isProcessed(guid: envelope.guid, context: context) {
                    return .applied(.duplicate, timestamp: nil)
                }
                let receivedAt = Int64(clamping: clock.nowMilliseconds)
                let content: IncomingContent
                switch try decryptedContent(envelope, receivedAt: receivedAt, context: context) {
                case .blocked:
                    return .droppedFromBlocked
                case .recordedOnly:
                    return .applied(.ignored, timestamp: nil)
                case let .call(call):
                    return .call(call)
                case let .content(decrypted):
                    content = decrypted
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
                case let .text(value, _, _, _, _, _), let .attachment(value, _, _, _): value
                default: nil
                }
                return .applied(applied, timestamp: timestamp)
            }
        } catch EnvelopeFailure.decryptionFailed {
            return try recordRefused(envelope)
        } catch let failure as EnvelopeFailure {
            throw failure
        } catch {
            throw .storage
        }
    }

    /// After LibSignalClient refused `envelope` (callbacks rolled back): a poison placeholder, or only the guid for a
    /// blocked sender (MSGR-5.7-IOS), a `sync` (MSGR-7.3-IOS: no conversation to hold a row) or a `call`
    /// (MSGR-8.3-IOS: never a message row) — the caller acks it, so nothing rings and it is never retried.
    private func recordRefused(_ envelope: IncomingEnvelope) throws(EnvelopeFailure) -> AtomicApply {
        try storage {
            let receivedAt = Int64(clamping: clock.nowMilliseconds)
            if envelope.type == Self.syncType || envelope.type == CallEnvelope.type {
                let recorded = try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt)
                return .applied(recorded ? .ignored : .duplicate, timestamp: nil)
            }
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
    }

    /// What `decryptedContent` found in one decrypted envelope.
    private enum Decrypted {
        /// Apply this content.
        case content(IncomingContent)
        /// A blocked sender's envelope; its guid alone was recorded (MSGR-5.7-IOS).
        case blocked
        /// A `sync` without a `sentSync` text (MSGR-7.3-IOS) or a non-call `call` (MSGR-8.3-IOS); guid alone recorded.
        case recordedOnly
        /// A 1:1 call-signaling step (MSGR-8.3-IOS); its guid alone was recorded, no message row is written.
        case call(CallContent)
    }

    /// Whether `envelope` came from this account's own aci (any of its devices).
    private func isOwnAccount(_ envelope: IncomingEnvelope) -> Bool {
        envelope.sourceAci.lowercased() == localAci
    }

    /// Decrypts `envelope` inside its transaction (`context`) and returns what to store. A blocked sender's guid alone
    /// is recorded there (the ratchet still advanced, nothing is applied); so is an own `sync` with nothing to apply.
    private func decryptedContent(
        _ envelope: IncomingEnvelope,
        receivedAt: Int64,
        context: StoreContext
    ) throws -> Decrypted {
        let source = try address(envelope.sourceAci.lowercased(), envelope.sourceDeviceId)
        let local = try address(localAci, localDeviceId)
        let plaintext = if envelope.groupId != nil {
            try decryptGroup(envelope, from: source, context: context)
        } else {
            try decrypt(envelope, from: source, to: local, context: context)
        }
        if try messages.isBlocked(aci: envelope.sourceAci, context: context) {
            try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
            return .blocked
        }
        let document = ContentDocument.decode(ContentPadding.unpad(plaintext))
        if let groupID = envelope.groupId {
            return .content(Self.groupContent(document, groupID: groupID, envelope: envelope))
        }
        if case let .call(call) = document {
            try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
            return .call(call)
        }
        if envelope.type == CallEnvelope.type {
            try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
            return .recordedOnly
        }
        if envelope.type == Self.syncType {
            // `process` already refused a `sync` from any other aci, before decrypting.
            guard let synced = Self.sentSyncContent(document) else {
                try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
                return .recordedOnly
            }
            return .content(synced)
        }
        return try .content(
            receiveSenderKey(document, from: source, context: context)
                ?? Self.content(document, envelope: envelope)
        )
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

// MARK: - Decryption

extension EnvelopeProcessor {
    private func decrypt(
        _ envelope: IncomingEnvelope,
        from source: ProtocolAddress,
        to local: ProtocolAddress,
        context: StoreContext
    ) throws(EnvelopeFailure) -> Data {
        do {
            var type = envelope.type
            // Only an own-device sync is bound to this device's identity key; nil for any other type.
            var ownIdentity: Data?
            if type == Self.syncType {
                let sync = try syncCiphertext(envelope, context: context)
                type = sync.type
                ownIdentity = sync.ownIdentity
            } else if type == CallEnvelope.type {
                // MSGR-8.3-IOS: like `sync`, the type does not say which ciphertext it carries.
                type = (try? PreKeySignalMessage(bytes: envelope.content)) == nil ? "ciphertext" : "prekey"
            }
            let plaintext: Data
            switch type {
            case "prekey":
                plaintext = try signalDecryptPreKey(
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
                plaintext = try signalDecrypt(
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
            // A SignalMessage carries no identity key: the session's stored one must be this device's too. Throwing
            // here, inside the envelope's transaction, rolls the ratchet advance back.
            if let ownIdentity, try store.identity(for: source, context: context)?.serialize() != ownIdentity {
                throw EnvelopeFailure.decryptionFailed
            }
            return plaintext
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
}
