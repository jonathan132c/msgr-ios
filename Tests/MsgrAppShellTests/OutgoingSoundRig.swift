import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-20.2-IOS: this device (`me`, a `ShellFixture`) with its production `LiveConversationMessaging` wired to a fake
/// player, and a second registered device (`peer`) whose real prekeys `me`'s relay stub serves — so a 1:1 send is
/// genuinely encrypted, submitted and accepted, and the peer can decrypt it and answer with a real delivery receipt.
/// Typing indicators are off, so the only envelopes `me` submits to the peer are the sends under test.
@MainActor
struct OutgoingSoundRig {
    static let groupID = "3c2b1a0f-9e8d-4c7b-8a69-5f4e3d2c1b0a"
    static let groupConversationID = "outgoing-sound-group"
    static let uploadRoute = "POST /v1/attachments/upload-url"
    static let objectRoute = "PUT /objects/outgoing"
    static let getMessages = "GET /v1/messages"

    let me: ShellFixture
    let peer: ShellFixture
    let sounds: RecordingMessageSounds
    /// What `live` and `delivery()` play through: `sounds` itself unless `make(wrapSounds:)` wrapped it (MSGR-20.5-IOS:
    /// the In-app sounds gate).
    let player: any MessageSounding
    /// What `live` donates accepted sends' conversations through (MSGR-28.1-IOS).
    let donations: RecordingConversationDonor
    let live: LiveConversationMessaging
    let session: URLSession
    /// `me`'s accepted direct conversation with `peer`.
    let directID: String

    var peerMessagesRoute: String {
        "PUT /v1/messages/\(peer.credential.aci)"
    }

    /// `typingIndicators` (MSGR-22.2-IOS's wiring tests turn it on) is off by default, keeping the sound tests quiet.
    static func make(
        typingIndicators: Bool = false,
        wrapSounds: (ShellFixture, RecordingMessageSounds) -> any MessageSounding = { _, sounds in sounds }
    ) async throws -> OutgoingSoundRig {
        let me = try ShellFixture()
        let peer = try ShellFixture()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteStubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        var quiet = PrivacyPreferences.defaults
        quiet.typingIndicators = typingIndicators
        let preferences = quiet
        let sounds = RecordingMessageSounds()
        let player = wrapSounds(me, sounds)
        let donations = RecordingConversationDonor()
        let live = LiveConversationMessaging(
            database: me.launch,
            keychain: me.keychain,
            baseURL: me.server.client.baseURL,
            credential: me.credential,
            preferences: { preferences },
            linkMetadata: LinkPreviewFetcher(),
            sounds: { player },
            donations: donations,
            transport: URLSessionAttachmentTransport(session: session),
            attachmentStore: EncryptedAttachmentStore(root: me.directory.appendingPathComponent("attachments")),
            downloadClaims: AttachmentDownloadClaims(now: { Date(timeIntervalSince1970: 1) }),
            session: session
        )
        try await publishPeerBundle(peer, on: me)
        me.server.on("PUT /v1/messages/\(peer.credential.aci)", RouteResponse(status: 204, body: Data()))
        let directID = try ConversationStore(database: me.database)
            .openOrCreateDirectConversation(aci: peer.credential.aci)
        // The peer started the chat too, so its delivery receipt is sent rather than held for a message request.
        _ = try ConversationStore(database: peer.database).openOrCreateDirectConversation(aci: me.credential.aci)
        return OutgoingSoundRig(
            me: me, peer: peer, sounds: sounds, player: player, donations: donations, live: live, session: session,
            directID: directID
        )
    }

    /// The peer publishes a real prekey batch (on its own stub); `me`'s relay serves it as the peer's bundle.
    private static func publishPeerBundle(_ peer: ShellFixture, on me: ShellFixture) async throws {
        peer.server.on("PUT /v1/keys", RouteResponse(status: 204, body: Data()))
        let store = MsgrSignalProtocolStore(database: peer.database, keychain: peer.keychain)
        try await PreKeyManager(store: store, client: peer.server.client).generateInitialBatch()
        let upload = try MsgrWire.makeDecoder().decode(
            PreKeyUpload.self,
            from: XCTUnwrap(peer.server.requests("PUT /v1/keys").last?.httpBody)
        )
        let bundle = PreKeyBundle(identityKey: upload.identityKey, devices: [
            PreKeyBundle.Device(
                deviceId: peer.credential.deviceId,
                registrationId: 4711,
                signedPreKey: upload.signedPreKey,
                preKey: upload.oneTimePreKeys.first,
                pqPreKey: upload.pqOneTimePreKeys.first ?? upload.pqLastResortPreKey
            ),
        ])
        try me.server.on(
            "GET /v1/keys/\(peer.credential.aci)/*",
            RouteResponse(status: 200, body: MsgrWire.makeEncoder().encode(bundle))
        )
    }

    func remove() {
        session.invalidateAndCancel()
        me.remove()
        peer.remove()
    }

    /// The production conversation model over `me`'s store and the live messaging; the idle-typing timer never fires.
    func model(_ conversationID: String) -> ConversationModel {
        let database = me.database
        return ConversationModel(
            conversationID: conversationID,
            makeStore: { MessageStore(database: database) },
            messaging: live,
            sleep: { _ in throw CancellationError() }
        )
    }

    /// `me`'s outgoing row with `body` in `conversationID`.
    func outgoing(_ body: String, in conversationID: String) throws -> ConversationMessage {
        let messages = try MessageStore(database: me.database).snapshot(conversationID: conversationID).messages
        return try XCTUnwrap(messages.first { $0.direction == .outgoing && $0.body == body }, "no outgoing \(body)")
    }

    /// A group conversation with `members`, its roster unrefreshable (the relay serves no group).
    func saveGroup(members: [String], senderKeyDistributed: Bool) throws {
        try GroupStore(database: me.database).save(
            GroupRecord(
                id: Self.groupID,
                key: Data(repeating: 9, count: 32),
                revision: 1,
                name: "Book club",
                description: "",
                timerSeconds: 0,
                permissions: GroupPermissions(
                    addMembers: .members,
                    sendMessages: .members,
                    editInfo: .admins,
                    pinMessages: .admins
                ),
                inviteLinkApproval: false,
                members: members.enumerated().map { index, aci in
                    GroupMember(aci: aci, role: index == 0 ? .admin : .member)
                },
                senderKeyDistributed: senderKeyDistributed
            ),
            conversationID: Self.groupConversationID
        )
    }

    /// A small document (not an image, so it is sealed as is).
    static func document(byteCount: Int64? = nil) -> AttachmentDraft {
        let bytes = Data("minutes of the meeting".utf8)
        return AttachmentDraft(
            content: .data(bytes),
            contentType: "application/pdf",
            fileName: "minutes.pdf",
            byteCount: byteCount ?? Int64(bytes.count)
        )
    }

    func scriptUpload(_ response: RouteResponse) {
        me.server.on(Self.uploadRoute, response)
    }

    /// An upload target on `me`'s own stub host, so the object PUT is answered by `objectRoute`.
    func uploadTarget() -> String {
        #"{"attachmentId":"\#(UUID().uuidString.lowercased())","#
            + #""uploadUrl":"https://\#(me.server.host)/objects/outgoing","uploadHeaders":{}}"#
    }

    /// The peer decrypts the last envelope `me` submitted to it through its production `EnvelopeProcessor`, which
    /// sends its delivery receipt; returns that receipt as the envelope `me`'s relay would deliver.
    func peerReceivesLastText() async throws -> IncomingEnvelope {
        let sent = try latestMessage(on: me.server, route: peerMessagesRoute, for: peer.credential.deviceId)
        let receiptRoute = "PUT /v1/messages/\(me.credential.aci)"
        peer.server.on(receiptRoute, RouteResponse(status: 204, body: Data()))
        let store = MsgrSignalProtocolStore(database: peer.database, keychain: peer.keychain)
        let messages = MessageStore(database: peer.database)
        let processor = EnvelopeProcessor(
            store: store,
            messages: messages,
            sender: MessageSender(store: store, messages: messages, client: peer.server.client),
            localAci: peer.credential.aci,
            localDeviceId: peer.credential.deviceId
        )
        let outcome = try await processor.process(envelope(sent, from: me.credential))
        guard case .storedText = outcome else {
            XCTFail("the peer did not store the text: \(outcome)")
            throw MsgrStorageError.writeFailed
        }
        let receipt = try latestMessage(on: peer.server, route: receiptRoute, for: me.credential.deviceId)
        return envelope(receipt, from: peer.credential)
    }

    /// `me`'s relay serves `envelope` on the next `GET /messages` and accepts its ack.
    func serveToMe(_ envelope: IncomingEnvelope) throws {
        let page = try MsgrWire.makeEncoder().encode(IncomingEnvelopeList(messages: [envelope], more: false))
        me.server.on(Self.getMessages, RouteResponse(status: 200, body: page))
        me.server.on("DELETE /v1/messages/\(envelope.guid)", RouteResponse(status: 204, body: Data()))
    }

    /// `me`'s production delivery (unlocked, active) over its store and relay, playing through the SAME fake player.
    func delivery() -> DeliveryModel {
        let store = MsgrSignalProtocolStore(database: me.database, keychain: me.keychain)
        let messages = MessageStore(database: me.database)
        let client = me.server.client
        let credential = me.credential
        return DeliveryModel(
            client: client,
            makeParts: { hooks in
                let processor = EnvelopeProcessor(
                    store: store, messages: messages,
                    sender: MessageSender(store: store, messages: messages, client: client),
                    localAci: credential.aci, localDeviceId: credential.deviceId
                )
                return DeliveryModel.Parts(
                    coordinator: DeliveryCoordinator(
                        processor: processor, messages: messages, client: client,
                        afterDrain: hooks.afterDrain,
                        onNewText: hooks.onNewText
                    ),
                    messages: messages,
                    localAci: credential.aci
                )
            },
            notifier: nil,
            sleep: { _ in },
            storedAppLock: { false },
            sounds: player,
            applicationIsActive: { true }
        )
    }

    private func latestMessage(
        on server: RouteStubURLProtocol.Server,
        route: String,
        for deviceId: Int
    ) throws -> OutgoingMessageBatch.Message {
        let body = try XCTUnwrap(server.requests(route).last?.httpBody, "nothing was submitted on \(route)")
        let batch = try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: body)
        return try XCTUnwrap(batch.messages.first { $0.destinationDeviceId == deviceId })
    }

    private func envelope(_ message: OutgoingMessageBatch.Message, from source: DeviceCredential) -> IncomingEnvelope {
        IncomingEnvelope(
            guid: UUID().uuidString.lowercased(),
            type: message.type,
            sourceAci: source.aci,
            sourceDeviceId: source.deviceId,
            timestamp: Int64(Date().timeIntervalSince1970 * 1000),
            content: message.content
        )
    }
}
