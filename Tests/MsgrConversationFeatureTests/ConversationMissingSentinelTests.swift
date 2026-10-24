import CoreGraphics
@testable import MsgrConversationFeature
import XCTest

@MainActor
final class ConversationMissingSentinelTests: XCTestCase {
    private typealias Projection = ConversationSentinelProjection

    func testARealResizeReachesTheCoordinatorDespiteConsecutiveNilSampleDeduplication() {
        let coordinator = ConversationScrollCoordinator()
        let delivery = ConversationSentinelDelivery()
        var requests = 0
        coordinator.onFollow = { requests += 1 }
        delivery.deliver(present(coordinator, height: 646, distance: -12.6667), to: coordinator)
        let last = coordinator.state.last
        delivery.deliver(missing(coordinator, height: 646), to: coordinator)
        let resized = missing(coordinator, height: 293)
        XCTAssertNil(resized.sample)
        delivery.deliver(resized, to: coordinator)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(coordinator.state.last, last, "only a real sentinel may replace its measured distance")
        delivery.deliver(resized, to: coordinator)
        XCTAssertEqual(requests, 1)
        delivery.deliver(missing(coordinator, height: 280), to: coordinator)
        XCTAssertEqual(requests, 2)
    }

    func testSuppressedHistoryAndDragHeightsCannotCauseADelayedFollow() {
        for history in [false, true] {
            let coordinator = ConversationScrollCoordinator()
            let delivery = ConversationSentinelDelivery()
            var requests = 0
            coordinator.onFollow = { requests += 1 }
            delivery.deliver(present(coordinator, height: 646, distance: history ? 200 : 0), to: coordinator)
            if !history {
                coordinator.dragChanged(true)
            }
            delivery.deliver(missing(coordinator, height: 293), to: coordinator)
            XCTAssertEqual(requests, 0)
            if history {
                coordinator.dragChanged(true)
            }
            coordinator.dragChanged(false, distanceToBottom: 0)
            delivery.deliver(missing(coordinator, height: 293), to: coordinator)
            XCTAssertEqual(requests, 0, "the same height was already observed while following was suppressed")
            delivery.deliver(missing(coordinator, height: 280), to: coordinator)
            XCTAssertEqual(requests, 1)
        }
    }

    func testInteractiveHideRecordsItsHeightWithoutAnExtraFollowAfterTheExistingHideAction() {
        let coordinator = ConversationScrollCoordinator()
        let delivery = ConversationSentinelDelivery()
        var requests = 0
        coordinator.onFollow = { requests += 1 }
        delivery.deliver(present(coordinator, height: 293, distance: 0), to: coordinator)
        coordinator.dragChanged(true)
        coordinator.keyboardWillChange(showing: false)
        delivery.deliver(missing(coordinator, height: 646), to: coordinator)
        XCTAssertEqual(requests, 0)
        coordinator.dragChanged(false, distanceToBottom: 100)
        coordinator.keyboardDidHide()
        XCTAssertEqual(requests, 1)
        delivery.deliver(missing(coordinator, height: 646), to: coordinator)
        XCTAssertEqual(requests, 1)
    }

    func testUnknownForeignDuplicateAndInvalidProjectionsCannotRequestFollowing() {
        let coordinator = ConversationScrollCoordinator()
        let delivery = ConversationSentinelDelivery()
        var requests = 0
        coordinator.onFollow = { requests += 1 }
        delivery.deliver(missing(coordinator, height: 646), to: coordinator)
        delivery.deliver(missing(coordinator, height: 293), to: coordinator)
        XCTAssertNil(coordinator.state.last)
        XCTAssertEqual(requests, 0)
        delivery.deliver(present(coordinator, height: 646, distance: 0), to: coordinator)
        let other = ConversationScrollCoordinator()
        delivery.deliver(missing(other, height: 293), to: coordinator)
        for state: Projection.State in [.foreign, .duplicate] {
            delivery.deliver(Projection(
                owner: ObjectIdentifier(coordinator),
                viewport: CGRect(x: 0, y: 0, width: 402, height: 293),
                sentinel: nil,
                state: state
            ), to: coordinator)
        }
        for rect in [
            CGRect.zero,
            CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 293),
            CGRect(x: 0, y: 0, width: 402, height: CGFloat.nan),
        ] {
            let invalid = Projection(
                owner: ObjectIdentifier(coordinator),
                viewport: rect,
                sentinel: nil,
                state: .missing
            )
            XCTAssertNil(invalid.missingViewportHeight)
            delivery.deliver(invalid, to: coordinator)
        }
        let malformed = Projection(
            owner: ObjectIdentifier(coordinator),
            viewport: CGRect(x: 0, y: 0, width: 402, height: 293),
            sentinel: CGRect(x: 0, y: 0, width: 1, height: 1),
            state: .missing
        )
        XCTAssertNil(malformed.missingViewportHeight)
        delivery.deliver(malformed, to: coordinator)
        XCTAssertEqual(requests, 0)
    }

    private func missing(_ owner: ConversationScrollCoordinator, height: CGFloat) -> Projection {
        Projection(
            owner: ObjectIdentifier(owner),
            viewport: CGRect(x: 0, y: 0, width: 402, height: height),
            sentinel: nil,
            state: .missing
        )
    }

    private func present(_ owner: ConversationScrollCoordinator, height: CGFloat, distance: CGFloat) -> Projection {
        Projection(
            owner: ObjectIdentifier(owner),
            viewport: CGRect(x: 0, y: 0, width: 402, height: height),
            sentinel: CGRect(x: 16, y: height + distance - 1, width: 370, height: 1),
            state: .present
        )
    }
}
