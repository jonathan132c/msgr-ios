import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-31.16-IOS: the receiving half of a camera-send round trip (the CameraSendViewOnceRoundTripTests steps): Mara's
/// published prekeys served as her bundle on Rose's relay, and the attachment pointer Mara's production
/// `EnvelopeProcessor` stores from the envelope Rose's relay holds for her.
@MainActor
enum CameraSendRoundTrip {
    /// Publishes `party`'s real prekeys and serves them as its bundle on `server` — under `party`'s own aci, or under
    /// each of `acis` when given (MSGR-31.10-IOS: one key set standing in for several peers).
    static func serveKeys(
        of party: ShellFixture, store: MsgrSignalProtocolStore, on server: RouteStubURLProtocol.Server,
        as acis: [String]? = nil
    ) async throws {
        party.server.on("PUT /v1/keys", RouteResponse(status: 204, body: Data()))
        try await PreKeyManager(store: store, client: party.server.client).generateInitialBatch()
        let upload = try MsgrWire.makeDecoder().decode(
            PreKeyUpload.self, from: XCTUnwrap(party.server.requests("PUT /v1/keys").last?.httpBody)
        )
        let bundle = PreKeyBundle(identityKey: upload.identityKey, devices: [
            PreKeyBundle.Device(
                deviceId: party.credential.deviceId,
                registrationId: 4711,
                signedPreKey: upload.signedPreKey,
                preKey: upload.oneTimePreKeys.first,
                pqPreKey: upload.pqOneTimePreKeys.first ?? upload.pqLastResortPreKey
            ),
        ])
        let body = try MsgrWire.makeEncoder().encode(bundle)
        for aci in acis ?? [party.credential.aci] {
            server.on("GET /v1/keys/\(aci)/*", RouteResponse(status: 200, body: body))
        }
    }

    /// Mara's processor applies Rose's last 1:1 envelope to her; returns the stored (pending) attachment pointer, which
    /// carries the key and nonce the sender sealed the upload with.
    static func receivedPointer(
        from rose: StoryViewerShell, by mara: ShellFixture, store: MsgrSignalProtocolStore
    ) async throws -> AttachmentRecord {
        let roseAci = rose.fixture.credential.aci
        let body = try XCTUnwrap(
            rose.fixture.server.requests("PUT /v1/messages/\(mara.credential.aci)").last?.httpBody,
            "Rose sent Mara no message"
        )
        let batch = try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: body)
        let message = try XCTUnwrap(batch.messages.first { $0.destinationDeviceId == mara.credential.deviceId })
        let envelope = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(), type: message.type, sourceAci: roseAci, sourceDeviceId: 1,
            timestamp: Int64(Date().timeIntervalSince1970 * 1000), content: message.content
        )
        _ = try ConversationStore(database: mara.database).openOrCreateDirectConversation(aci: roseAci)
        mara.server.on("PUT /v1/messages/\(roseAci)", RouteResponse(status: 204, body: Data()))
        let messages = MessageStore(database: mara.database)
        let processor = EnvelopeProcessor(
            store: store, messages: messages,
            sender: MessageSender(store: store, messages: messages, client: mara.server.client),
            localAci: mara.credential.aci, localDeviceId: mara.credential.deviceId
        )
        guard case let .storedAttachment(messageID, _) = try await processor.process(envelope) else {
            XCTFail("Mara did not store an attachment")
            throw MsgrStorageError.writeFailed
        }
        return try XCTUnwrap(messages.attachments(messageID: messageID).first, "the message has no attachment")
    }
}
