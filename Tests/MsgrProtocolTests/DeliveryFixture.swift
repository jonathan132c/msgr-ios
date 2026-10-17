import Foundation
import GRDB
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// One party pair and its helpers for the DeliveryCoordinator suites (MSGR-4.7-IOS).
struct DeliveryPair {
    let alice: MessagingParty
    let bob: MessagingParty
    let conversation: String
}

/// The builders the DeliveryCoordinator suites share.
enum DeliveryFixture {
    /// Alice able to send to Bob, and Bob's delivery receipts to Alice accepted. Bob already has an (accepted) chat
    /// with
    /// Alice, so Alice's texts are not a message request and Bob's receipts go out (MSGR-5.7-IOS).
    static func pair(in root: URL) async throws -> DeliveryPair {
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        _ = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        return try DeliveryPair(
            alice: alice,
            bob: bob,
            conversation: alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        )
    }

    /// Alice sends `bodies` to Bob; returns the envelopes the server would deliver to Bob, in send (timestamp) order.
    static func envelopes(_ pair: DeliveryPair, _ bodies: [String]) async throws -> [IncomingEnvelope] {
        for body in bodies {
            try await pair.alice.sender.sendText(conversationID: pair.conversation, body: body)
        }
        return try pair.alice.batches(to: pair.bob.aci).suffix(bodies.count).map {
            try MessagingFixture.envelope($0, from: pair.alice, toDevice: pair.bob.deviceId)
        }
    }

    static let getMessages = "GET /v1/messages"

    static func page(_ envelopes: [IncomingEnvelope], more: Bool) throws -> RouteResponse {
        try RouteResponse(
            status: 200,
            body: MsgrWire.makeEncoder().encode(IncomingEnvelopeList(messages: envelopes, more: more))
        )
    }

    static func delete(_ guid: String) -> String {
        "DELETE /v1/messages/\(guid)"
    }

    static func frame(_ envelope: IncomingEnvelope) throws -> String {
        try XCTUnwrap(String(data: MsgrWire.makeEncoder().encode(envelope), encoding: .utf8))
    }

    static func ackedGuid(_ text: String) -> String? {
        try? MsgrWire.makeDecoder().decode(SocketAck.self, from: Data(text.utf8)).ack
    }

    static func guidsInInsertOrder(_ database: MsgrDatabase) throws -> [String?] {
        try database.queue.read { db in
            try String?.fetchAll(db, sql: "SELECT guid FROM messages ORDER BY rowid")
        }
    }

    /// The paths of every DELETE Bob's server saw, in order.
    static func deletedGuids(_ party: MessagingParty) -> [String] {
        party.server.requests
            .filter { $0.httpMethod == "DELETE" }
            .compactMap { $0.url?.lastPathComponent }
    }

    /// Bob's coordinator. With `socketBase`, its socket connects to the fake server (reconnects pause 50 ms); `clock`
    /// is what a drain budget is measured against.
    static func coordinator(
        _ bob: MessagingParty,
        socketBase: URL? = nil,
        clock: PreKeyClock = .system,
        afterDrain: @escaping @Sendable () async -> Void = {},
        onNewText: @escaping @Sendable (String) async -> Void = { _ in },
        profiles: ProfileRefresher? = nil,
        onAttachmentAcked: @escaping @Sendable () async -> Void = {}
    ) throws -> DeliveryCoordinator {
        let request = try socketBase.map { base in
            try MsgrClient(
                baseURL: base,
                credential: DeviceCredential(aci: bob.aci, deviceId: bob.deviceId, password: "pw-bob")
            ).webSocketRequest()
        }
        return DeliveryCoordinator(
            processor: bob.processor,
            messages: bob.messages,
            client: bob.server.client,
            makeSocket: { onEvent in
                request.map { request in
                    MessageSocket(
                        request: request,
                        sleep: { _ in try await Task.sleep(for: .milliseconds(50)) },
                        jitter: ReconnectBackoff.noJitter,
                        pingInterval: nil,
                        onEvent: onEvent
                    )
                }
            },
            clock: clock,
            afterDrain: afterDrain,
            onNewText: onNewText,
            profiles: profiles,
            onAttachmentAcked: onAttachmentAcked
        )
    }
}

/// A value guarded by a lock, shared with `@Sendable` callbacks.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Value

    init(_ value: Value) {
        current = value
    }

    var value: Value {
        lock.withLock { current }
    }

    func mutate(_ body: (inout Value) -> Void) {
        lock.withLock { body(&current) }
    }
}
