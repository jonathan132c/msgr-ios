import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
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
    /// A story was stored (nil), or discarded guid-only. It never triggers a message receipt/download/notification.
    case story(StoryDiscardReason?)
}

/// Decrypts and applies incoming envelopes (MSGR-4.6-IOS). It takes an `IncomingEnvelope` however it was fetched;
/// `DeliveryCoordinator` (MSGR-4.7-IOS) feeds it from the websocket and the `GET /messages` pull path, one at a time.
///
/// Invariants:
/// - A guid already in `processed_envelopes` returns `.duplicate` BEFORE decrypting: a second decrypt of the same
///   ciphertext would fail on the advanced ratchet, and a replay must be a no-op, not an error.
/// - `prekey` envelopes go through `signalDecryptPreKey`, `ciphertext` through `signalDecrypt`, both over the
///   MSGR-4.3-IOS stores; `sync` (MSGR-7.3-IOS) only from this account's own aci (see `process`); `call`
///   (MSGR-8.3-IOS) and `typing` (MSGR-4.22-IOS) carry either ciphertext form, told apart by parsing — a `typing`
///   envelope applies ONLY a typing document (typing, message-request and block rules unchanged); any other document
///   in it is recorded guid-only (MSGR-11.87-IOS), and one LibSignalClient refuses is only recorded (no Undecryptable
///   row); any other type is `.unsupportedEnvelopeType`. The plaintext is unpadded and parsed as a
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
    let stories: StoryStore
    let onStoryDiscard: @Sendable (StoryDiscardReason) -> Void
    /// Where decrypted call signaling goes after its envelope committed (MSGR-8.3-IOS: the shell's `CallCoordinator`).
    var callHandler: (any CallEnvelopeHandling)?
    /// Where an own device's linked-state request goes after its envelope committed (MSGR-7.4-IOS).
    var snapshotHandler: (any SnapshotRequestHandling)?
    /// Where the primary's linked-state chunks go on a linked device (MSGR-32.13-IOS); nil on the phone.
    var snapshotChunkHandler: (any SnapshotChunkHandling)?
    /// Where a recorded `groupDisband` goes after its envelope committed (MSGR-33.15-IOS: the shell's `GroupWiper`).
    /// Nil (the Notification Service Extension): the pending row alone stays, and the app confirms it on next connect.
    var disbandHandler: (any GroupDisbandHandling)?
    /// The chat list's typing map (MSGR-22.4-IOS: the shell's ONE `TypingState`), updated after each typing envelope
    /// and each landed message committed. Nil where nothing reads it (the Notification Service Extension).
    let typing: TypingState?

    /// `localAci` / `localDeviceId` are this device's credential identifiers (the address envelopes are encrypted to).
    public init(
        store: MsgrSignalProtocolStore,
        messages: MessageStore,
        sender: MessageSender,
        localAci: String,
        localDeviceId: Int,
        clock: PreKeyClock = .system,
        callHandler: (any CallEnvelopeHandling)? = nil,
        snapshotHandler: (any SnapshotRequestHandling)? = nil,
        typing: TypingState? = nil,
        stories: StoryStore? = nil,
        disbandHandler: (any GroupDisbandHandling)? = nil,
        snapshotChunkHandler: (any SnapshotChunkHandling)? = nil,
        onStoryDiscard: @escaping @Sendable (StoryDiscardReason) -> Void = { _ in }
    ) {
        self.snapshotChunkHandler = snapshotChunkHandler
        self.disbandHandler = disbandHandler
        self.store = store
        self.messages = messages
        self.sender = sender
        self.localAci = localAci.lowercased()
        self.localDeviceId = localDeviceId
        self.clock = clock
        self.callHandler = callHandler
        self.snapshotHandler = snapshotHandler
        self.typing = typing
        self.stories = stories ?? messages.storyStore
        self.onStoryDiscard = onStoryDiscard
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
    ///
    /// `committed` (MSGR-4.21-IOS) runs once the envelope's one transaction committed (or found it a duplicate) and
    /// BEFORE any network or hand-off work after it — the delivery receipt, a call step — so a caller holding a
    /// cross-process lock for the decrypt and commit can release it there. It does not run when the transaction threw.
    public func process(
        _ envelope: IncomingEnvelope,
        committed: @Sendable () -> Void = {}
    ) async throws(EnvelopeFailure) -> EnvelopeOutcome {
        if envelope.type == Self.syncType, !isOwnAccount(envelope) {
            throw .unsupportedEnvelopeType
        }
        let atomic = try applyAtomically(envelope)
        committed()
        switch atomic {
        case let .story(reason):
            // Content-free diagnostics run only after the guid-only or stored story committed.
            if let reason {
                onStoryDiscard(reason)
            }
            return .story(reason)
        case .droppedFromBlocked:
            return .droppedFromBlocked
        case let .handOff(handOff):
            // Committed (only the guid): the handler acts on it now, and the caller acks once this returns.
            await deliver(handOff, from: envelope)
            return .applied(handOff.outcome)
        case let .applied(outcome, contentTimestamp, typingUpdate):
            // MSGR-22.4-IOS: the chat list's typing map moves only once the envelope committed.
            await moveTyping(typingUpdate, after: outcome, from: envelope)
            return try await finish(outcome, timestamp: contentTimestamp, envelope: envelope)
        }
    }

    /// What `applyAtomically` committed: an applied envelope with its text / attachment content timestamp (nil for
    /// every other content), or a blocked sender's envelope recorded without being applied (MSGR-5.7-IOS).
    /// MSGR-22.4-IOS: `typing` is a typing indicator's change to the chat list's map, applied after commit.
    private enum AtomicApply {
        case applied(IncomingApplyOutcome, timestamp: Int64?, typing: TypingUpdate? = nil)
        case droppedFromBlocked
        /// A call step (MSGR-8.3-IOS) or linked-state request (MSGR-7.4-IOS): guid only, handed off after commit.
        case handOff(HandOff)
        case story(StoryDiscardReason?)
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
                let decrypted = try decryptedContent(envelope, receivedAt: receivedAt, context: context)
                return try commit(decrypted, envelope, receivedAt: receivedAt, context: context)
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
    /// blocked sender (MSGR-5.7-IOS), an own-aci group item (no sender key reaches the own aci), a `sync`
    /// (MSGR-7.3-IOS: no conversation to hold a row), a `call` (MSGR-8.3-IOS: never a message row) or a `typing`
    /// (MSGR-4.22-IOS: an ephemeral signal never earns an Undecryptable row) — the caller acks it, so nothing rings and
    /// it is never retried.
    private func recordRefused(_ envelope: IncomingEnvelope) throws(EnvelopeFailure) -> AtomicApply {
        try storage {
            let receivedAt = Int64(clamping: clock.nowMilliseconds)
            if envelope.type == Self.storyType {
                let recorded = try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt)
                return recorded ? .story(.decryptionRefused) : .applied(.duplicate, timestamp: nil)
            }
            // A group item from this account's own aci: another own device's group send addresses this device too
            // (the relay's rule), but it never hands its sender key to its own aci, so this device cannot read it.
            let ownGroupItem = envelope.groupId != nil && isOwnAccount(envelope)
            if ownGroupItem || [Self.syncType, CallEnvelope.type, TypingEnvelope.type].contains(envelope.type) {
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
    enum Decrypted {
        case story(StoryDiscardReason?)
        /// Apply this content.
        case content(IncomingContent)
        /// A blocked sender's envelope; its guid alone was recorded (MSGR-5.7-IOS).
        case blocked
        /// A `sync` without a `sentSync` text (MSGR-7.3-IOS), a non-call `call` (MSGR-8.3-IOS) or a non-typing `typing`
        /// (MSGR-11.87-IOS); guid alone recorded.
        case recordedOnly
        /// A call step (MSGR-8.3-IOS), own linked-state request (MSGR-7.4-IOS) or a group disband to confirm
        /// (MSGR-33.15-IOS); guid alone recorded (plus the pending disband), no message row.
        case handOff(HandOff)
        /// MSGR-33.15-IOS: an envelope of (or naming) a wiped group, or a `groupDisband` that is not from an active
        /// member of a held group; guid alone recorded, nothing recreated.
        case wipedGroup
        /// MSGR-33.10-IOS: a `screenshotPolicy` (a peer's, or an own device's `sentSync` of one) applied in the
        /// decrypting transaction; no row, announce-free (EnvelopeProcessor+ScreenshotPolicy.swift).
        case screenshotPolicy
        /// MSGR-33.16-IOS: a peer device's `screenshotLock` applied in the decrypting transaction; no row,
        /// announce-free (EnvelopeProcessor+ScreenshotLock.swift).
        case screenshotLock
        /// A typing document (MSGR-22.4-IOS): `content` to apply (a 1:1 signal's conversation typing row; nil for a
        /// group signal, whose guid alone is recorded) and the chat list's map `update` (nil: no conversation).
        case typing(TypingUpdate?, content: IncomingContent?)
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
        // MSGR-33.15-IOS: a wiped group's envelope is recorded and acked BEFORE decrypting — its sender keys are gone,
        // so decrypting would only turn it into an Undecryptable row (and a group text would recreate the group).
        if let groupID = envelope.groupId, try messages.isGroupWiped(groupID, context: context) {
            try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
            return .wipedGroup
        }
        // MSGR-23.15-IOS: a group story (`story`, groupId-tagged) is a sender-key batch item like a group text.
        let plaintext = if envelope.groupId != nil {
            try decryptGroup(envelope, from: source, context: context)
        } else {
            try decrypt(envelope, from: source, to: local, context: context)
        }
        let document = ContentDocument.decode(ContentPadding.unpad(plaintext))
        if let settled = try settledBeforeRouting(
            document, envelope: envelope, receivedAt: receivedAt, context: context
        ) {
            return settled
        }
        if let groupID = envelope.groupId {
            return try groupDecrypted(document, groupID: groupID, envelope, context: context)
        }
        // MSGR-11.87-IOS: a `typing` envelope (the relay's no-wake tag) applies only a typing document; anything else
        // it carries is recorded guid-only, ahead of the call hand-off, so it can never land as a silent message.
        if envelope.type == TypingEnvelope.type {
            guard case .typing = document else {
                try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
                return .recordedOnly
            }
        }
        if case let .call(call) = document {
            try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
            return .handOff(.call(call))
        }
        if envelope.type == CallEnvelope.type {
            try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
            return .recordedOnly
        }
        if envelope.type == Self.syncType {
            return try syncContent(document, envelope: envelope, receivedAt: receivedAt, context: context)
        }
        if case let .typing(action, _, documentGroup) = document {
            return try directTyping(action, documentGroup: documentGroup, envelope, context)
        }
        return try .content(
            receiveSenderKey(document, from: source, context: context)
                ?? Self.content(document, envelope: envelope, localAci: localAci)
        )
    }

    private func address(_ name: String, _ deviceId: Int) throws(EnvelopeFailure) -> ProtocolAddress {
        guard let id = UInt32(exactly: deviceId), let address = try? ProtocolAddress(name: name, deviceId: id) else {
            throw .invalidEnvelope
        }
        return address
    }

    func storage<T>(_ body: () throws -> T) throws(EnvelopeFailure) -> T {
        do {
            return try body()
        } catch {
            throw .storage
        }
    }
}

/// Kept outside the actor body for its type_body_length (MSGR-22.4-IOS split it out of `applyAtomically`).
extension EnvelopeProcessor {
    /// `applyAtomically`'s writes for one decrypted envelope, inside its transaction (`context`).
    private func commit(
        _ decrypted: Decrypted,
        _ envelope: IncomingEnvelope,
        receivedAt: Int64,
        context: StoreContext
    ) throws -> AtomicApply {
        let content: IncomingContent
        switch decrypted {
        case let .story(reason):
            return .story(reason)
        case .blocked:
            return .droppedFromBlocked
        case .recordedOnly:
            return .applied(.ignored, timestamp: nil)
        case let .handOff(handOff):
            return .handOff(handOff)
        case .wipedGroup:
            return .applied(.droppedForWipedGroup, timestamp: nil)
        case .screenshotPolicy, .screenshotLock:
            return .applied(decrypted.screenshotOutcome, timestamp: nil)
        case let .typing(update, typingContent):
            let outcome = try applyTypingContent(
                typingContent,
                envelope: envelope,
                receivedAt: receivedAt,
                context: context
            )
            return .applied(outcome, timestamp: nil, typing: update)
        case let .content(value):
            content = value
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
        case let .text(value, _, _, _, _, _, _, _), let .attachment(value, _, _, _): value
        default: nil
        }
        return .applied(applied, timestamp: timestamp)
    }
}
