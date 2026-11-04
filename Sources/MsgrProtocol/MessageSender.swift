import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
import MsgrStorage

/// Encrypts and submits content documents to one peer's devices (MSGR-4.6-IOS): texts, delivery / read receipts and
/// typing indicators.
///
/// Invariants:
/// - Every byte that leaves is LibSignalClient ciphertext: the canonical document (`ContentDocument.encoded()`),
///   padded to the next 160-byte multiple (`ContentPadding`), encrypted per device with `signalEncrypt`.
/// - A device without a usable session gets one from `GET /keys/{aci}/*` (or `/{id}` after a 409 / 410) through
///   `processPreKeyBundle`, which verifies the bundle's signatures and refuses a changed, unverified identity
///   (`.untrustedIdentity`, never auto-trusted). A changed key first learned from a fetched bundle is RECORDED
///   (`saveIdentity`: `changedUnverified` plus the safety-number change notice, MSGR-2.7-IOS) before the refusal is
///   thrown, so the user sees the change and can accept it — it is never trusted by being recorded.
/// - `CiphertextMessage.messageType` maps `.preKey` to envelope type `prekey` and `.whisper` to `ciphertext`; anything
///   else is `.encryptionFailed`. `destinationRegistrationId` comes from the session record. Two sends replace that
///   type on every item, keeping the ciphertext bytes: call signaling (`call`, MSGR-8.3-IOS) and typing indicators
///   (`typing`, MSGR-4.22-IOS — the tag the relay keys its no-wake decision on); texts and receipts never do.
/// - 409 (`missingDevices` / `extraDevices`) and 410 (`staleDevices`) earn exactly ONE retry: extra and stale sessions
///   are archived, the missing and stale devices' bundles fetched one by one, and the document re-encrypted for the
///   new device set; a second refusal is `.deviceListRejected`.
/// - A text's row is inserted (pending) before it is submitted and marked `sent` only after a 2xx; its timestamp is
///   both the content and the batch timestamp, strictly increasing per sender, so receipts name exactly it.
/// - Read receipts and typing indicators are gated on `preferences()` (MSGR-4.8-IOS; on by default); delivery receipts
///   never are. MSGR-5.7-IOS: nothing about a pending message request or a blocked peer leaves — no receipt, typing
///   indicator, reaction, edit or pin (`MessageSender+Interactions`); Accept sends the held delivery receipts.
/// - Every outgoing TEXT carries this account's profile key (`localProfileKey()`, MSGR-2.9-IOS) so a peer — including
///   one in a conversation that predates profiles — can fetch and decrypt the profile; receipts and typing indicators
///   never carry it (a delivery receipt goes to anyone who messages this account). No key, no field.
/// - Each synchronous encrypt or bundle operation owns one database transaction across every store callback,
///   serializing session updates with other senders and receivers. Network awaits hold no transaction. Nothing logs.
public actor MessageSender {
    let store: MsgrSignalProtocolStore
    let messages: MessageStore
    let client: MsgrClient
    let clock: PreKeyClock
    let preferences: @Sendable () -> PrivacyPreferences
    let localProfileKey: @Sendable () -> Data?
    /// Where attachment ciphertext is PUT (MSGR-5.5-IOS): the background session on iOS, any session in tests.
    let transport: any AttachmentObjectTransport
    /// Where a sent attachment's local copy is kept, re-sealed under its own key (and its outbox ciphertext waits).
    let attachmentStore: EncryptedAttachmentStore
    private var lastTimestamp: Int64 = 0
    /// This account's OTHER device ids from the last `GET /devices` (MSGR-7.3-IOS own-device fan-out), and when that
    /// list was read (nil: never read successfully). See `MessageSender+Sync`.
    var ownOtherDevices: [Int] = []
    var ownDevicesCheckedAt: Date?
    /// The last failed read and the read in flight (MSGR-11.37-IOS; `MessageSender+Sync`'s `OwnDevicesReadState`).
    var ownDevicesRead = OwnDevicesReadState()

    /// `client` must carry this device's credential: its aci and device id are the local protocol address, and
    /// `/keys` and `/messages` are device-auth routes. `transport` and `attachmentStore` serve `sendAttachment`.
    public init(
        store: MsgrSignalProtocolStore,
        messages: MessageStore,
        client: MsgrClient,
        clock: PreKeyClock = .system,
        preferences: @escaping @Sendable () -> PrivacyPreferences = { .defaults },
        localProfileKey: @escaping @Sendable () -> Data? = { nil },
        transport: any AttachmentObjectTransport = URLSessionAttachmentTransport(),
        attachmentStore: EncryptedAttachmentStore = EncryptedAttachmentStore()
    ) {
        self.store = store
        self.messages = messages
        self.client = client
        self.clock = clock
        self.preferences = preferences
        self.localProfileKey = localProfileKey
        self.transport = transport
        self.attachmentStore = attachmentStore
    }

    // MARK: - Public API

    /// Stores `body` as a pending outgoing message in `conversationID`, quoting `quoteMessageID` when given, submits it
    /// to every device of the peer and marks it `sent`. Returns the message id. On a failure the row stays pending.
    /// With a disappearing-message timer on the conversation (MSGR-5.3-IOS) the document carries it as
    /// `expireTimerSeconds`, so the peer counts down with the sender's timer, and the row expires `timer` after send.
    /// MSGR-5.13-IOS: `linkPreview` (the sender's own Generate preview result) goes into the document's `linkPreview`
    /// and is stored with the row — only when its url is one of the body's links, else the text is sent alone; its
    /// thumbnail goes through the attachment pipeline, and a thumbnail that cannot be sent leaves a card without one.
    /// MSGR-4.23-IOS: Note to Self has no peer; its text is stored `sent` locally, never submitted (`+NoteToSelf`).
    @discardableResult
    public func sendText(
        conversationID: String,
        body: String,
        quoteMessageID: String? = nil,
        linkPreview: OutgoingLinkPreview? = nil
    ) async throws(MessageSendFailure) -> String {
        if try storage({ try messages.isNoteToSelf(conversationID: conversationID) }) {
            return try await sendNoteToSelf(conversationID, body, quoteMessageID, linkPreview)
        }
        let local = try localAddress()
        let recipient = try storage { try messages.recipientAci(conversationID: conversationID) }
        var quote: QuoteReference?
        if let quoteMessageID {
            let reference = try storage { try messages.quoteReference(messageID: quoteMessageID) }
            quote = QuoteReference(
                timestamp: reference.timestamp,
                authorAci: reference.authorAci ?? local.name,
                text: reference.text
            )
        }
        // Reserve this text’s position before an upload can let another send enter the actor.
        let timestamp = nextTimestamp()
        let card = await preparedLinkPreview(linkPreview, body: body)
        // One timer read, in the inserting transaction: the document carries exactly the timer the row stored.
        let inserted = try insertOutgoingText(
            conversationID: conversationID,
            body: body,
            quote: quote,
            timestamp: timestamp,
            card: card
        )
        let document = ContentDocument.text(
            timestamp: timestamp,
            body: body,
            quote: quote.map {
                ContentDocument.Quote(
                    timestamp: $0.timestamp,
                    authorAci: $0.authorAci ?? local.name,
                    text: $0.text ?? ""
                )
            },
            profileKey: localProfileKey(),
            expireTimerSeconds: inserted.timerSeconds,
            linkPreview: card?.document
        )
        try await submit(document, timestamp: timestamp, to: recipient)
        try storage { try messages.markSent(messageID: inserted.id) }
        // MSGR-7.3-IOS: the account's other devices get their copy; the peer already has the message, so a failed
        // sync never fails the send.
        await syncSent(document, to: recipient, timestamp: timestamp)
        return inserted.id
    }

    /// Sends a receipt for the peer's messages with `timestamps` to `aci`. Returns false without sending anything when
    /// `timestamps` is empty or it is a read receipt and Read receipts is off; delivery receipts are always sent.
    @discardableResult
    public func sendReceipt(
        _ type: ReceiptType,
        timestamps: [Int64],
        to aci: String
    ) async throws(MessageSendFailure) -> Bool {
        guard !timestamps.isEmpty else { return false }
        if type == .read, !preferences().readReceipts {
            return false
        }
        let timestamp = nextTimestamp()
        try await submit(.receipt(type, timestamps: timestamps), timestamp: timestamp, to: aci)
        return true
    }

    /// Sends a typing indicator to `aci`. Returns false without sending anything when Typing indicators is off.
    /// MSGR-4.22-IOS: every item of the batch (and of its one 409 / 410 retry) carries envelope type `typing`
    /// (`TypingEnvelope.type`), never `prekey` / `ciphertext`, so the relay's push decision can tell it from a message
    /// and wakes no one with an alert while the sender is only typing.
    @discardableResult
    public func sendTyping(_ action: TypingAction, to aci: String) async throws(MessageSendFailure) -> Bool {
        guard preferences().typingIndicators else { return false }
        let timestamp = nextTimestamp()
        try await submit(
            encoded: ContentDocument.typing(action, timestamp: timestamp).encoded(),
            timestamp: timestamp,
            to: aci,
            envelopeType: TypingEnvelope.type
        )
        return true
    }

    /// Reset secure session (MSGR-4.7-IOS, offered on an Undecryptable row): archives every stored session with the
    /// peer of `conversationID`, so the next send fetches fresh bundles and starts new sessions. Runs on this actor, so
    /// it never interleaves with an encrypt-and-submit round.
    public func resetSecureSession(conversationID: String) throws(MessageSendFailure) {
        let recipient = try storage { try messages.recipientAci(conversationID: conversationID) }
        try storage { try store.archiveSessions(forName: recipient) }
    }

    // MARK: - Submission

    /// Encrypts `document` for every device of `aci` and submits one `PUT /messages/{aci}` batch, with the single
    /// 409 / 410 retry.
    func submit(_ document: ContentDocument, timestamp: Int64, to aci: String) async throws(MessageSendFailure) {
        try await submit(encoded: document.encoded(), timestamp: timestamp, to: aci)
    }

    /// `submit` for already-encoded document bytes (internal: tests send documents this build would never write).
    /// `envelopeType` (MSGR-8.3-IOS: `call`) replaces the per-device `prekey` / `ciphertext` type; nil keeps it.
    func submit(
        encoded: Data,
        timestamp: Int64,
        to aci: String,
        envelopeType: String? = nil
    ) async throws(MessageSendFailure) {
        let local = try localAddress()
        let recipient = aci.lowercased()
        let plaintext = ContentPadding.pad(encoded)
        var devices = try activeDevices(recipient)
        if devices.isEmpty {
            try await establishSessions(recipient, deviceId: nil, local: local)
            devices = try activeDevices(recipient)
        }
        guard !devices.isEmpty else { throw .noDevices }

        var retried = false
        while true {
            let encrypted = try encrypt(plaintext, to: recipient, devices: devices, timestamp: timestamp, local: local)
            let batch = envelopeType.map { encrypted.retyped($0) } ?? encrypted
            guard let error = await rejection(of: batch, to: recipient) else { return }
            guard !retried else { throw Self.finalFailure(error) }
            retried = true
            try await correctDeviceList(after: error, recipient: recipient, local: local)
            devices = try activeDevices(recipient)
            guard !devices.isEmpty else { throw .noDevices }
        }
    }
}

// MARK: - Encryption and sessions

extension MessageSender {
    /// The batch for `devices`: one ciphertext per device, in device order, all carrying `timestamp`.
    func encrypt(
        _ plaintext: Data,
        to recipient: String,
        devices: [UInt32],
        timestamp: Int64,
        local: ProtocolAddress
    ) throws(MessageSendFailure) -> OutgoingMessageBatch {
        let now = clock.now()
        let messages = try devices.map { deviceId throws(MessageSendFailure) in
            let address = try address(recipient, deviceId)
            let ciphertext: CiphertextMessage
            let registrationId: UInt32
            do {
                (ciphertext, registrationId) = try store.withTransaction { context in
                    let encrypted = try signalEncrypt(
                        message: plaintext,
                        for: address,
                        localAddress: local,
                        sessionStore: store,
                        identityStore: store,
                        now: now,
                        context: context
                    )
                    guard let session = try store.loadSession(for: address, context: context) else {
                        throw MessageSendFailure.encryptionFailed
                    }
                    return try (encrypted, session.remoteRegistrationId())
                }
            } catch let failure as MessageSendFailure {
                throw failure
            } catch SignalError.untrustedIdentity {
                throw .untrustedIdentity
            } catch {
                throw .encryptionFailed
            }
            let type: String
            switch ciphertext.messageType {
            case .preKey:
                type = "prekey"
            case .whisper:
                type = "ciphertext"
            default:
                throw .encryptionFailed
            }
            return OutgoingMessageBatch.Message(
                destinationDeviceId: Int(deviceId),
                destinationRegistrationId: Int(registrationId),
                type: type,
                content: ciphertext.serialize()
            )
        }
        return OutgoingMessageBatch(timestamp: timestamp, messages: messages)
    }

    /// Fetches `GET /keys/{aci}/{deviceId}` (every device when nil) and starts a session from each served bundle.
    /// For this account's OWN aci (MSGR-7.3-IOS) a bundle is installed only under this device's identity key: every
    /// real linked device holds it (provisioning sends it), so any other key is a relay-made ghost device and is
    /// refused (`.invalidBundle`) before any session or identity row is written. An unreadable local key is `.storage`.
    func establishSessions(
        _ recipient: String,
        deviceId: Int?,
        local: ProtocolAddress
    ) async throws(MessageSendFailure) {
        let served: MsgrAPI.PreKeyBundle
        do throws(MsgrAPIError) {
            served = try await client.preKeyBundle(aci: recipient, deviceId: deviceId)
        } catch .http(status: 404, body: _) {
            throw .noDevices
        } catch .missingCredential {
            throw .missingCredential
        } catch {
            throw .network
        }
        let now = clock.now()
        let ownIdentity: Data? = if recipient == local.name {
            try storage { try store.identityKeyPair(context: NullContext()).identityKey.serialize() }
        } else {
            nil
        }
        for (id, bundle) in try WireBundle.bundles(from: served) {
            if let ownIdentity, bundle.identityKey.serialize() != ownIdentity {
                throw .invalidBundle
            }
            let address = try address(recipient, id)
            try installBundle(bundle, address: address, local: local, now: now)
        }
    }

    /// The native bundle stays in one synchronous operation; no non-Sendable handle crosses an actor boundary.
    private nonisolated func installBundle(
        _ bundle: LibSignalClient.PreKeyBundle,
        address: ProtocolAddress,
        local: ProtocolAddress,
        now: Date
    ) throws(MessageSendFailure) {
        do {
            try store.withTransaction { context in
                try processPreKeyBundle(
                    bundle,
                    for: address,
                    ourAddress: local,
                    sessionStore: store,
                    identityStore: store,
                    now: now,
                    context: context
                )
            }
        } catch let failure as MessageSendFailure {
            throw failure
        } catch SignalError.untrustedIdentity {
            // LibSignalClient checks trust BEFORE it would save the bundle's identity, so a key change seen only
            // here would otherwise never be stored or shown. Record it (changedUnverified + the change notice),
            // then refuse the send: recording never trusts it.
            try storage { _ = try store.saveIdentity(bundle.identityKey, for: address, context: NullContext()) }
            throw .untrustedIdentity
        } catch {
            throw .invalidBundle
        }
    }

    // MARK: - Helpers

    /// The peer's devices holding a usable session, ascending.
    func activeDevices(_ recipient: String) throws(MessageSendFailure) -> [UInt32] {
        let now = clock.now()
        return try storage { try store.activeSessionDeviceIds(for: recipient, now: now) }
    }

    func archive(_ recipient: String, deviceId: Int) throws(MessageSendFailure) {
        guard let id = UInt32(exactly: deviceId) else { throw .deviceListRejected }
        let address = try address(recipient, id)
        try storage { try store.archiveSession(for: address) }
    }

    /// This device's protocol address: the credential's aci, lowercased, and its device id.
    func localAddress() throws(MessageSendFailure) -> ProtocolAddress {
        guard let credential = client.credential, let deviceId = UInt32(exactly: credential.deviceId) else {
            throw .missingCredential
        }
        do {
            return try ProtocolAddress(name: credential.aci.lowercased(), deviceId: deviceId)
        } catch {
            throw .missingCredential
        }
    }

    func address(_ name: String, _ deviceId: UInt32) throws(MessageSendFailure) -> ProtocolAddress {
        do {
            return try ProtocolAddress(name: name, deviceId: deviceId)
        } catch {
            throw .deviceListRejected
        }
    }

    /// The clock's milliseconds, strictly above every timestamp this sender handed out, so two documents never share
    /// one (a receipt names a message by its timestamp).
    func nextTimestamp() -> Int64 {
        let now = Int64(clamping: clock.nowMilliseconds)
        lastTimestamp = max(now, lastTimestamp + 1)
        return lastTimestamp
    }

    /// Runs one store call, passing `.conversationNotFound` through and mapping anything else to `.storage`.
    nonisolated func storage<T>(_ body: () throws -> T) throws(MessageSendFailure) -> T {
        do {
            return try body()
        } catch MsgrStorageError.conversationNotFound {
            throw .conversationNotFound
        } catch MsgrStorageError.editNotAllowed {
            throw .editNotAllowed
        } catch {
            throw .storage
        }
    }
}
