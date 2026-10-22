import CoreGraphics
@testable import MsgrConversationFeature
import XCTest

/// MSGR-4.13-IOS: a drag's release is judged from where the list is (the scroll view's own measure), not from the last
/// sentinel sample — the lazy stack stops laying the 1 pt sentinel out once a drag carries it off screen, so that
/// sample is stale. Same geometry as `ConversationScrollStateTests`: a 640 pt list, tolerance 44 pt.
final class ConversationScrollStateReleaseTests: XCTestCase {
    private typealias Sample = ConversationScrollState.Sample

    /// At the newest message, a drag starts; the last sentinel sample comes 20 pt into it (still "at the bottom"),
    /// then none. The finger carries the list ~370 pt into the history, held, and lifts.
    private func draggedFromTheBottom() -> ConversationScrollState {
        var state = ConversationScrollState(bottomTolerance: 44)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 0)), .none)
        XCTAssertEqual(state.dragChanged(true), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 640, distanceToBottom: 20)), .none)
        return state
    }

    /// Red before the fix: the stale sample made the release re-pin the reader to the newest message (on iOS 18.5 an
    /// effective edge scroll: every slow drag into the history snapped back).
    func testAReleaseInTheHistoryDoesNotRepinWhateverTheLastSentinelSampleSaid() {
        var state = draggedFromTheBottom()
        XCTAssertEqual(state.dragChanged(false, distanceToBottom: 370), .none)
        XCTAssertFalse(state.isAtBottom)
        XCTAssertEqual(state.last?.distanceToBottom, 370)
        XCTAssertEqual(state.last?.viewportHeight, 640, "a release is never a resize")
    }

    /// MSGR-4.12-IOS's settle is kept: a release within the tolerance of the bottom (measured) settles onto it.
    func testAReleaseWithinTheToleranceStillSettlesOntoTheBottom() {
        var state = draggedFromTheBottom()
        XCTAssertEqual(state.dragChanged(false, distanceToBottom: 30), .followToBottom)
        XCTAssertTrue(state.isAtBottom)

        var history = ConversationScrollState(bottomTolerance: 44)
        XCTAssertEqual(history.observe(Sample(viewportHeight: 640, distanceToBottom: 900)), .none)
        XCTAssertEqual(history.dragChanged(true), .none)
        // Dragged back down to 10 pt above the end, the sentinel never came back into the viewport to report it.
        XCTAssertEqual(history.dragChanged(false, distanceToBottom: 10), .followToBottom)
    }

    /// Without a measure (no scroll view found), the release falls back to the latest sample, as before.
    func testAReleaseWithoutAMeasureFallsBackToTheLatestSample() {
        var state = draggedFromTheBottom()
        XCTAssertEqual(state.dragChanged(false), .followToBottom)
    }

    /// The next resize after a release in the history keeps the reader's place (MSGR-4.12-IOS), because the release
    /// recorded that the list is no longer at the bottom.
    func testAResizeAfterAReleaseInTheHistoryDoesNotForceTheNewestMessage() {
        var state = draggedFromTheBottom()
        XCTAssertEqual(state.dragChanged(false, distanceToBottom: 370), .none)
        XCTAssertEqual(state.observe(Sample(viewportHeight: 340, distanceToBottom: 670)), .none)
    }
}
