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

    /// A loaded simulator lays out the growth faster than the re-pin scrolls: a sample between two growth frames reads
    /// the end still above the tolerance but closer than before. That lag is not the reader leaving the newest message,
    /// so the rest of the growth is still followed (red before the fix: the lagging sample cleared `isAtBottom`).
    func testALaggingSampleDuringTheGrowthKeepsFollowing() {
        var state = atBottom(growing: true)
        XCTAssertEqual(state.observe(sample(40)), .followToBottom)
        XCTAssertEqual(state.observe(sample(60)), .followToBottom)
        XCTAssertEqual(state.observe(sample(50)), .none, "a re-pin catching up is no growth")
        XCTAssertTrue(state.isAtBottom, "a re-pin lagging behind the growth threw the list out of its newest message")
        XCTAssertEqual(state.observe(sample(90)), .followToBottom, "the rest of the growth was left under the composer")
    }

    /// The growth's last frames can land after the last re-pin scrolled: once no row opens, a list that was at its
    /// newest message settles onto it once more, whatever the frame timing was.
    func testTheEndOfTheGrowthSettlesAListAtTheNewestMessage() {
        var state = atBottom(growing: true)
        _ = state.observe(sample(70))
        _ = state.observe(sample(55))
        XCTAssertEqual(state.rowsGrowing(false), .followToBottom)
        XCTAssertTrue(state.isAtBottom)
        var settled = atBottom(growing: true)
        _ = settled.observe(sample(0.2))
        XCTAssertEqual(settled.rowsGrowing(false), .none, "a list already at its end needs no settle")
    }

    func testTheEndOfTheGrowthNeverMovesAReaderOfHistoryOrAFinger() {
        var history = ConversationScrollState(bottomTolerance: 44)
        _ = history.observe(sample(900))
        history.rowsGrowing(true)
        _ = history.observe(sample(930))
        XCTAssertEqual(history.rowsGrowing(false), .none)
        var dragged = atBottom(growing: true)
        _ = dragged.observe(sample(30))
        _ = dragged.dragChanged(true)
        _ = dragged.observe(sample(200))
        XCTAssertFalse(dragged.isAtBottom, "a real drag still decides during the growth")
        XCTAssertEqual(dragged.rowsGrowing(false), .none)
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
        coordinator.followFinished()
        coordinator.rowGrowth("d", growing: false)
        coordinator.observe(sample(20))
        XCTAssertEqual(follows, 2, "one row still opening")
        coordinator.followFinished()
        coordinator.rowGrowth("e", growing: false)
        XCTAssertEqual(follows, 3, "the last row to stop opening settles the list at its newest message")
        coordinator.followFinished()
        coordinator.observe(sample(30))
        XCTAssertEqual(follows, 3, "no row is opening")
    }

    /// Each follow request restarts the view's follow task, so a request per growth frame cancelled every earlier one
    /// between its row-id and its sentinel scroll. A growth frame's follow waits for the pending one to scroll; the
    /// end of the growth still settles the list even while one is pending.
    @MainActor
    func testGrowthFollowsCoalesceUntilThePendingFollowHasScrolled() {
        let coordinator = ConversationScrollCoordinator()
        var follows = 0
        coordinator.onFollow = { follows += 1 }
        coordinator.observe(sample(0))
        coordinator.rowGrowth("d", growing: true)
        coordinator.observe(sample(10))
        coordinator.observe(sample(20))
        coordinator.observe(sample(30))
        XCTAssertEqual(follows, 1, "a growth frame replaced a follow that had not scrolled yet")
        coordinator.followFinished()
        coordinator.observe(sample(40))
        XCTAssertEqual(follows, 2, "the growth after the follow scrolled was left unfollowed")
        coordinator.rowGrowth("d", growing: false)
        XCTAssertEqual(follows, 3, "the end of the growth must settle the list even with a follow pending")
    }

    /// Outside a growth nothing coalesces: every keyboard frame still asks for its own re-pin, as before.
    @MainActor
    func testResizeFollowsOutsideAGrowthAreNotCoalesced() {
        let coordinator = ConversationScrollCoordinator()
        var follows = 0
        coordinator.onFollow = { follows += 1 }
        coordinator.observe(ConversationScrollState.Sample(viewportHeight: 600, distanceToBottom: 0))
        coordinator.observe(ConversationScrollState.Sample(viewportHeight: 500, distanceToBottom: 100))
        coordinator.observe(ConversationScrollState.Sample(viewportHeight: 400, distanceToBottom: 200))
        XCTAssertEqual(follows, 2)
    }
}
