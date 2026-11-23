import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-24.3-IOS: a task's expiry runs in the expiration handler, where iOS kills an app that does not end the task
/// soon, so it never waits for an envelope that only polls the delivery lock (`LOCK_NB`, holding nothing).
final class DeliveryCoordinatorExpiryTests: XCTestCase {
    /// Task expiry while the envelope in hand is still polling a lock another process holds: the stop returns at
    /// once, and the envelope, refused once the lock is finally won, is left for redelivery without decrypting.
    func testExpiryDoesNotWaitForAnEnvelopeStillWaitingForTheDeliveryLock() async throws {
        let fixture = try await contendedFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let ended = expectation(description: "expiry returned while the envelope only waited for the lock")
        let ending = Task {
            await fixture.coordinator.stopBackgroundWork()
            ended.fulfill()
        }
        await fulfillment(of: [ended], timeout: 5)
        fixture.lock.finish()
        await ending.value
        _ = await fixture.draining.value
        XCTAssertFalse(fixture.lock.isHeld, "a lock won after expiry is released at once")
        XCTAssertEqual(try ProtocolFixture.rows(fixture.bob.database, "SELECT count(*) FROM messages"), 0)
    }

    /// A push wake's expiry while the drained envelope is still polling the lock: the stop returns at once (nothing
    /// is held), and the envelope, which the scene's grace may still cover, is processed when it wins the lock.
    func testPushWakeExpiryDoesNotWaitForAnEnvelopeStillWaitingForTheDeliveryLock() async throws {
        let fixture = try await contendedFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let ended = expectation(description: "wake expiry returned while the envelope only waited for the lock")
        let ending = Task {
            await fixture.coordinator.stopDrainForSuspension()
            ended.fulfill()
        }
        await fulfillment(of: [ended], timeout: 5)
        fixture.lock.finish()
        await ending.value
        _ = await fixture.draining.value
        XCTAssertFalse(fixture.lock.isHeld)
        XCTAssertEqual(try ProtocolFixture.rows(fixture.bob.database, "SELECT count(*) FROM messages"), 1)
    }

    private struct ContendedFixture {
        let root: URL
        let bob: MessagingParty
        let lock: ContendedDeliveryLock
        let coordinator: DeliveryCoordinator
        let draining: Task<DrainResult?, Never>
    }

    /// One drained envelope polling a lock held elsewhere (`lock.waiting` fulfilled) until `lock.finish()`.
    private func contendedFixture() async throws -> ContendedFixture {
        let root = try ProtocolFixture.tempDirectory()
        let pair = try await DeliveryFixture.pair(in: root)
        let bob = pair.bob
        let envelopes = try await DeliveryFixture.envelopes(pair, ["waiting for the lock at expiry"])
        let envelope = try XCTUnwrap(envelopes.first)
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([envelope], more: false))
        bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        let lock = ContendedDeliveryLock()
        let coordinator = DeliveryCoordinator(
            processor: bob.processor, messages: bob.messages, client: bob.server.client, envelopeLock: lock
        )
        let draining = Task { try? await coordinator.drain() }
        await fulfillment(of: [lock.waiting], timeout: 30)
        return ContendedFixture(root: root, bob: bob, lock: lock, coordinator: coordinator, draining: draining)
    }
}

/// A delivery lock another process holds: `acquire` polls (holding nothing, like the real `LOCK_NB` loop) until
/// `finish`, then wins it. `release` frees it like the real flock.
final class ContendedDeliveryLock: DeliveryLocking, @unchecked Sendable {
    let waiting = XCTestExpectation(description: "an envelope waits for the delivery lock")
    private let lock = NSLock()
    private var held = false
    private var finished = false
    private var continuation: CheckedContinuation<Void, Never>?

    init() {
        waiting.assertForOverFulfill = false
    }

    var isHeld: Bool {
        lock.withLock { held }
    }

    func acquire(timeout _: Duration) async -> Bool {
        await withCheckedContinuation { continuation in
            let go = lock.withLock {
                if finished {
                    return true
                }
                self.continuation = continuation
                return false
            }
            if go {
                continuation.resume()
            }
            waiting.fulfill()
        }
        lock.withLock { held = true }
        return true
    }

    func release() {
        lock.withLock { held = false }
    }

    func finish() {
        let pending = lock.withLock {
            finished = true
            defer { continuation = nil }
            return continuation
        }
        pending?.resume()
    }
}
