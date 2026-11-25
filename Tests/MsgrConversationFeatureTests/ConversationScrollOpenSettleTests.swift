import CoreGraphics
@testable import MsgrConversationFeature
import XCTest

/// MSGR-4.29-IOS: a conversation just opened is pinned to its newest message until the reader first drags the list or
/// the settle ends — content that sizes in after the open's follow (a photo replacing its placeholder) is followed,
/// never read as the reader leaving the bottom. The geometry: a 640 pt list whose photos each grow by about 150 pt.
///
/// These pin the new policy; they cannot be red before the fix (`beginOpenSettle` did not exist). The pre-fix red is
/// `ConversationOpenScrollingUITests.testOpeningAConversationWithAsyncSizingImagesLandsAtTheBottom`.
final class ConversationScrollOpenSettleTests: XCTestCase {
    private typealias Sample = ConversationScrollState.Sample

    private func openedState() -> ConversationScrollState {
        var state = ConversationScrollState(bottomTolerance: 44)
        state.beginOpenSettle()
        return state
    }

    func testAPhotoSizingInAfterTheOpensFollowRepinsTheBottom() {
        var state = openedState()
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 0)), .none)
        // A photo above the newest message replaced its placeholder: the end of the messages is now below the list.
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 150)), .followToBottom)
        XCTAssertTrue(state.isAtBottom, "late content is not the reader leaving the bottom")
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 0)), .none)
        // Even a growth inside the tolerance would leave the newest message partly under the composer.
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 30)), .followToBottom)
    }

    func testWithoutTheSettleTheSameGrowthIsReadAsLeavingTheBottom() {
        var state = ConversationScrollState(bottomTolerance: 44)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 0)), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 150)), .none)
        XCTAssertFalse(state.isAtBottom)
    }

    func testAFirstSampleFarFromTheBottomIsFollowedWhileSettling() {
        var state = openedState()
        // The lazy stack laid the list out before the open's follow scrolled it.
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 2400)), .followToBottom)
        XCTAssertTrue(state.isAtBottom)
    }

    func testABlankStretchUnderTheLastBubbleIsLeftToTheScrollView() {
        var state = openedState()
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 0)), .none)
        // A bounce or the list's bottom padding (the iOS 18 edge scroll) reads negative without a resize.
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: -16)), .none)
    }

    func testAViewportResizeWhileSettlingStillRepinsBothWays() {
        var state = openedState()
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 0)), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 300)), .followToBottom)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 0)), .none)
        // A larger viewport leaves blank space under the last bubble: re-pinned, as at the bottom outside the settle.
        XCTAssertEqual(state.observe(Sample(viewportHeight: 360, distanceToBottom: -20)), .followToBottom)
    }

    func testTheFirstDragEndsTheSettleAndHistoryIsNeverRepinnedAfterIt() {
        var state = openedState()
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 0)), .none)
        XCTAssertEqual(state.dragChanged(true), .none)
        XCTAssertFalse(state.isSettlingOpen)
        // No follow under a finger.
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 900)), .none)
        XCTAssertEqual(state.dragChanged(false, distanceToBottom: 1200), .none)
        XCTAssertFalse(state.isAtBottom)
        // Content sizing in above the viewport now belongs to the reader's history.
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 1350)), .none)
        XCTAssertFalse(state.isAtBottom)
    }

    func testEndingTheSettleRestoresTheOrdinaryPolicy() {
        var state = openedState()
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 0)), .none)
        state.endOpenSettle()
        XCTAssertFalse(state.isSettlingOpen)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 150)), .none)
        XCTAssertFalse(state.isAtBottom)
    }
}

/// MSGR-4.29-IOS: the coordinator begins the open's settle once per screen and hands each follow it decides to the view
/// as one request, coalesced while one is still in flight; the new-messages pill is never asked for on open.
@MainActor
final class ConversationScrollCoordinatorOpenTests: XCTestCase {
    private typealias Sample = ConversationScrollState.Sample

    func testOpeningFollowsLateContentOncePerPendingFollow() {
        let coordinator = ConversationScrollCoordinator()
        var requests = 0
        var reached = 0
        coordinator.onFollow = { requests += 1 }
        coordinator.onReachedBottom = { reached += 1 }
        coordinator.conversationOpened(settlingFor: .seconds(3600))
        coordinator.observe(Sample(viewportHeight: 640, distanceToBottom: 2400))
        XCTAssertEqual(requests, 1, "the open's first sample below the end is followed")
        coordinator.observe(Sample(viewportHeight: 640, distanceToBottom: 2550))
        XCTAssertEqual(requests, 1, "a sample before the pending follow scrolled is coalesced into it")
        coordinator.followFinished()
        coordinator.observe(Sample(viewportHeight: 640, distanceToBottom: 0))
        coordinator.observe(Sample(viewportHeight: 640, distanceToBottom: 150))
        XCTAssertEqual(requests, 2, "a photo sizing in after the follow scrolled is followed again")
        XCTAssertTrue(coordinator.isAtBottom)
        XCTAssertEqual(reached, 0, "opening never reports a return to the bottom, so no pill is involved")
    }

    func testOpeningTwiceBeginsOneSettleAndADragEndsIt() {
        let coordinator = ConversationScrollCoordinator()
        var requests = 0
        coordinator.onFollow = { requests += 1 }
        coordinator.conversationOpened(settlingFor: .seconds(3600))
        coordinator.observe(Sample(viewportHeight: 640, distanceToBottom: 0))
        coordinator.dragChanged(true)
        coordinator.dragChanged(false, distanceToBottom: 1200)
        XCTAssertFalse(coordinator.isAtBottom)
        // Coming back from a pushed screen appears again: it must not re-pin the reader of history.
        coordinator.conversationOpened(settlingFor: .seconds(3600))
        coordinator.observe(Sample(viewportHeight: 640, distanceToBottom: 1350))
        XCTAssertEqual(requests, 0)
        XCTAssertFalse(coordinator.state.isSettlingOpen)
    }

    func testTheSettleEndsAfterItsWindow() async {
        let coordinator = ConversationScrollCoordinator()
        var requests = 0
        coordinator.onFollow = { requests += 1 }
        coordinator.conversationOpened(settlingFor: .zero)
        XCTAssertTrue(coordinator.state.isSettlingOpen)
        await coordinator.openSettleTask?.value
        XCTAssertFalse(coordinator.state.isSettlingOpen)
        coordinator.observe(Sample(viewportHeight: 640, distanceToBottom: 0))
        coordinator.observe(Sample(viewportHeight: 640, distanceToBottom: 150))
        XCTAssertEqual(requests, 0, "after the window late content is the ordinary policy's again")
    }

    func testWithoutAnOpenNothingChanges() {
        let coordinator = ConversationScrollCoordinator()
        var requests = 0
        coordinator.onFollow = { requests += 1 }
        coordinator.observe(Sample(viewportHeight: 640, distanceToBottom: 2400))
        coordinator.observe(Sample(viewportHeight: 640, distanceToBottom: 2550))
        XCTAssertEqual(requests, 0)
        XCTAssertFalse(coordinator.state.isSettlingOpen)
    }
}
