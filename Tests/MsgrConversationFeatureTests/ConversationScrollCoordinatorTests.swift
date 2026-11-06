import CoreGraphics
@testable import MsgrConversationFeature
import XCTest

/// MSGR-4.12-IOS: the coordinator hands each decided re-pin to the view as one request (`onFollow`), which the list
/// performs with its scroll position; nothing else reaches the view.
@MainActor
final class ConversationScrollCoordinatorTests: XCTestCase {
    private typealias Sample = ConversationScrollState.Sample

    func testAResizeAtTheNewestMessageRequestsOneFollow() {
        let coordinator = ConversationScrollCoordinator()
        var requests = 0
        coordinator.onFollow = { requests += 1 }
        coordinator.observe(Sample(viewportHeight: 644, distanceToBottom: 0))
        XCTAssertEqual(requests, 0, "the first sample never scrolls")
        coordinator.observe(Sample(viewportHeight: 343, distanceToBottom: 301))
        XCTAssertEqual(requests, 1)
        coordinator.observe(Sample(viewportHeight: 343, distanceToBottom: 0))
        XCTAssertEqual(requests, 1)
    }

    func testAReaderOfHistoryAndADragRequestNothing() {
        let coordinator = ConversationScrollCoordinator()
        var requests = 0
        coordinator.onFollow = { requests += 1 }
        coordinator.observe(Sample(viewportHeight: 644, distanceToBottom: 2400))
        coordinator.observe(Sample(viewportHeight: 343, distanceToBottom: 2700))
        coordinator.dragChanged(true)
        coordinator.observe(Sample(viewportHeight: 500, distanceToBottom: 2600))
        XCTAssertEqual(requests, 0)
        XCTAssertTrue(coordinator.isDragging)
    }

    /// MSGR-21.5-IOS: the pill hides when the reader comes back to the bottom — reported once per return (the
    /// false → true transition), never per sample, and never for a drag that stays in history.
    func testReachingTheBottomIsReportedOncePerReturn() {
        let coordinator = ConversationScrollCoordinator()
        var reached = 0
        coordinator.onReachedBottom = { reached += 1 }
        coordinator.observe(Sample(viewportHeight: 644, distanceToBottom: 0))
        coordinator.observe(Sample(viewportHeight: 644, distanceToBottom: 0))
        XCTAssertEqual(reached, 0, "a list that never left the bottom reports nothing")

        coordinator.dragChanged(true)
        coordinator.dragChanged(false, distanceToBottom: 2400)
        XCTAssertFalse(coordinator.isAtBottom)
        coordinator.dragChanged(true)
        coordinator.dragChanged(false, distanceToBottom: 1800)
        XCTAssertEqual(reached, 0, "a drag that stays in history reports nothing")

        coordinator.observe(Sample(viewportHeight: 644, distanceToBottom: 0))
        coordinator.observe(Sample(viewportHeight: 644, distanceToBottom: 0))
        XCTAssertTrue(coordinator.isAtBottom)
        XCTAssertEqual(reached, 1, "one report per return, not per sample")

        coordinator.dragChanged(true)
        coordinator.dragChanged(false, distanceToBottom: 900)
        coordinator.dragChanged(true)
        coordinator.dragChanged(false, distanceToBottom: 0)
        XCTAssertEqual(reached, 2, "a release at the bottom is a return too")
    }

    func testTheInitialRequestAndADraggedListNeverFollow() async {
        let coordinator = ConversationScrollCoordinator()
        let initial = await coordinator.shouldFollow(0)
        XCTAssertFalse(initial, "the view's follow task starts with request 0, which is no request")
        let first = await coordinator.shouldFollow(1)
        XCTAssertTrue(first)
        coordinator.dragChanged(true)
        let dragged = await coordinator.shouldFollow(2)
        XCTAssertFalse(dragged, "a finger on the list wins over a queued follow")
    }
}
