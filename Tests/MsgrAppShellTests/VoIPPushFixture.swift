import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-8.5-IOS: a second registered device (Alice) that seals REAL `call` offers to the `ShellFixture` device (Bob)
/// through two LibSignalClient sessions, and Bob's production receive stack — `DeliveryModel` → `DeliveryCoordinator`
/// (`GET /messages` on Bob's stub) → `EnvelopeProcessor` → the ONE `CallCoordinator` (pinned clock) — with the CallKit
/// bridge over that same coordinator and a recording system call UI.
@MainActor
struct VoIPPushFixture {
    static let getMessages = "GET /v1/messages"

    let bob: ShellFixture
    let aliceAci: String
    let alice: MessageSender
    private let aliceServer: RouteStubURLProtocol.Server
    private let aliceConversationID: String
    let clock: TestClock
    let coordinator: CallCoordinator
    /// The calls' signaling over Bob's store (what the production `CallStack` pairs with its coordinator).
    let signaling: LazyCallSignaling
    let delivery: DeliveryModel
    let bridge: CallKitBridge
    let system: RecordingCallSystem
    let messages: MessageStore
    /// The coordinator's media peers (MSGR-8.8-IOS: a test scripts `.state(.connected)` through them).
    let peers: InertCallPeers
    /// MSGR-8.8-IOS: the production call-history recorder, registered on the coordinator when it was built (as
    /// `AppEnvironment.callStack` does), writing into Bob's encrypted store with the pinned clock.
    let history: CallHistoryRecorder

    init(
        clock: TestClock = TestClock(),
        lifecycle: BackgroundDatabaseLifecycle? = nil
    ) async throws {
        let bob = try ShellFixture()
        self.bob = bob
        self.clock = clock
        let bobStore = MsgrSignalProtocolStore(database: bob.database, keychain: bob.keychain)
        let caller = try await Self.caller(of: bob, store: bobStore)
        aliceAci = caller.aci
        alice = caller.sender
        aliceServer = caller.server
        aliceConversationID = caller.conversationID
        let aliceAci = caller.aci

        // Bob's production receive stack over his fixture database and stub.
        let messages = MessageStore(database: bob.database)
        self.messages = messages
        let sender = MessageSender(store: bobStore, messages: messages, client: bob.server.client)
        bob.server.on("PUT /v1/messages/\(aliceAci)", RouteResponse(status: 204, body: Data()))
        let signaling = LazyCallSignaling(lifecycle: { lifecycle }, build: {
            LazyCallSignaling.Parts(sender: sender, messages: messages)
        })
        self.signaling = signaling
        let peers = InertCallPeers()
        self.peers = peers
        let recording = CallHistoryRecorder.make(store: { messages }, now: { clock.now })
        history = recording.recorder
        coordinator = Self.coordinator(signaling: signaling, peers: peers, clock: clock, history: recording.observer)
        let processor = EnvelopeProcessor(
            store: bobStore,
            messages: messages,
            sender: sender,
            localAci: bob.credential.aci,
            localDeviceId: bob.credential.deviceId,
            callHandler: coordinator
        )
        let parts = DeliveryModel.Parts(
            coordinator: DeliveryCoordinator(processor: processor, messages: messages, client: bob.server.client),
            messages: messages
        )
        let delivery = DeliveryModel(client: bob.server.client, makeParts: { _ in parts }, notifier: nil)
        self.delivery = delivery
        let system = RecordingCallSystem()
        self.system = system
        bridge = CallKitBridge(
            coordinator: coordinator,
            reporter: system,
            describePeer: { aci in signaling.describe(aci: aci) },
            pull: { _ = try await delivery.handlePush() }
        )
        await bridge.start()
    }

    /// Bob's ONE coordinator (pinned clock) with the call-history recorder registered as it is built (MSGR-8.8-IOS).
    private static func coordinator(
        signaling: LazyCallSignaling,
        peers: InertCallPeers,
        clock: TestClock,
        history: AsyncStream<CallEvent>.Continuation
    ) -> CallCoordinator {
        CallCoordinator(
            signaling: signaling,
            peers: peers,
            configuration: { video in
                PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
            },
            camera: GrantedCallCamera(),
            clock: PreKeyClock { clock.now },
            observers: [history]
        )
    }

    /// Alice, able to reach Bob: Bob publishes his prekeys on his stub, Alice's stub serves them as Bob's bundle and
    /// accepts her submissions, and the conversation is accepted both ways (calls ring only from accepted, unblocked
    /// direct conversations).
    private static func caller(
        of bob: ShellFixture,
        store bobStore: MsgrSignalProtocolStore
    ) async throws -> Caller {
        bob.server.on("PUT /v1/keys", RouteResponse(status: 204, body: Data()))
        try await PreKeyManager(store: bobStore, client: bob.server.client).generateInitialBatch()
        let upload = try MsgrWire.makeDecoder().decode(
            PreKeyUpload.self,
            from: XCTUnwrap(bob.server.requests("PUT /v1/keys").last?.httpBody)
        )
        let aci = UUID().uuidString.lowercased()
        let keychain = InMemoryKeychain(seed: [
            KeychainItem.identityKeyPair.rawValue: IdentityKeyPair.generate().serialize(),
            KeychainItem.registrationId.rawValue: Data("1234".utf8),
        ])
        let database = try MsgrDatabase.open(
            at: bob.directory.appendingPathComponent("alice-\(MsgrDatabase.fileName)"),
            keychain: keychain
        )
        let server = RouteStubURLProtocol.makeServer(
            credential: DeviceCredential(aci: aci, deviceId: 1, password: "pw-alice")
        )
        let bundle = PreKeyBundle(identityKey: upload.identityKey, devices: [
            PreKeyBundle.Device(
                deviceId: bob.credential.deviceId,
                registrationId: 4711,
                signedPreKey: upload.signedPreKey,
                preKey: upload.oneTimePreKeys.first,
                pqPreKey: upload.pqOneTimePreKeys.first ?? upload.pqLastResortPreKey
            ),
        ])
        try server.on(
            "GET /v1/keys/\(bob.credential.aci)/*",
            RouteResponse(status: 200, body: MsgrWire.makeEncoder().encode(bundle))
        )
        server.on("PUT /v1/messages/\(bob.credential.aci)", RouteResponse(status: 204, body: Data()))
        let sender = MessageSender(
            store: MsgrSignalProtocolStore(database: database, keychain: keychain),
            messages: MessageStore(database: database),
            client: server.client
        )
        let conversationID = try ConversationStore(database: database)
            .openOrCreateDirectConversation(aci: bob.credential.aci)
        _ = try ConversationStore(database: bob.database).openOrCreateDirectConversation(aci: aci)
        return Caller(aci: aci, sender: sender, server: server, conversationID: conversationID)
    }

    private struct Caller {
        let aci: String
        let sender: MessageSender
        let server: RouteStubURLProtocol.Server
        let conversationID: String
    }

    /// Alice seals an offer for a new call; returns the envelope the relay would deliver to Bob, stamped `age`
    /// seconds before the pinned clock (the relay's timestamp — what staleness is measured from).
    func sealedOffer(age: TimeInterval) async throws -> (callId: String, envelope: IncomingEnvelope) {
        let callId = UUID().uuidString.lowercased()
        let offer = try XCTUnwrap(CallContent(callId: callId, type: .offer, sdp: "v=0\r\na=fingerprint:sha-256 OF"))
        return try await (callId, sealed(offer, age: age))
    }

    /// Alice seals any call step (MSGR-8.8-IOS: a video offer, her hangup) as the envelope the relay delivers to Bob.
    func sealed(_ content: CallContent, age: TimeInterval = 0) async throws -> IncomingEnvelope {
        try await alice.sendCall(content, to: bob.credential.aci)
        return try latestEnvelope(age: age)
    }

    /// A real encrypted text for the notification-alert receive path, using the same two device stores.
    func sealedText(_ body: String) async throws -> IncomingEnvelope {
        try await alice.sendText(conversationID: aliceConversationID, body: body)
        return try latestEnvelope(age: 0)
    }

    /// An encrypted future content kind this receiver must store as Unsupported.
    func sealedUnsupported() async throws -> IncomingEnvelope {
        try await alice.submit(
            encoded: Data(#"{"v":1,"kind":"future"}"#.utf8),
            timestamp: clock.milliseconds, to: bob.credential.aci
        )
        return try latestEnvelope(age: 0)
    }

    /// An encrypted edit with no target message: the receiver must store Dropped content.
    func sealedRejectedEdit() async throws -> IncomingEnvelope {
        let document = ContentDocument.edit(timestamp: clock.milliseconds, targetTimestamp: 1, body: "No target")
        try await alice.submit(document, timestamp: clock.milliseconds, to: bob.credential.aci)
        return try latestEnvelope(age: 0)
    }

    /// MSGR-33.15-IOS: Alice's real 1:1 encrypted `document` (a `groupDisband`, say) through the production submit.
    func sealedDocument(_ document: ContentDocument) async throws -> IncomingEnvelope {
        try await alice.submit(document, timestamp: clock.milliseconds, to: bob.credential.aci)
        return try latestEnvelope(age: 0)
    }

    /// MSGR-19.5-IOS: Alice's real encrypted reaction (`emoji`, ❤️ by default; MSGR-5.26-IOS) to the message with
    /// content timestamp `target` authored by `author` (Bob's aci for his own messages, Alice's for hers).
    func sealedReaction(
        target: Int64, author: String, remove: Bool = false, emoji: String = "❤️"
    ) async throws -> IncomingEnvelope {
        let timestamp = clock.milliseconds
        let document = ContentDocument.reaction(
            timestamp: timestamp,
            target: ContentDocument.Target(timestamp: target, authorAci: author),
            emoji: emoji,
            remove: remove
        )
        try await alice.submit(document, timestamp: timestamp, to: bob.credential.aci)
        return try latestEnvelope(age: 0)
    }

    /// A real typing indicator (MSGR-4.22-IOS: envelope type `typing`) through the production send path.
    func sealedTyping(_ action: TypingAction) async throws -> IncomingEnvelope {
        try await alice.sendTyping(action, to: bob.credential.aci)
        return try latestEnvelope(age: 0)
    }

    private func latestEnvelope(age: TimeInterval) throws -> IncomingEnvelope {
        let body = try XCTUnwrap(aliceServer.requests("PUT /v1/messages/\(bob.credential.aci)").last?.httpBody)
        let batch = try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: body)
        let message = try XCTUnwrap(batch.messages.first { $0.destinationDeviceId == bob.credential.deviceId })
        return IncomingEnvelope(
            guid: UUID().uuidString.lowercased(),
            type: message.type,
            sourceAci: aliceAci,
            sourceDeviceId: 1,
            timestamp: clock.milliseconds - Int64(age * 1000),
            content: message.content
        )
    }

    /// Bob's call stack — the fixture coordinator and signaling — as the production `CallStack` holds them.
    var stack: CallStack {
        CallStack(coordinator: coordinator, signaling: signaling, history: history)
    }

    /// Bob's relay serves `envelopes` on the next `GET /messages` and accepts their acks.
    func serve(_ envelopes: [IncomingEnvelope]) throws {
        let page = try MsgrWire.makeEncoder().encode(IncomingEnvelopeList(messages: envelopes, more: false))
        bob.server.on(Self.getMessages, RouteResponse(status: 200, body: page))
        for envelope in envelopes {
            bob.server.on("DELETE /v1/messages/\(envelope.guid)", RouteResponse(status: 204, body: Data()))
        }
    }

    /// The Undecryptable rows of Bob's conversation with Alice.
    func undecryptableRows() throws -> Int {
        let conversation = try ConversationStore(database: bob.database).openOrCreateDirectConversation(aci: aliceAci)
        return try messages.snapshot(conversationID: conversation).messages
            .filter { $0.systemType == .undecryptable }.count
    }
}
