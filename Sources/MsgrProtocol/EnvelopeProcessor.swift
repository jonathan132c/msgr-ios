import Foundation
import LibSignalClient
import MsgrAPI
import MsgrStorage

/// What processing one envelope did.
public enum EnvelopeOutcome: Equatable, Sendable {
    /// The envelope guid was already processed; nothing was decrypted or written.
    case duplicate
    /// A text was stored as `messageID`; `deliveryReceiptSent` is false when the delivery receipt could not be
    /// submitted (the message is still stored; the row stays unacknowledged).
    case storedText(messageID: String, deliveryReceiptSent: Bool)
    /// A receipt, typing indicator, unsupported document or undecryptable envelope was applied (see
    /// `IncomingApplyOutcome`).
    case applied(IncomingApplyOutcome)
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
/// - After a text commits, a delivery receipt goes back to the sender (never gated on a preference); a receipt that
///   fails is reported, not thrown, because the message itself is stored.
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
        let (applied, timestamp) = try applyAtomically(envelope)
        switch applied {
        case .duplicate:
            return .duplicate
        case let .storedText(messageID, _):
            guard let timestamp else { return .applied(applied) }
            let sent = await acknowledge(messageID: messageID, timestamp: timestamp, to: envelope.sourceAci)
            return .storedText(messageID: messageID, deliveryReceiptSent: sent)
        default:
            return .applied(applied)
        }
    }

    /// No await or network work inside this boundary: every protocol callback and message write uses its context.
    private func applyAtomically(
        _ envelope: IncomingEnvelope
    ) throws(EnvelopeFailure) -> (IncomingApplyOutcome, Int64?) {
        do {
            return try store.withTransaction { context in
                if try messages.isProcessed(guid: envelope.guid, context: context) {
                    return (.duplicate, nil)
                }
                let source = try address(envelope.sourceAci.lowercased(), envelope.sourceDeviceId)
                let local = try address(localAci, localDeviceId)
                let plaintext = try decrypt(envelope, from: source, to: local, context: context)
                let content = Self.content(ContentDocument.decode(ContentPadding.unpad(plaintext)), envelope: envelope)
                let applied = try messages.apply(
                    content,
                    guid: envelope.guid,
                    sourceAci: envelope.sourceAci,
                    sourceDeviceId: envelope.sourceDeviceId,
                    receivedAt: Int64(clamping: clock.nowMilliseconds),
                    context: context
                )
                let timestamp: Int64? = if case let .text(value, _, _, _, _) = content {
                    value
                } else {
                    nil
                }
                return (applied, timestamp)
            }
        } catch EnvelopeFailure.decryptionFailed {
            // First roll back any callbacks the refused ciphertext ran, then record a poison placeholder alone.
            return try storage {
                try (messages.apply(
                    .undecryptable(timestamp: envelope.timestamp),
                    guid: envelope.guid,
                    sourceAci: envelope.sourceAci,
                    sourceDeviceId: envelope.sourceDeviceId,
                    receivedAt: Int64(clamping: clock.nowMilliseconds)
                ), nil)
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
        case let .timerUpdate(timestamp, seconds):
            .timerUpdate(timestamp: timestamp, expireTimerSeconds: seconds)
        case let .receipt(type, timestamps):
            .receipt(type, timestamps: timestamps)
        case let .typing(action, _):
            .typing(started: action == .started)
        case let .unsupported(timestamp):
            .unsupported(timestamp: timestamp ?? envelope.timestamp)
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
