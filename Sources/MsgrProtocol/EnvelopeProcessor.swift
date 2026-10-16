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
    /// An attachment message was stored as `messageID` with its files pending download (MSGR-5.5-IOS); acknowledged
    /// like a text. Nothing was downloaded: `AttachmentDownloader` fetches the files after the envelope is acked.
    case storedAttachment(messageID: String, deliveryReceiptSent: Bool)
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
///   preference); a receipt that fails is reported, not thrown, because the message itself is stored.
/// - An attachment document's transport keys and digests are written in the same transaction as the guid (rows
///   `pending`); no download runs here or before the caller's ack (MSGR-5.5-IOS).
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
        let content: IncomingContent
        do throws(EnvelopeFailure) {
            if let groupID = envelope.groupId {
                // MSGR-6.3-IOS: a group fan-out carries one sender-key message, decrypted with the sender's sender key.
                let plaintext = try decryptGroup(envelope, from: source)
                content = Self.groupContent(
                    ContentDocument.decode(ContentPadding.unpad(plaintext)),
                    groupID: groupID,
                    envelope: envelope
                )
            } else {
                let plaintext = try decrypt(envelope, from: source, to: local)
                let document = ContentDocument.decode(ContentPadding.unpad(plaintext))
                content = try receiveSenderKey(document, from: source) ?? Self.content(document, envelope: envelope)
            }
        } catch .decryptionFailed {
            // Poison-proof: the envelope is recorded (and so acked by the caller) as an Undecryptable row instead of
            // being redelivered forever. Nothing of the ciphertext is stored.
            content = .undecryptable(timestamp: envelope.timestamp)
        }
        let applied = try storage {
            try messages.apply(
                content,
                guid: envelope.guid,
                sourceAci: envelope.sourceAci,
                sourceDeviceId: envelope.sourceDeviceId,
                receivedAt: Int64(clamping: clock.nowMilliseconds)
            )
        }
        switch applied {
        case .duplicate:
            return .duplicate
        case let .storedText(messageID, _):
            // A group text is acknowledged by the group fan-out itself; no 1:1 delivery receipt goes back.
            if case .groupText = content {
                return .storedText(messageID: messageID, deliveryReceiptSent: false)
            }
            guard case let .text(timestamp, _, _, _) = content else { return .applied(applied) }
            let sent = await acknowledge(messageID: messageID, timestamp: timestamp, to: envelope.sourceAci)
            return .storedText(messageID: messageID, deliveryReceiptSent: sent)
        case let .storedAttachment(messageID, _):
            guard case let .attachment(timestamp, _, _, _) = content else { return .applied(applied) }
            let sent = await acknowledge(messageID: messageID, timestamp: timestamp, to: envelope.sourceAci)
            return .storedAttachment(messageID: messageID, deliveryReceiptSent: sent)
        default:
            return .applied(applied)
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
                attachments: attachments.map { file in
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
                },
                expireTimerSeconds: timer
            )
        case let .timerUpdate(timestamp, seconds):
            .timerUpdate(timestamp: timestamp, expireTimerSeconds: seconds)
        case let .receipt(type, timestamps):
            .receipt(type, timestamps: timestamps)
        case let .typing(action, _):
            .typing(started: action == .started)
        case let .groupKey(groupID, key, revision):
            .groupKey(groupID: groupID, key: key, revision: revision)
        case .senderKeyDistribution:
            // Only reached when `receiveSenderKey` refused it; kept as Unsupported, never dropped.
            .unsupported(timestamp: envelope.timestamp)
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
        from source: ProtocolAddress
    ) throws(EnvelopeFailure) -> Data {
        guard envelope.type == "ciphertext" else { throw .unsupportedEnvelopeType }
        guard let tagged = envelope.groupId.flatMap(UUID.init(uuidString:)),
              let message = try? SenderKeyMessage(bytes: envelope.content),
              message.distributionId == tagged
        else { throw .decryptionFailed }
        do {
            return try groupDecrypt(envelope.content, from: source, store: store, context: NullContext())
        } catch is SignalError {
            throw .decryptionFailed
        } catch {
            throw .storage
        }
    }

    /// Processes a 1:1 `senderKeyDistribution` document into the sender-key store (LibSignalClient, outside any
    /// transaction) and returns what to record; nil for any other document. A message that does not parse or names a
    /// different distribution id than its group returns nil, so it is stored as Unsupported.
    private func receiveSenderKey(
        _ document: ContentDocument,
        from source: ProtocolAddress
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
            try processSenderKeyDistributionMessage(message, from: source, store: store, context: NullContext())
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
        case let .text(timestamp, body, quote, timer):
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
