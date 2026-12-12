import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.4-IOS's controlled linked protocol peer: the phone (device 1, the production producer over a seeded real
/// encrypted database) and a second device of the SAME account (its aci and identity, as provisioning gives them, with
/// its own database, registration id and prekeys) that asks for the state and decrypts what the phone sent with its
/// own real LibSignalClient session. No desktop UI, no physical phone.
struct LinkedStateAccount {
    let phone: MessagingParty
    let linked: MessagingParty
    let coordinator: LinkedStateSnapshotCoordinator
    let outcomes: OutcomeRecorder

    static let getDevices = "GET /v1/devices"

    static func devices(_ ids: [Int]) -> RouteResponse {
        let rows = ids.map { #"{"deviceId":\#($0),"name":null,"created":1,"lastSeen":2}"# }
        return .json(200, #"{"devices":[\#(rows.joined(separator: ","))]}"#)
    }

    /// The phone seeded with `LinkedStateFixture`, its coordinator installed on its processor, and device 2 holding a
    /// session to the phone's device 1 (fetched as a bundle under the shared identity).
    static func make(
        in root: URL,
        clock: PreKeyClock = .system,
        makeSnapshotId: @escaping @Sendable () -> String = { "5b1e2c3d-4f5a-4b6c-8d7e-9f0a1b2c3d4e" },
        linkedPutResponses: [RouteResponse] = [ProtocolFixture.accepted]
    ) async throws -> LinkedStateAccount {
        let phone = try MessagingFixture.party("phone", in: root)
        let linked = try MessagingFixture.party(
            "linked-2", in: root, aci: phone.aci, deviceId: 2, identity: phone.party.identity
        )
        try LinkedStateFixture.seed(phone.database, ownAci: phone.aci)
        let phoneUpload = try await MessagingFixture.publish(phone)
        let linkedUpload = try await MessagingFixture.publish(linked)
        try linked.server.on(
            "GET /v1/keys/\(phone.aci)/*",
            MessagingFixture.bundle(phoneUpload, [
                MessagingFixture.device(phoneUpload, deviceId: 1, registrationId: phone.registrationId),
            ])
        )
        for response in linkedPutResponses {
            linked.server.on(linked.putMessages(to: phone.aci), response)
        }
        try phone.server.on(
            "GET /v1/keys/\(phone.aci)/2",
            MessagingFixture.bundle(linkedUpload, [
                MessagingFixture.device(linkedUpload, deviceId: 2, registrationId: linked.registrationId),
            ])
        )
        phone.server.on(phone.putMessages(to: phone.aci), ProtocolFixture.accepted)
        let coordinator = LinkedStateSnapshotCoordinator(
            sender: phone.sender,
            inventory: LinkedStateInventoryStore(database: phone.database),
            client: phone.server.client,
            clock: clock,
            makeSnapshotId: makeSnapshotId
        )
        let outcomes = OutcomeRecorder()
        await coordinator.observeOutcomes { outcomes.record($0) }
        await phone.processor.setSnapshotHandler(coordinator)
        return LinkedStateAccount(phone: phone, linked: linked, coordinator: coordinator, outcomes: outcomes)
    }

    /// MSGR-32.13-IOS: `make`, plus what the linked device's own `sendSnapshotRequest` needs — the phone's device-1
    /// bundle at the per-device route (a linked device cannot list devices) and the phone's roster answer.
    static func makeAskingForState(
        in root: URL,
        linkedPutResponses: [RouteResponse] = [ProtocolFixture.accepted]
    ) async throws -> LinkedStateAccount {
        let account = try await make(in: root, linkedPutResponses: linkedPutResponses)
        account.phone.server.on(getDevices, devices([1, 2]))
        let upload = try await MessagingFixture.publish(account.phone)
        try account.linked.server.on(
            "GET /v1/keys/\(account.phone.aci)/1",
            MessagingFixture.bundle(upload, [
                MessagingFixture.device(upload, deviceId: 1, registrationId: account.phone.registrationId),
            ])
        )
        return account
    }

    /// Device 2 encrypts a `snapshotRequest` to the phone (envelope type `sync` unless `envelopeType` says otherwise)
    /// and returns the envelope the relay would deliver to device 1.
    func request(timestamp: Int64 = 77, envelopeType: String? = "sync") async throws -> IncomingEnvelope {
        try await linked.sender.submit(
            encoded: ContentDocument.snapshotRequest(timestamp: timestamp).encoded(),
            timestamp: timestamp,
            to: phone.aci,
            envelopeType: envelopeType
        )
        return try MessagingFixture.envelope(XCTUnwrap(linked.batches(to: phone.aci).last), from: linked, toDevice: 1)
    }

    /// The phone processes `envelope`, then waits on the coordinator's own signal that every response it started has
    /// finished (the response runs on its own task, outside the delivery gate, so `process` returns before it).
    func process(_ envelope: IncomingEnvelope) async throws(EnvelopeFailure) -> EnvelopeOutcome {
        let outcome = try await phone.processor.process(envelope)
        await coordinator.waitUntilIdle()
        return outcome
    }

    /// The own-aci batches the phone submitted (each one chunk of a response).
    func chunkBatches() throws -> [OutgoingMessageBatch] {
        try phone.batches(to: phone.aci)
    }

    /// Device 2 opens its entry of `batch` with its own session: the padded plaintext the phone encrypted to it.
    func open(_ batch: OutgoingMessageBatch, asDevice deviceId: Int = 2) throws -> Data {
        let entry = try XCTUnwrap(batch.messages.first { $0.destinationDeviceId == deviceId })
        let from = try ProtocolAddress(name: phone.aci, deviceId: 1)
        let to = try ProtocolAddress(name: phone.aci, deviceId: UInt32(deviceId))
        let store = linked.party.store
        if let prekey = try? PreKeySignalMessage(bytes: entry.content) {
            return try signalDecryptPreKey(
                message: prekey, from: from, localAddress: to, sessionStore: store, identityStore: store,
                preKeyStore: store, signedPreKeyStore: store, kyberPreKeyStore: store, context: NullContext()
            )
        }
        return try signalDecrypt(
            message: SignalMessage(bytes: entry.content), from: from, to: to, sessionStore: store,
            identityStore: store, context: NullContext()
        )
    }

    /// Every chunk device 2 can open from the phone's batches, in send order.
    func openedChunks() throws -> [ContentDocument.SnapshotChunk] {
        try chunkBatches().map { batch in
            guard case let .snapshotChunk(chunk) = try ContentDocument.decode(ContentPadding.unpad(open(batch))) else {
                throw NotAChunk()
            }
            return chunk
        }
    }

    /// A batch device 2 opened did not hold a snapshot chunk.
    struct NotAChunk: Error {}

    /// Every request any stub server saw, as raw bytes (URL + body) for leak scans.
    var relayTraffic: [Data] {
        (phone.server.requests + linked.server.requests).map { request in
            Data((request.url?.absoluteString ?? "").utf8) + (request.httpBody ?? Data())
        }
    }
}

/// Collects the coordinator's outcomes (its test seam), thread-safe.
final class OutcomeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [LinkedStateSnapshotCoordinator.Outcome] = []

    func record(_ outcome: LinkedStateSnapshotCoordinator.Outcome) {
        lock.withLock { recorded.append(outcome) }
    }

    var all: [LinkedStateSnapshotCoordinator.Outcome] {
        lock.withLock { recorded }
    }
}
