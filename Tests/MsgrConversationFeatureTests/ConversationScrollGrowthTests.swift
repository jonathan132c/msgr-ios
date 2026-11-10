@testable import MsgrConversationFeature
import XCTest

/// MSGR-21.2-IOS: a new row opening at the end of the list (its entrance's 0 → measured-height growth) goes through
/// `ConversationScrollState` like a viewport change — re-pinned only for a list at its newest message, never while the
/// finger is down — and outside an entrance a growing end of the messages is left alone, exactly as before.
final class ConversationScrollGrowthTests: XCTestCase {
    private static let viewport: CGFloat = 600

    private func sample(_ distance: CGFloat) -> ConversationScrollState.Sample {
        ConversationScrollState.Sample(viewportHeight: Self.viewport, distanceToBottom: distance)
    }

    private func atBottom(growing: Bool) -> ConversationScrollState {
        var state = ConversationScrollState(bottomTolerance: 44)
        _ = state.observe(sample(0))
        state.rowsGrowing(growing)
        return state
    }

    func testAnOpeningRowAtTheNewestMessageIsFollowed() {
        var state = atBottom(growing: true)
        XCTAssertEqual(state.observe(sample(12)), .followToBottom)
        XCTAssertTrue(state.isAtBottom, "the growth threw the list out of its newest message")
        XCTAssertEqual(state.observe(sample(30)), .followToBottom, "each frame of the growth re-pins")
        XCTAssertEqual(state.observe(sample(0)), .none, "the re-pinned list is at rest")
    }

    func testAnOpeningRowIsNeverFollowedWhileReadingHistory() {
        var state = ConversationScrollState(bottomTolerance: 44)
        _ = state.observe(sample(900))
        state.rowsGrowing(true)
        XCTAssertEqual(state.observe(sample(930)), .none)
        XCTAssertFalse(state.isAtBottom)
    }

    func testAnOpeningRowIsNeverFollowedUnderTheFinger() {
        var state = atBottom(growing: true)
        _ = state.dragChanged(true)
        XCTAssertEqual(state.observe(sample(20)), .none)
    }

    func testWithoutAnEntranceGrowthIsLeftAloneAsBefore() {
        var state = atBottom(growing: false)
        XCTAssertEqual(state.observe(sample(20)), .none, "a relayout outside an entrance started following")
        var stopped = atBottom(growing: true)
        stopped.rowsGrowing(false)
        XCTAssertEqual(stopped.observe(sample(20)), .none)
    }

    func testAShrinkingEndIsNotGrowth() {
        var state = atBottom(growing: true)
        _ = state.observe(sample(10))
        XCTAssertEqual(state.observe(sample(4)), .none, "the end moving up is no opening row")
    }

    @MainActor
    func testTheCoordinatorFollowsWhileAnyRowOpens() {
        let coordinator = ConversationScrollCoordinator()
        var follows = 0
        coordinator.onFollow = { follows += 1 }
        coordinator.observe(sample(0))
        coordinator.rowGrowth("d", growing: true)
        coordinator.rowGrowth("e", growing: true)
        coordinator.observe(sample(10))
        XCTAssertEqual(follows, 1)
        coordinator.rowGrowth("d", growing: false)
        coordinator.observe(sample(20))
        XCTAssertEqual(follows, 2, "one row still opening")
        coordinator.rowGrowth("e", growing: false)
        coordinator.observe(sample(30))
        XCTAssertEqual(follows, 2, "no row is opening")
    }
}
