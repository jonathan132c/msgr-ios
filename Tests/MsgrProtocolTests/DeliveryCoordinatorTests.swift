import Foundation
import GRDB
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-4.7-IOS live delivery over the websocket: Alice (MessagingFixture) encrypts real texts to Bob, and Bob's
/// `DeliveryCoordinator` receives them over a real `URLSessionWebSocketTask` (`FakeWebSocketServer` on 127.0.0.1) next
/// to the `GET /messages` pull path (`RouteStubURLProtocol`), into Bob's encrypted database. Every wait is on a signal
/// (an ack frame, the `afterDrain` hook), never a sleep.
final class DeliveryCoordinatorTests: XCTestCase {
    private var directory: URL?
    private var server: FakeWebSocketServer?
    private var coordinator: DeliveryCoordinator?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDown() async throws {
        await coordinator?.disconnect()
        coordinator = nil
        server?.stop()
        server = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Keeps `coordinator` for tearDown, which disconnects it.
    private func track(_ coordinator: DeliveryCoordinator) -> DeliveryCoordinator {
        self.coordinator = coordinator
        return coordinator
    }

    private func startServer(
        onConnect: @escaping @Sendable (FakeWebSocketServer.Connection) -> Void,
        onText: @escaping @Sendable (FakeWebSocketServer.Connection, String) -> Void
    ) async throws -> URL {
        let server = try FakeWebSocketServer(onConnect: onConnect, onText: onText)
        self.server = server
        return try await server.start()
    }

    // MARK: - AC1: socket frames acked in order, each after its row committed

    func testSocketAcksEachFrameInOrderAfterItsRowCommits() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let sent = try await DeliveryFixture.envelopes(pair, ["one", "two", "three"])
        let frames = try sent.map(DeliveryFixture.frame)
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([], more: false))
        let observed = Locked<[(guid: String, rowExists: Bool)]>([])
        let acked = expectation(description: "three acks")
        acked.expectedFulfillmentCount = 3
        let database = bob.database
        let base = try await startServer(
            onConnect: { connection in frames.forEach { connection.send(text: $0) } },
            onText: { _, text in
                guard let guid = DeliveryFixture.ackedGuid(text) else { return }
                // Read at the moment the ack arrives: the row must already be committed.
                let exists = (try? database.queue.read { db in
                    try Bool.fetchOne(
                        db,
                        sql: "SELECT EXISTS (SELECT 1 FROM messages WHERE guid = ?)",
                        arguments: [guid]
                    )
                }) ?? false
                observed.mutate { $0.append((guid, exists)) }
                acked.fulfill()
            }
        )
        let coordinator = try track(DeliveryFixture.coordinator(bob, socketBase: base))

        await coordinator.connect()
        await fulfillment(of: [acked], timeout: 20)

        let acks = observed.value
        XCTAssertEqual(acks.map(\.guid), sent.map(\.guid), "acks arrive in frame order")
        XCTAssertEqual(acks.map(\.rowExists), [true, true, true], "an ack arrived before its row existed")
        XCTAssertEqual(try DeliveryFixture.guidsInInsertOrder(bob.database), sent.map(\.guid))
    }

    // MARK: - AC4: one guid from both paths

    func testTheSameGuidFromSocketAndPullStoresOneRowAndIsAckedAndDeleted() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let envelopeBatch = try await DeliveryFixture.envelopes(pair, ["both"])
        let envelope = try XCTUnwrap(envelopeBatch.first)
        let frame = try DeliveryFixture.frame(envelope)
        try bob.server.on(
            DeliveryFixture.getMessages,
            DeliveryFixture.page([envelope], more: false),
            DeliveryFixture.page([], more: false)
        )
        bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        let acked = expectation(description: "socket ack")
        let drained = expectation(description: "drain finished")
        drained.assertForOverFulfill = false
        let base = try await startServer(
            onConnect: { connection in connection.send(text: frame) },
            onText: { _, text in
                if DeliveryFixture.ackedGuid(text) == envelope.guid {
                    acked.fulfill()
                }
            }
        )
        let coordinator = try track(DeliveryFixture.coordinator(
            bob,
            socketBase: base,
            afterDrain: { drained.fulfill() }
        ))

        await coordinator.connect()
        await fulfillment(of: [acked, drained], timeout: 20)

        XCTAssertEqual(
            try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages WHERE guid = ?", [envelope.guid]),
            1
        )
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages"), 1)
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM processed_envelopes"), 1)
        XCTAssertEqual(DeliveryFixture.deletedGuids(bob), [envelope.guid], "the pulled copy was deleted once")
        XCTAssertEqual(
            server?.receivedTexts.compactMap(DeliveryFixture.ackedGuid),
            [envelope.guid],
            "the socket copy was acked once"
        )
        XCTAssertEqual(
            bob.server.requests(bob.putMessages(to: pair.alice.aci)).count,
            1,
            "decrypted (and receipted) once"
        )
    }

    func testAGuidPulledFirstIsStillAckedWhenTheSocketDeliversItLater() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let envelopeBatch = try await DeliveryFixture.envelopes(pair, ["pulled first"])
        let envelope = try XCTUnwrap(envelopeBatch.first)
        let frame = try DeliveryFixture.frame(envelope)
        try bob.server.on(
            DeliveryFixture.getMessages,
            DeliveryFixture.page([envelope], more: false),
            DeliveryFixture.page([], more: false)
        )
        bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        let acked = expectation(description: "socket ack")
        let base = try await startServer(
            onConnect: { connection in connection.send(text: frame) },
            onText: { _, text in
                if DeliveryFixture.ackedGuid(text) == envelope.guid {
                    acked.fulfill()
                }
            }
        )
        let coordinator = try track(DeliveryFixture.coordinator(bob, socketBase: base))

        try await coordinator.drain()
        XCTAssertEqual(DeliveryFixture.deletedGuids(bob), [envelope.guid])
        await coordinator.connect()
        await fulfillment(of: [acked], timeout: 20)

        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages"), 1)
    }
}
