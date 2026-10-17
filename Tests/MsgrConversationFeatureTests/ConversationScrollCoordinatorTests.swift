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
