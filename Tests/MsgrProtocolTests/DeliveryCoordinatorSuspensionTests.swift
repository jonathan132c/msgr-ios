import Foundation
import GRDB
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

final class DeliveryCoordinatorSuspensionTests: XCTestCase {
    func testSuspendedCommitReleasesLockAndRedeliveryStoresExactlyOnce() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer {
            MsgrDatabase.resume()
            try? FileManager.default.removeItem(at: root)
        }
        let pair = try await DeliveryFixture.pair(in: root)
        let bob = pair.bob
        let envelopes = try await DeliveryFixture.envelopes(pair, ["redeliver after rollback"])
        let envelope = try XCTUnwrap(envelopes.first)
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page(envelopes, more: false))
        bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        let lockURL = root.appendingPathComponent("delivery.lock")
        let lock = CrossProcessLock(url: lockURL)
        let coordinator = DeliveryCoordinator(
            processor: bob.processor, messages: bob.messages, client: bob.server.client, envelopeLock: lock
        )
        let sessionsBefore = try sessions(bob.database)
        let observer = SuspendMessageCommit()
        bob.database.queue.add(transactionObserver: observer)

        do {
            try await coordinator.drain()
            XCTFail("suspended commit must fail")
        } catch {
            XCTAssertEqual(error, .storage)
        }
        XCTAssertTrue(observer.fired)
        XCTAssertFalse(lock.isHeld)
        XCTAssertTrue(DeliveryFixture.deletedGuids(bob).isEmpty)
        let contender = CrossProcessLock(url: lockURL)
        let acquired = await contender.acquire(timeout: .zero)
        XCTAssertTrue(acquired, "transaction failure must release the real flock immediately")
        contender.release()

        MsgrDatabase.resume()
        bob.database.queue.remove(transactionObserver: observer)
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages"), 0)
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM processed_envelopes"), 0)
        XCTAssertEqual(try sessions(bob.database), sessionsBefore)
        try await verifyRedelivery(pair, envelope: envelope, coordinator: coordinator)
        await coordinator.disconnect()
    }

    private func verifyRedelivery(
        _ pair: DeliveryPair,
        envelope: IncomingEnvelope,
        coordinator: DeliveryCoordinator
    ) async throws {
        let bob = pair.bob
        let redelivered = try await coordinator.drain()
        let duplicate = try await coordinator.drain()
        XCTAssertEqual(redelivered.newTexts.count, 1)
        XCTAssertTrue(duplicate.newTexts.isEmpty)
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages"), 1)
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM processed_envelopes"), 1)
        XCTAssertEqual(DeliveryFixture.deletedGuids(bob), [envelope.guid, envelope.guid])
        // A second new ciphertext still decrypts: rollback did not consume a prekey or advance the ratchet.
        let next = try await DeliveryFixture.envelopes(pair, ["session still usable"])
        let decision = try await coordinator.handle(XCTUnwrap(next.first))
        XCTAssertEqual(decision, .ack)
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages"), 2)
    }

    private func sessions(_ database: MsgrDatabase) throws -> [Data] {
        try database.queue.read { db in try Data.fetchAll(db, sql: "SELECT record FROM sessions ORDER BY address") }
    }
}

/// The suspension is posted as the message row is inserted, inside the real encrypted envelope transaction and before
/// its commit. (GRDB lets COMMIT through while suspended, since it releases the lock; what fails is the transaction's
/// next write, which GRDB answers with ROLLBACK and SQLITE_ABORT, or the insert itself when the interrupt lands.)
private final class SuspendMessageCommit: TransactionObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var interrupted = false
    var fired: Bool {
        lock.withLock { interrupted }
    }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        eventKind.tableName == "messages"
    }

    func databaseDidChange(with _: DatabaseEvent) {
        let first = lock.withLock {
            defer { interrupted = true }
            return !interrupted
        }
        if first {
            MsgrDatabase.suspend()
        }
    }

    func databaseWillCommit() {}
    func databaseDidCommit(_: Database) {}
    func databaseDidRollback(_: Database) {}
}
