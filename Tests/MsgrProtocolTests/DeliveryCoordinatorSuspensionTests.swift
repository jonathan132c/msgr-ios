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

    // MARK: - MSGR-24.3-IOS: background protection never ends while an envelope holds the delivery lock

    /// Task expiry (the scene lease's `stop`): the lifecycle suspends and ends the task as soon as this returns, so it
    /// must not return while the envelope in hand still holds the App Group flock (RunningBoard's `0xdead10cc`).
    func testExpiryWaitsForTheEnvelopeInHandToReleaseTheDeliveryLock() async throws {
        try await assertProtectionOutlivesParkedEnvelope { coordinator in
            await coordinator.stopBackgroundWork()
        }
    }

    /// Explicit grace completion (the scene lease's `close` answering true): the same rule on the other order.
    func testGraceCompletionWaitsForTheEnvelopeInHandToReleaseTheDeliveryLock() async throws {
        try await assertProtectionOutlivesParkedEnvelope { coordinator in
            let elapsed = await coordinator.enterBackground(sleep: { _ in })
            XCTAssertTrue(elapsed, "an uninterrupted grace still reports completion")
        }
    }

    /// A push wake's expiry (`DeliveryModel.stopProtectedPushDrain`): the same rule for the wake's lease. Before
    /// MSGR-24.3-IOS that path called `stopDrain()`, which returns at once with the envelope still in hand.
    func testPushWakeExpiryWaitsForTheEnvelopeInHandToReleaseTheDeliveryLock() async throws {
        try await assertProtectionOutlivesParkedEnvelope { coordinator in
            await coordinator.stopDrainForSuspension()
        }
    }

    /// A wedged holder cannot keep an expiring task open: the expiry wait ends at `expirySettleBudget`, which defaults
    /// to far less than the grace's settle budget.
    func testExpiryWaitForAHolderIsBoundedByTheExpiryBudget() async throws {
        XCTAssertLessThanOrEqual(DeliveryCoordinator.suspensionExpiryBudget, .seconds(1))
        let fixture = try await parkedFixture(expirySettleBudget: .milliseconds(100))
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let ended = expectation(description: "expiry returned at its budget while the holder stayed wedged")
        let ending = Task {
            await fixture.coordinator.stopBackgroundWork()
            ended.fulfill()
        }
        await fulfillment(of: [ended], timeout: 5)
        XCTAssertFalse(fixture.commit.isFinished)
        XCTAssertTrue(fixture.lock.isHeld, "the bound, not a release, ended the wait")
        fixture.commit.finish()
        await ending.value
        _ = await fixture.draining.value
        XCTAssertFalse(fixture.lock.isHeld)
    }

    private struct ParkedFixture {
        let root: URL
        let bob: MessagingParty
        let lock: CrossProcessLock
        let commit: ParkingCommit
        let coordinator: DeliveryCoordinator
        let draining: Task<DrainResult?, Never>
    }

    /// One drained envelope parked inside its commit (`commit.parked` fulfilled), so it holds the real delivery flock
    /// until `commit.finish()` — as a slow decrypt and commit would.
    private func parkedFixture(expirySettleBudget: Duration) async throws -> ParkedFixture {
        let root = try ProtocolFixture.tempDirectory()
        let pair = try await DeliveryFixture.pair(in: root)
        let bob = pair.bob
        let envelopes = try await DeliveryFixture.envelopes(pair, ["in hand at suspension"])
        let envelope = try XCTUnwrap(envelopes.first)
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([envelope], more: false))
        bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        let lock = CrossProcessLock(url: root.appendingPathComponent("delivery.lock"))
        let commit = ParkingCommit()
        bob.database.queue.add(transactionObserver: commit)
        let coordinator = DeliveryCoordinator(
            processor: bob.processor, messages: bob.messages, client: bob.server.client, envelopeLock: lock,
            expirySettleBudget: expirySettleBudget
        )
        let draining = Task { try? await coordinator.drain() }
        await fulfillment(of: [commit.parked], timeout: 30)
        return ParkedFixture(
            root: root, bob: bob, lock: lock, commit: commit, coordinator: coordinator, draining: draining
        )
    }

    /// A frame the stopped socket had already read when protection ended is refused (left queued, never acked)
    /// without touching the lock; the next drain (a push wake's) and the next foreground process again.
    func testQuiescedCoordinatorRefusesLateEnvelopesUntilTheNextDrainOrForeground() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pair = try await DeliveryFixture.pair(in: root)
        let bob = pair.bob
        let envelopes = try await DeliveryFixture.envelopes(pair, ["read before the stop", "after the foreground"])
        let late = try XCTUnwrap(envelopes.first)
        let next = try XCTUnwrap(envelopes.last)
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([late], more: false))
        bob.server.on(DeliveryFixture.delete(late.guid), ProtocolFixture.accepted)
        let lock = CrossProcessLock(url: root.appendingPathComponent("delivery.lock"))
        let coordinator = DeliveryCoordinator(
            processor: bob.processor, messages: bob.messages, client: bob.server.client, envelopeLock: lock
        )

        await coordinator.stopBackgroundWork()
        let refused = await coordinator.handle(late)
        XCTAssertEqual(refused, .retryLater)
        XCTAssertFalse(lock.isHeld)
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages"), 0)

        let woken = try await coordinator.drain()
        XCTAssertEqual(woken.newTexts.count, 1, "a new drain carries its own protection")

        await coordinator.stopBackgroundWork()
        await coordinator.enterForeground()
        let decision = await coordinator.handle(next)
        XCTAssertEqual(decision, .ack)
        // Join the foreground's own drain (a duplicate of the first page) before reading the lock.
        _ = try await coordinator.drain()
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages"), 2)
        XCTAssertFalse(lock.isHeld)
        await coordinator.disconnect()
    }

    /// Parks one drained envelope while it holds the delivery lock, runs `end` (what ends background protection),
    /// and asserts `end` could not return until the lock was released — and that the envelope still committed.
    private func assertProtectionOutlivesParkedEnvelope(
        _ end: @escaping @Sendable (DeliveryCoordinator) async -> Void
    ) async throws {
        // A long expiry budget, so only the release (never the bound) can end the wait within this test.
        let fixture = try await parkedFixture(expirySettleBudget: .seconds(60))
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let commit = fixture.commit
        let lock = fixture.lock
        let coordinator = fixture.coordinator

        let endedEarly = expectation(description: "protection ended while the envelope held the delivery lock")
        endedEarly.isInverted = true
        let heldAtEnd = Locked<Bool?>(nil)
        let ending = Task {
            await end(coordinator)
            heldAtEnd.mutate { $0 = lock.isHeld }
            if !commit.isFinished {
                endedEarly.fulfill()
            }
        }
        await fulfillment(of: [endedEarly], timeout: 0.5)
        commit.finish()
        await ending.value
        _ = await fixture.draining.value
        fixture.bob.database.queue.remove(transactionObserver: commit)
        XCTAssertEqual(heldAtEnd.value, false, "the delivery lock must be released before protection ends")
        XCTAssertEqual(try ProtocolFixture.rows(fixture.bob.database, "SELECT count(*) FROM messages"), 1)
    }
}

/// Parks the envelope's real transaction as its message row is inserted (on GRDB's writer, under the real delivery
/// flock, as a slow decrypt and commit would) until `finish`, so a test can end background protection while the lock
/// is held.
final class ParkingCommit: TransactionObserver, @unchecked Sendable {
    let parked = XCTestExpectation(description: "an envelope holds the delivery lock inside its commit")
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var started = false
    private var finished = false

    var isFinished: Bool {
        lock.withLock { finished }
    }

    func finish() {
        let wake = lock.withLock {
            defer { finished = true }
            return !finished
        }
        if wake {
            gate.signal()
        }
    }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        eventKind.tableName == "messages"
    }

    func databaseDidChange(with _: DatabaseEvent) {
        let first = lock.withLock {
            defer { started = true }
            return !started
        }
        guard first else { return }
        parked.fulfill()
        gate.wait()
    }

    func databaseWillCommit() {}
    func databaseDidCommit(_: Database) {}
    func databaseDidRollback(_: Database) {}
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
