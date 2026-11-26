@testable import MsgrConversationFeature
import XCTest

/// MSGR-4.30-IOS: the typing row appearing under the newest message grows the list's content without a resize or an
/// entrance, which `observe(_:)` deliberately leaves alone (ConversationScrollGrowthTests), so the row's bottom was
/// left below the list's visible edge, cut off above the composer. `trailingRowChanged()` re-pins a list at its newest
/// message for it — never a reader of history, never under a finger or while a drag's keyboard dismissal plays out.
@MainActor
final class ConversationTypingFollowTests: XCTestCase {
    private func sample(_ distance: CGFloat) -> ConversationScrollState.Sample {
        ConversationScrollState.Sample(viewportHeight: 600, distanceToBottom: distance)
    }

    func testAtTheNewestMessageTheTypingRowIsFollowed() {
        var state = ConversationScrollState(bottomTolerance: 44)
        _ = state.observe(sample(-12))
        XCTAssertEqual(state.trailingRowChanged(), .followToBottom)
        // The row's growth itself (+27 pt) is still no reason for `observe` to follow: only the explicit signal is.
        XCTAssertEqual(state.observe(sample(15)), .none)
        XCTAssertTrue(state.isAtBottom)
    }

    /// The signal arrives before the row is laid out, so the first follow can land on the pre-row layout (measured at
    /// AccessibilityL on iOS 17.5): the row's own measurement keeps re-pinning while it is cut, and closes the follow
    /// once it is whole.
    func testTheRowsMeasuredOverhangRepinsUntilTheRowIsWhole() {
        var state = ConversationScrollState(bottomTolerance: 44)
        _ = state.observe(sample(0))
        XCTAssertEqual(state.trailingRowChanged(), .followToBottom)
        // The end moved past the tolerance (10 pt gap + a 31 pt row + the sentinel's gap) before the follow landed.
        XCTAssertEqual(state.observe(sample(52)), .none)
        XCTAssertTrue(state.isAtBottom, "the row's follow is catching up, not the reader leaving")
        XCTAssertEqual(state.trailingRowMeasured(overhang: 41), .followToBottom)
        XCTAssertEqual(state.trailingRowMeasured(overhang: 0), .none)
        XCTAssertFalse(state.followsTrailingRow)
        // Once whole, a later measurement (the receive fade, a relayout) moves nothing.
        XCTAssertEqual(state.trailingRowMeasured(overhang: 20), .none)
    }

    /// A re-pin that leaves the row's measurement where it was means the scroll stopped moving it: the follow closes,
    /// so a later pan-less scroll is never pulled back for it.
    func testAnUnchangedOverhangClosesTheFollow() {
        var state = ConversationScrollState(bottomTolerance: 44)
        _ = state.observe(sample(0))
        _ = state.trailingRowChanged()
        XCTAssertEqual(state.trailingRowMeasured(overhang: 30), .followToBottom)
        XCTAssertEqual(state.trailingRowMeasured(overhang: 30), .none)
        XCTAssertFalse(state.followsTrailingRow)
    }

    /// MSGR-11.185-IOS: a re-pin only ever moves the row UP toward the visible edge, so an overhang that GREW while the
    /// follow is open (and no finger is down) is a pan-less scroll into history — VoiceOver, a status-bar tap — not the
    /// follow catching up: the follow closes and the reader keeps their place.
    func testWhileTheFollowIsOpenAPanlessScrollIsNeverPulledBack() {
        var state = ConversationScrollState(bottomTolerance: 44)
        _ = state.observe(sample(0))
        _ = state.trailingRowChanged()
        XCTAssertEqual(state.trailingRowMeasured(overhang: 41), .followToBottom, "the cut row's own re-pin")
        XCTAssertEqual(state.trailingRowMeasured(overhang: 300), .none, "the row moved further below the edge")
        XCTAssertFalse(state.followsTrailingRow)
        XCTAssertEqual(state.observe(sample(900)), .none)
        XCTAssertFalse(state.isAtBottom, "a received message now shows the pill instead of being followed")
    }

    /// MSGR-11.185-IOS: a re-pin that moved the row up but left it still cut keeps following it.
    func testAShrinkingButStillCutOverhangKeepsRepinning() {
        var state = ConversationScrollState(bottomTolerance: 44)
        _ = state.observe(sample(0))
        _ = state.trailingRowChanged()
        XCTAssertEqual(state.trailingRowMeasured(overhang: 41), .followToBottom)
        XCTAssertEqual(state.trailingRowMeasured(overhang: 12), .followToBottom)
        XCTAssertTrue(state.followsTrailingRow)
    }

    func testTheCoordinatorNeverPullsAPanlessScrollBackForTheTypingRow() {
        let coordinator = ConversationScrollCoordinator()
        var requests = 0
        coordinator.onFollow = { requests += 1 }
        coordinator.observe(sample(0))
        coordinator.trailingRowChanged(followingFor: .seconds(60))
        XCTAssertEqual(requests, 1)
        coordinator.trailingRowMeasured(overhang: 30)
        XCTAssertEqual(requests, 2, "still cut: one more re-pin")
        coordinator.trailingRowMeasured(overhang: 300)
        XCTAssertEqual(requests, 2, "the reader scrolled the row away: no follow")
        XCTAssertFalse(coordinator.state.followsTrailingRow)
        coordinator.trailingRowEnded()
    }

    /// A removed row is never measured again, so its removal closes the follow itself.
    func testTheRowGoingAwayClosesTheFollow() {
        var state = ConversationScrollState(bottomTolerance: 44)
        _ = state.observe(sample(0))
        _ = state.trailingRowChanged()
        state.trailingRowEnded()
        XCTAssertFalse(state.followsTrailingRow)
        XCTAssertEqual(state.trailingRowMeasured(overhang: 30), .none)
    }

    /// Once the follow ended, a pan-less scroll into history (VoiceOver, a status-bar tap) leaves the bottom, so a
    /// received message shows the pill instead of being followed.
    func testAfterTheFollowEndedAPanlessScrollLeavesTheBottom() {
        var state = ConversationScrollState(bottomTolerance: 44)
        _ = state.observe(sample(0))
        _ = state.trailingRowChanged()
        state.trailingRowEnded()
        XCTAssertEqual(state.observe(sample(900)), .none)
        XCTAssertFalse(state.isAtBottom)
    }

    func testTheCoordinatorsWindowClosesTheFollow() async {
        let coordinator = ConversationScrollCoordinator()
        coordinator.observe(sample(0))
        coordinator.trailingRowChanged(followingFor: .milliseconds(1))
        XCTAssertTrue(coordinator.state.followsTrailingRow)
        await coordinator.trailingFollowTask?.value
        XCTAssertFalse(coordinator.state.followsTrailingRow)
    }

    func testTheCoordinatorClosesTheFollowAtOnceWhenTheRowGoesAway() {
        let coordinator = ConversationScrollCoordinator()
        coordinator.observe(sample(0))
        coordinator.trailingRowChanged(followingFor: .seconds(60))
        XCTAssertTrue(coordinator.state.followsTrailingRow)
        coordinator.trailingRowEnded()
        XCTAssertFalse(coordinator.state.followsTrailingRow)
        XCTAssertNil(coordinator.trailingFollowTask)
    }

    func testWithoutTheRowsSignalItsMeasurementMovesNothing() {
        var state = ConversationScrollState(bottomTolerance: 44)
        _ = state.observe(sample(0))
        XCTAssertEqual(state.trailingRowMeasured(overhang: 30), .none)
    }

    func testAFingerClosesTheTypingRowsFollow() {
        var state = ConversationScrollState(bottomTolerance: 44)
        _ = state.observe(sample(0))
        _ = state.trailingRowChanged()
        _ = state.dragChanged(true)
        XCTAssertFalse(state.followsTrailingRow)
        _ = state.dragChanged(false, distanceToBottom: 300)
        XCTAssertEqual(state.trailingRowMeasured(overhang: 41), .none)
        XCTAssertFalse(state.isAtBottom)
    }

    func testAReaderOfHistoryIsNeverMovedForTheTypingRow() {
        var state = ConversationScrollState(bottomTolerance: 44)
        _ = state.observe(sample(900))
        XCTAssertEqual(state.trailingRowChanged(), .none)
        XCTAssertEqual(state.observe(sample(941)), .none, "nor for the row's growth")
        XCTAssertEqual(state.trailingRowMeasured(overhang: 941), .none, "nor for its measurement")
    }

    func testTheTypingRowIsNeverFollowedUnderTheFinger() {
        var state = ConversationScrollState(bottomTolerance: 44)
        _ = state.observe(sample(0))
        _ = state.dragChanged(true)
        XCTAssertEqual(state.trailingRowChanged(), .none)
    }

    func testTheTypingRowIsNotFollowedWhileADragsKeyboardDismissalPlaysOut() {
        var state = ConversationScrollState(bottomTolerance: 44)
        _ = state.observe(sample(0))
        _ = state.dragChanged(true)
        state.keyboardWillHide()
        _ = state.dragChanged(false, distanceToBottom: 0)
        XCTAssertEqual(state.trailingRowChanged(), .none, "the keyboard's did-hide settles the list instead")
    }

    func testTheCoordinatorAsksTheViewForOneFollowOnlyAtTheNewestMessage() {
        let atBottom = ConversationScrollCoordinator()
        var requests = 0
        atBottom.onFollow = { requests += 1 }
        atBottom.observe(sample(-12))
        atBottom.trailingRowChanged()
        XCTAssertEqual(requests, 1)
        atBottom.trailingRowMeasured(overhang: nil)
        XCTAssertEqual(requests, 1, "no scroll view yet: nothing measured")
        atBottom.trailingRowMeasured(overhang: 30)
        XCTAssertEqual(requests, 2, "still cut: one more re-pin")
        atBottom.trailingRowMeasured(overhang: 0)
        atBottom.trailingRowMeasured(overhang: 30)
        XCTAssertEqual(requests, 2, "whole once: the follow is closed")

        let reading = ConversationScrollCoordinator()
        var historyRequests = 0
        reading.onFollow = { historyRequests += 1 }
        reading.observe(sample(900))
        reading.trailingRowChanged()
        XCTAssertEqual(historyRequests, 0)
    }
}
