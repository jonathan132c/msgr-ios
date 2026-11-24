import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-24.3-IOS's two-level refusal: the scene grace's elapse ends only what the scene protects (the socket and a
/// drain the scene itself started), never a push wake's drain running under its own lease; a task's expiry ends all.
final class DeliveryCoordinatorWakeGraceTests: XCTestCase {
    private struct WakeFixture {
        let root: URL
        let bob: MessagingParty
        let envelopes: [IncomingEnvelope]
        let lock: CrossProcessLock
        let commit: ParkingCommit
        let coordinator: DeliveryCoordinator
    }

    /// A push wake's budgeted drain over two envelopes, the first parked inside its commit holding the delivery lock.
    private func wakeFixture() async throws -> (WakeFixture, Task<DrainResult, Error>) {
        let root = try ProtocolFixture.tempDirectory()
        let pair = try await DeliveryFixture.pair(in: root)
        let bob = pair.bob
        let envelopes = try await DeliveryFixture.envelopes(pair, ["in hand as the grace ends", "after the grace"])
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page(envelopes, more: false))
        for envelope in envelopes {
            bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        }
        let lock = CrossProcessLock(url: root.appendingPathComponent("delivery.lock"))
        let commit = ParkingCommit()
        bob.database.queue.add(transactionObserver: commit)
        let coordinator = DeliveryCoordinator(
            processor: bob.processor, messages: bob.messages, client: bob.server.client, envelopeLock: lock,
            expirySettleBudget: .seconds(60)
        )
        let wake = Task { try await coordinator.drain(budget: .seconds(60)) }
        await fulfillment(of: [commit.parked], timeout: 30)
        let fixture = WakeFixture(
            root: root, bob: bob, envelopes: envelopes, lock: lock, commit: commit, coordinator: coordinator
        )
        return (fixture, wake)
    }

    /// Waits (bounded) until a stop is waiting for the envelope in hand — the signal that it ran its refusal step.
    private func waitForIdleWaiter(_ coordinator: DeliveryCoordinator) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while await coordinator.suspension.idleWaiters.isEmpty {
            guard ContinuousClock.now < deadline else {
                return XCTFail("no stop began waiting for the envelope in hand within 10 s")
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The grace elapses while a push wake's drain holds an envelope: the wake's drain carries on under its own
    /// protection — every envelope processed and acked, the drain complete — instead of being cut short and refused.
    func testGraceElapseLeavesAPushWakeDrainRunning() async throws {
        let (fixture, wake) = try await wakeFixture()
        defer {
            fixture.bob.database.queue.remove(transactionObserver: fixture.commit)
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let grace = Task { await fixture.coordinator.enterBackground(sleep: { _ in }) }
        try await waitForIdleWaiter(fixture.coordinator)
        fixture.commit.finish()

        let result = try await wake.value
        let elapsed = await grace.value
        XCTAssertTrue(elapsed, "the grace still completes once the envelope in hand finished")
        XCTAssertTrue(result.completed, "the grace's elapse must not cut a push wake's drain short")
        XCTAssertEqual(result.newTexts.count, 2)
        XCTAssertEqual(Set(DeliveryFixture.deletedGuids(fixture.bob)), Set(fixture.envelopes.map(\.guid)))
        XCTAssertEqual(try ProtocolFixture.rows(fixture.bob.database, "SELECT count(*) FROM messages"), 2)
        XCTAssertFalse(fixture.lock.isHeld)
        await fixture.coordinator.disconnect()
    }

    /// A socket frame read before the grace's stop and arriving after it is refused unacked without touching the
    /// lock, until the next foreground — the grace's elapse still ends the socket's protection.
    func testSocketFrameAfterTheGraceElapsedIsRefusedUntilForeground() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pair = try await DeliveryFixture.pair(in: root)
        let bob = pair.bob
        let envelopes = try await DeliveryFixture.envelopes(pair, ["late socket frame"])
        let late = try XCTUnwrap(envelopes.first)
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([], more: false))
        let lock = CrossProcessLock(url: root.appendingPathComponent("delivery.lock"))
        let coordinator = DeliveryCoordinator(
            processor: bob.processor, messages: bob.messages, client: bob.server.client, envelopeLock: lock
        )

        let elapsed = await coordinator.enterBackground(sleep: { _ in })
        XCTAssertTrue(elapsed)
        let refused = await coordinator.handle(late)
        XCTAssertEqual(refused, .retryLater)
        XCTAssertFalse(lock.isHeld)
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages"), 0)

        await coordinator.enterForeground()
        let decision = await coordinator.handle(late)
        XCTAssertEqual(decision, .ack)
        _ = try await coordinator.drain()
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages"), 1)
        await coordinator.disconnect()
    }

    /// A task's expiry ends ALL protection: the same wake drain is stopped after the envelope in hand and the rest
    /// is left queued (unacked) for the next drain.
    func testExpiryDuringAPushWakeDrainStopsAndRefusesIt() async throws {
        let (fixture, wake) = try await wakeFixture()
        defer {
            fixture.bob.database.queue.remove(transactionObserver: fixture.commit)
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let expiry = Task { await fixture.coordinator.stopBackgroundWork() }
        try await waitForIdleWaiter(fixture.coordinator)
        fixture.commit.finish()

        await expiry.value
        let result = try await wake.value
        XCTAssertFalse(result.completed)
        XCTAssertEqual(result.newTexts.count, 1)
        XCTAssertEqual(DeliveryFixture.deletedGuids(fixture.bob), [fixture.envelopes[0].guid])
        XCTAssertEqual(try ProtocolFixture.rows(fixture.bob.database, "SELECT count(*) FROM messages"), 1)
        XCTAssertFalse(fixture.lock.isHeld)
    }
}
