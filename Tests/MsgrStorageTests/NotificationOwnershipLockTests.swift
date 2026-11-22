import Foundation
import MsgrStorage
import XCTest

/// MSGR-4.27-IOS: notification contention waits for ownership, but a stopped extension must be able to cancel it
/// without waiting for the other process's notification-center operation to return.
@MainActor
final class NotificationOwnershipLockTests: XCTestCase {
    func testCancellingANotificationWaitDoesNotRequireItsOwnerToRelease() async throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notifications.lock")
        let owner = CrossProcessLock(url: url)
        defer { owner.release() }
        let owned = await owner.acquire(timeout: .zero)
        XCTAssertTrue(owned)
        let contender = CrossProcessLock(url: url)
        defer { contender.release() }
        let started = expectation(description: "the notification ownership attempt started")
        let finished = expectation(description: "the cancelled ownership attempt finished")
        let waiting = Task {
            started.fulfill()
            let acquired = await contender.acquireForNotification()
            finished.fulfill()
            return acquired
        }
        await fulfillment(of: [started], timeout: 5)

        waiting.cancel()
        let result = await XCTWaiter().fulfillment(of: [finished], timeout: 5)
        // Release after observing cancellation, also unblocking the task if cancellation is ever broken.
        owner.release()
        let acquired = await waiting.value

        XCTAssertEqual(result, .completed, "cancelling the wait depended on the other process releasing ownership")
        XCTAssertFalse(acquired)
        XCTAssertFalse(contender.isHeld)
        let acquiredAfterCancellation = await contender.acquire(timeout: .zero)
        XCTAssertTrue(acquiredAfterCancellation, "a cancelled waiter leaked a descriptor or lock")
    }
}
