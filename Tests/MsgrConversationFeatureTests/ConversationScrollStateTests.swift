import CoreGraphics
@testable import MsgrConversationFeature
import XCTest

/// MSGR-4.12-IOS: the message list's keyboard / composer scroll policy, branch by branch. The geometry the samples
/// stand for: an iPhone-sized list of 640 pt that a keyboard shrinks to 340 pt and a five-line draft to 250 pt.
final class ConversationScrollStateTests: XCTestCase {
    private typealias Sample = ConversationScrollState.Sample

    private func makeState(startingAt distance: CGFloat = 0, height: CGFloat = 640) -> ConversationScrollState {
        var state = ConversationScrollState(bottomTolerance: 44)
        XCTAssertEqual(state.observe(Sample(viewportHeight: height, distanceToBottom: distance)), .none)
        return state
    }

    func testTheFirstSampleNeverScrolls() {
        var atBottom = ConversationScrollState(bottomTolerance: 44)
        XCTAssertEqual(atBottom.observe(Sample(viewportHeight: 640, distanceToBottom: 300)), .none)
        XCTAssertFalse(atBottom.isAtBottom)
    }

    func testKeyboardShowAtTheNewestMessageRepinsTheBottom() {
        var state = makeState()
        // The viewport shrank under the keyboard and the end of the content now lies 300 pt below it.
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 300)), .followToBottom)
        XCTAssertTrue(state.isAtBottom)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 0)), .none)
    }

    func testRepeatedKeyboardShowAndHideAtTheBottomRepinsEachTime() {
        var state = makeState()
        for _ in 0 ..< 3 {
            XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 300)), .followToBottom)
            XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 0)), .none)
            // Hiding grows the viewport; a bottom-anchored list is already at the end, so nothing more is needed.
            XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 0)), .none)
            XCTAssertTrue(state.isAtBottom)
        }
    }

    func testAResizeTheAnchorAlreadyAbsorbedDoesNotScroll() {
        var state = makeState()
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 0.25)), .none)
    }

    func testAResizeWhileReadingHistoryNeverForcesTheLatestMessage() {
        var state = makeState(startingAt: 2400)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 2400)), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 2400)), .none)
        XCTAssertFalse(state.isAtBottom)
    }

    func testDraftGrowthAndAReplyBarFollowOnlyAtTheBottom() {
        var bottom = makeState(height: 340)
        // A five-line draft, then a reply bar: each a smaller viewport.
        XCTAssertEqual(bottom.observe(Sample(viewportHeight: 250, distanceToBottom: 90)), .followToBottom)
        XCTAssertEqual(bottom.observe(Sample(viewportHeight: 250, distanceToBottom: 0)), .none)
        XCTAssertEqual(bottom.observe(Sample(viewportHeight: 200, distanceToBottom: 50)), .followToBottom)

        var history = makeState(startingAt: 1200, height: 340)
        XCTAssertEqual(history.observe(Sample(viewportHeight: 250, distanceToBottom: 1200)), .none)
        XCTAssertEqual(history.observe(Sample(viewportHeight: 200, distanceToBottom: 1200)), .none)
    }

    func testWithinTheToleranceCountsAsTheBottom() {
        var state = makeState(startingAt: 44)
        XCTAssertTrue(state.isAtBottom)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 344)), .followToBottom)

        var past = makeState(startingAt: 45)
        XCTAssertFalse(past.isAtBottom)
        XCTAssertEqual(past.observe(Sample(viewportHeight: 340, distanceToBottom: 345)), .none)
    }

    func testScrollingAwayFromTheBottomStopsTheFollow() {
        var state = makeState()
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 500)), .none)
        XCTAssertFalse(state.isAtBottom)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 500)), .none)
        // Back at the end, the next resize follows again.
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 0)), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 10)), .followToBottom)
    }

    func testNothingIsPerformedWhileTheUserDrags() {
        var state = makeState()
        XCTAssertEqual(state.dragChanged(true), .none)
        XCTAssertTrue(state.isDragging)
        // An interactive dismissal resizes the viewport under the finger: no programmatic scroll fights it.
        XCTAssertEqual(state.observe(Sample(viewportHeight: 500, distanceToBottom: 140)), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 560, distanceToBottom: 200)), .none)
        XCTAssertEqual(state.dragChanged(true), .none, "a repeated begin is not a new edge")
        // The finger scrolled the list well away from the end: releasing leaves it there.
        XCTAssertEqual(state.dragChanged(false), .none)
        XCTAssertFalse(state.isDragging)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 200)), .none)
    }

    func testADragReleasedNearTheBottomSettlesOntoIt() {
        var state = makeState()
        XCTAssertEqual(state.dragChanged(true), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 30)), .none)
        XCTAssertEqual(state.dragChanged(false), .followToBottom)
        XCTAssertEqual(state.dragChanged(false), .none, "a repeated end is not a new edge")
    }

    func testABounceAtTheBottomNeedsNoSettle() {
        var state = makeState()
        XCTAssertEqual(state.dragChanged(true), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: -40)), .none)
        XCTAssertTrue(state.isAtBottom)
        XCTAssertEqual(state.dragChanged(false), .none)
    }

    func testADismissalDragFromTheBottomReturnsToTheBottomWhenTheKeyboardHides() {
        var state = makeState(height: 340)
        XCTAssertEqual(state.dragChanged(true), .none)
        // The finger scrolled the list 260 pt into history on its way into the keyboard, which then followed it down
        // (the viewport grows under the finger, as in the recorded iOS 17.5 trace).
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 260)), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 380, distanceToBottom: 260)), .none)
        XCTAssertFalse(state.isAtBottom)
        XCTAssertEqual(state.dragChanged(false), .none)
        state.keyboardWillHide()
        XCTAssertTrue(state.followsWhenHidden)
        // While the keyboard animates out nothing scrolls (a scroll would pull it back up)…
        XCTAssertEqual(state.observe(Sample(viewportHeight: 520, distanceToBottom: 260)), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 260)), .none)
        // …and once it is gone the list returns to the newest message, once.
        XCTAssertEqual(state.keyboardDidHide(), .followToBottom)
        XCTAssertEqual(state.keyboardDidHide(), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 0)), .none)
        XCTAssertFalse(state.followsWhenHidden)
        XCTAssertTrue(state.isAtBottom)
        // Consumed: a later resize after scrolling away does not follow.
        XCTAssertEqual(state.dragChanged(true), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 900)), .none)
        XCTAssertEqual(state.dragChanged(false), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 590, distanceToBottom: 900)), .none)
    }

    func testAHideReportedBeforeTheFingerLiftsWaitsForTheKeyboardToGo() {
        var state = makeState(height: 340)
        XCTAssertEqual(state.dragChanged(true), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 200)), .none)
        state.keyboardWillHide()
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 200)), .none, "never mid-drag")
        XCTAssertEqual(state.dragChanged(false), .none, "not on release: the dismissal is still animating")
        XCTAssertEqual(state.keyboardDidHide(), .followToBottom)
    }

    func testAKeyboardHiddenWithoutADragFromTheBottomNeverFollows() {
        var state = makeState(startingAt: 900, height: 340)
        XCTAssertEqual(state.keyboardDidHide(), .none)
        XCTAssertFalse(state.isAtBottom)
    }

    func testADismissalDragFromHistoryLeavesTheListWhereTheFingerLeftIt() {
        var state = makeState(startingAt: 1800, height: 340)
        XCTAssertEqual(state.dragChanged(true), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 1600)), .none)
        XCTAssertEqual(state.dragChanged(false), .none)
        state.keyboardWillHide()
        XCTAssertFalse(state.followsWhenHidden)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 1600)), .none)
        XCTAssertEqual(state.keyboardDidHide(), .none)
    }

    /// Review finding (PR 35): a drag from the bottom released ABOVE the keyboard left the keyboard where it was, so a
    /// later hide that no drag caused (a long press's menu) must not throw a reader of history to the newest message.
    func testAHideAfterADragThatNeverMovedTheKeyboardLeavesHistoryAlone() {
        var state = makeState(height: 340)
        XCTAssertEqual(state.dragChanged(true), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 600)), .none)
        XCTAssertEqual(state.dragChanged(false), .none)
        // A long press on an old message: its menu takes the keyboard down with no pan.
        state.keyboardWillHide()
        XCTAssertFalse(state.followsWhenHidden)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 600)), .none)
        XCTAssertEqual(state.keyboardDidHide(), .none)
        XCTAssertFalse(state.isAtBottom)
    }

    /// Review finding (PR 35, round 2): the keyboard followed a drag from the bottom down, then sprang back before the
    /// finger lifted (no will-show after release), so the drag ended with the keyboard where it began — a later hide
    /// that no drag caused (a long press's menu) must not throw a reader of history to the newest message either.
    func testAHideAfterADragWhoseKeyboardSprangBackLeavesHistoryAlone() {
        var state = makeState(height: 340)
        XCTAssertEqual(state.dragChanged(true), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 380, distanceToBottom: 0)), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 600)), .none)
        XCTAssertEqual(state.dragChanged(false), .none)
        XCTAssertNil(state.dragStartedAtBottom, "released with the keyboard back where it began")
        state.keyboardWillHide()
        XCTAssertFalse(state.followsWhenHidden)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 600)), .none)
        XCTAssertEqual(state.keyboardDidHide(), .none)
        XCTAssertFalse(state.isAtBottom)
    }

    func testAHideWithoutADragSinceTheKeyboardShowedUsesThePlainPolicy() {
        var state = makeState(height: 640)
        XCTAssertEqual(state.dragChanged(true), .none)
        XCTAssertEqual(state.dragChanged(false), .none)
        state.keyboardWillShow()
        XCTAssertNil(state.dragStartedAtBottom)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 0)), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 600)), .none)
        state.keyboardWillHide()
        XCTAssertFalse(state.followsWhenHidden)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 600)), .none)
        XCTAssertEqual(state.keyboardDidHide(), .none)
    }

    func testACancelledDismissalInHistoryNeverScrolls() {
        var state = makeState(startingAt: 1800, height: 340)
        XCTAssertEqual(state.dragChanged(true), .none)
        // The keyboard follows the finger down, then springs back: the viewport grows and shrinks under it.
        XCTAssertEqual(state.observe(Sample(viewportHeight: 380, distanceToBottom: 1580)), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 1620)), .none)
        XCTAssertEqual(state.dragChanged(false), .none)
        state.keyboardWillShow()
        XCTAssertFalse(state.followsWhenHidden)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 1620)), .none)
        XCTAssertFalse(state.isAtBottom)
    }

    func testACancelledDismissalFromTheBottomDisarmsTheFollow() {
        var state = makeState(height: 340)
        XCTAssertEqual(state.dragChanged(true), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 150)), .none)
        XCTAssertEqual(state.dragChanged(false), .none)
        // The keyboard springs back (will-show, no will-hide): a later resize follows only if back at the bottom.
        state.keyboardWillShow()
        XCTAssertEqual(state.observe(Sample(viewportHeight: 300, distanceToBottom: 190)), .none)
    }

    /// The iOS 17.5 sequence the instrumented UI run recorded: will-show posted repeatedly while the finger drags the
    /// keyboard, the viewport growing under the finger, a will-hide before the finger lifts and another at the end.
    /// A programmatic scroll while the dismissal still animates risks fighting it, hence the wait for did-hide.
    func testTheRecordedInteractiveDismissalFromTheBottomReturnsThere() {
        var state = makeState(height: 326)
        XCTAssertEqual(state.dragChanged(true), .none)
        state.keyboardWillShow()
        XCTAssertEqual(state.observe(Sample(viewportHeight: 427, distanceToBottom: 453)), .none)
        state.keyboardWillShow()
        XCTAssertEqual(state.observe(Sample(viewportHeight: 535, distanceToBottom: 278)), .none)
        XCTAssertEqual(state.dragStartedAtBottom, true, "a will-show under the finger is not a fresh focus")
        state.keyboardWillHide()
        XCTAssertEqual(state.dragChanged(false), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 568, distanceToBottom: 249)), .none)
        state.keyboardWillHide()
        XCTAssertEqual(state.observe(Sample(viewportHeight: 625, distanceToBottom: 192)), .none)
        XCTAssertEqual(state.keyboardDidHide(), .followToBottom)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 625, distanceToBottom: 0)), .none)
        XCTAssertFalse(state.followsWhenHidden, "the closing will-hide re-armed the follow")
        // Later, reading history, a resize no longer follows.
        XCTAssertEqual(state.dragChanged(true), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 625, distanceToBottom: 900)), .none)
        XCTAssertEqual(state.dragChanged(false), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 573, distanceToBottom: 900)), .none)
    }

    /// The iOS 17.5 sequence the instrumented UI run recorded at the newest message: each deleted draft line GREW the
    /// viewport by about 19 pt and the scroll view kept its offset, so the end of the messages rose above the bottom
    /// edge (negative distance) and blank space opened under the last bubble — then a long press's menu took the
    /// keyboard down (300 pt more), and the reply bar plus the returning keyboard left no message on screen at all.
    /// Every one of those growths re-pins now; a reader of history is still left alone.
    func testAViewportThatGrowsAtTheNewestMessageRepinsTheBottom() {
        var state = makeState(height: 271)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 290, distanceToBottom: -18.8)), .followToBottom)
        XCTAssertTrue(state.isAtBottom)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 290, distanceToBottom: 0)), .none)
        // The menu takes the keyboard down: the viewport grows frame by frame, each frame re-pins.
        XCTAssertEqual(state.observe(Sample(viewportHeight: 332, distanceToBottom: -42)), .followToBottom)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 627, distanceToBottom: -295)), .followToBottom)
        XCTAssertTrue(state.isAtBottom)

        var history = makeState(startingAt: 1200, height: 271)
        XCTAssertEqual(history.observe(Sample(viewportHeight: 627, distanceToBottom: 844)), .none)
    }

    func testTheToleranceIsTheStyleToken() {
        XCTAssertEqual(ConversationStyle.scrollBottomTolerance, 44)
    }
}
