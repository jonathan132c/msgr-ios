import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// One registered device that sends and receives: its protocol party, its UUID aci, its own stub server (whose client
/// carries this device's credential), and the sender / processor over its stores.
struct MessagingParty {
    let party: ProtocolParty
    let aci: String
    let deviceId: Int
    let server: RouteStubURLProtocol.Server
    let messages: MessageStore
    let conversations: ConversationStore
    let sender: MessageSender
    let processor: EnvelopeProcessor

    var database: MsgrDatabase {
        party.database
    }

    var registrationId: Int {
        get throws {
            try Int(party.store.localRegistrationId(context: NullContext()))
        }
    }

    /// `PUT /v1/messages/{aci}`: where this party's submissions to `aci` land.
    func putMessages(to aci: String) -> String {
        "PUT /v1/messages/\(aci)"
    }

    /// The batches this party submitted to `aci`, in order.
    func batches(to aci: String) throws -> [OutgoingMessageBatch] {
        try server.requests(putMessages(to: aci)).map { request in
            try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: XCTUnwrap(request.httpBody))
        }
    }
}

enum MessagingFixture {
    /// A device with a fresh UUID aci (or `aci`, for a second device of the same account), its own database and
    /// stub server. `identity` is shared by the devices of one account.
    static func party(
        _ name: String,
        in directory: URL,
        aci: String = UUID().uuidString.lowercased(),
        deviceId: Int = 1,
        identity: IdentityKeyPair = IdentityKeyPair.generate(),
        preferences: @escaping @Sendable () -> PrivacyPreferences = { .defaults },
        localProfileKey: @escaping @Sendable () -> Data? = { nil },
        clock: PreKeyClock = .system
    ) throws -> MessagingParty {
        let party = try ProtocolFixture.party(name: name, in: directory, identity: identity)
        let server = RouteStubURLProtocol.makeServer(
            credential: DeviceCredential(aci: aci, deviceId: deviceId, password: "pw-\(name)")
        )
        let messages = MessageStore(database: party.database)
        let sender = MessageSender(
            store: party.store,
            messages: messages,
            client: server.client,
            clock: clock,
            preferences: preferences,
            localProfileKey: localProfileKey
        )
        return MessagingParty(
            party: party,
            aci: aci,
            deviceId: deviceId,
            server: server,
            messages: messages,
            conversations: ConversationStore(database: party.database),
            sender: sender,
            processor: EnvelopeProcessor(
                store: party.store,
                messages: messages,
                sender: sender,
                localAci: aci,
                localDeviceId: deviceId,
                clock: clock
            )
        )
    }

    /// Runs `party`'s initial prekey upload against its own stub and returns the captured `PUT /keys` body.
    static func publish(_ party: MessagingParty) async throws -> PreKeyUpload {
        party.server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)
        try await PreKeyManager(store: party.party.store, client: party.server.client).generateInitialBatch()
        return try XCTUnwrap(ProtocolFixture.uploads(party.server).last)
    }

    /// One device of a `GET /keys` response, built only from that device's captured upload. `oneTime` picks which
    /// one-time EC and Kyber key the server serves (nil = the EC pool ran out: no `preKey`, the last-resort Kyber key).
    static func device(
        _ upload: PreKeyUpload,
        deviceId: Int,
        registrationId: Int,
        oneTime: Int? = 0
    ) -> MsgrAPI.PreKeyBundle.Device {
        MsgrAPI.PreKeyBundle.Device(
            deviceId: deviceId,
            registrationId: registrationId,
            signedPreKey: upload.signedPreKey,
            preKey: oneTime.map { upload.oneTimePreKeys[$0] },
            pqPreKey: oneTime.map { upload.pqOneTimePreKeys[$0] } ?? upload.pqLastResortPreKey
        )
    }

    /// The `GET /keys` response for `devices` of the account whose identity key `upload` carries.
    static func bundle(_ upload: PreKeyUpload, _ devices: [MsgrAPI.PreKeyBundle.Device]) throws -> RouteResponse {
        let bundle = MsgrAPI.PreKeyBundle(identityKey: upload.identityKey, devices: devices)
        let body = try MsgrWire.makeEncoder().encode(bundle)
        return RouteResponse(status: 200, body: body)
    }

    /// Makes `from`'s server serve `to`'s device-1 bundle on `GET /keys/{to}/*` and accept `PUT /messages/{to}`.
    static func connect(_ from: MessagingParty, to: MessagingParty, upload: PreKeyUpload) throws {
        try from.server.on(
            "GET /v1/keys/\(to.aci)/*",
            bundle(upload, [device(upload, deviceId: to.deviceId, registrationId: to.registrationId)])
        )
        from.server.on(from.putMessages(to: to.aci), ProtocolFixture.accepted)
    }

    /// The envelope the server would deliver to `deviceId` for one captured batch from `sender`.
    static func envelope(
        _ batch: OutgoingMessageBatch,
        from sender: MessagingParty,
        toDevice deviceId: Int = 1,
        guid: String = UUID().uuidString.lowercased()
    ) throws -> IncomingEnvelope {
        let message = try XCTUnwrap(batch.messages.first { $0.destinationDeviceId == deviceId })
        return IncomingEnvelope(
            guid: guid,
            type: message.type,
            sourceAci: sender.aci,
            sourceDeviceId: sender.deviceId,
            timestamp: batch.timestamp,
            content: message.content
        )
    }

    /// The envelope for the LAST batch `sender` submitted to `recipient`.
    static func lastEnvelope(from sender: MessagingParty, to recipient: MessagingParty) throws -> IncomingEnvelope {
        try envelope(XCTUnwrap(sender.batches(to: recipient.aci).last), from: sender, toDevice: recipient.deviceId)
    }

    /// One column of one message row.
    static func column<T: DatabaseValueConvertible>(
        _ database: MsgrDatabase,
        _ column: String,
        messageID: String
    ) throws -> T? {
        try database.queue.read { db in
            try T.fetchOne(db, sql: "SELECT \(column) FROM messages WHERE id = ?", arguments: [messageID])
        }
    }
}
