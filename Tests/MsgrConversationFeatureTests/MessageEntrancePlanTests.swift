@testable import MsgrConversationFeature
import XCTest

/// MSGR-21.2-IOS: which rows of a snapshot enter, and when (`MessageMotion.plan`). Only a row new since the previous
/// snapshot, appended at the end, enters, and only at the newest message (the composer's send included); every "not
/// animated, exactly as today" case of the ticket is its own test, and so are the 70 ms stagger and the typing fade
/// that comes first.
final class MessageEntrancePlanTests: XCTestCase {
    private static let history = [row("a", .incoming), row("b", .outgoing), row("c", .incoming)]

    private func plan(
        previous: [ConversationRow]? = MessageEntrancePlanTests.history,
        rows: [ConversationRow],
        isAtBottom: Bool = true,
        pendingSends: Int = 0,
        typingCleared: Bool = false
    ) -> MessageEntrancePlan {
        MessageMotion.plan(
            previous: previous,
            rows: rows,
            isAtBottom: isAtBottom,
            pendingSends: pendingSends,
            typingCleared: typingCleared
        )
    }

    // MARK: What enters

    func testAMessageReceivedAtTheBottomRisesIn() {
        let result = plan(rows: Self.history + [Self.row("d", .incoming)])
        XCTAssertEqual(result.entrances, [PlannedEntrance(rowID: "d", kind: .receive, delay: 0)])
        XCTAssertFalse(result.fadesTyping)
    }

    func testAMessageSentFromTheComposerLiftsOutOfItAtTheBottom() {
        let result = plan(rows: Self.history + [Self.row("d", .outgoing)], pendingSends: 1)
        XCTAssertEqual(result.entrances, [PlannedEntrance(rowID: "d", kind: .send, delay: 0)])
        XCTAssertEqual(result.sendsConsumed, 1)
    }

    func testAMessageSentWhileReadingHistoryIsAddedWithoutMotionAndTakesItsPendingSend() {
        // AC3: a row arriving while isAtBottom was false never enters — the composer's own send included; the
        // MSGR-4.11-IOS follow still scrolls to it. Its pending send is still consumed, so no later row takes it.
        let result = plan(rows: Self.history + [Self.row("d", .outgoing)], isAtBottom: false, pendingSends: 1)
        XCTAssertEqual(result.entrances, [], "a send from history animated")
        XCTAssertEqual(result.sendsConsumed, 1)
    }

    func testAnEmptyConversationsFirstMessageEnters() {
        let result = plan(previous: [], rows: [Self.row("d", .outgoing)], pendingSends: 1)
        XCTAssertEqual(result.entrances.map(\.rowID), ["d"])
    }

    // MARK: Not animated

    func testOpeningAConversationAnimatesNothing() {
        XCTAssertEqual(plan(previous: nil, rows: Self.history), MessageEntrancePlan())
        XCTAssertEqual(plan(previous: nil, rows: Self.history, pendingSends: 1), MessageEntrancePlan())
    }

    func testAMessageReceivedWhileReadingHistoryIsAddedWithoutMotion() {
        let result = plan(rows: Self.history + [Self.row("d", .incoming)], isAtBottom: false)
        XCTAssertEqual(result, MessageEntrancePlan(), "the new-messages pill case animated")
    }

    func testAnOutgoingRowNotFromThisComposerEntersOnlyAtTheBottom() {
        // A linked device's sent message (an own-device sync) is not this composer's send.
        let rows = Self.history + [Self.row("d", .outgoing)]
        XCTAssertEqual(plan(rows: rows, isAtBottom: false), MessageEntrancePlan())
        XCTAssertEqual(plan(rows: rows).entrances, [PlannedEntrance(rowID: "d", kind: .send, delay: 0)])
    }

    func testARowAlreadyInThePreviousSnapshotNeverEnters() {
        XCTAssertEqual(plan(rows: Self.history), MessageEntrancePlan())
    }

    func testScrollingTheExistingSnapshotCreatesNoEntrance() {
        XCTAssertEqual(plan(rows: Self.history, isAtBottom: false).entrances, [])
        XCTAssertEqual(plan(rows: Self.history, isAtBottom: true).entrances, [])
    }

    func testAStatusOrReceiptChangeOnAnExistingRowAnimatesNothing() {
        let read = [
            Self.row("a", .incoming), Self.row("b", .outgoing, caption: "14:02 · Read"), Self.row("c", .incoming),
        ]
        XCTAssertEqual(plan(rows: read, pendingSends: 1), MessageEntrancePlan())
    }

    func testADeliveryStatusChangeOnAnExistingRowCreatesNoEntrance() {
        let delivered = [
            Self.row("a", .incoming), Self.row("b", .outgoing, caption: "14:02 · Delivered"), Self.row("c", .incoming),
        ]
        XCTAssertEqual(plan(rows: delivered).entrances, [])
    }

    func testHistoryLoadingAnimatesNothing() {
        let older = [Self.row("y", .incoming), Self.row("z", .outgoing)]
        XCTAssertEqual(plan(rows: older + Self.history, pendingSends: 1), MessageEntrancePlan())
    }

    func testAnExpiringRowAnimatesNothing() {
        XCTAssertEqual(plan(rows: Array(Self.history.dropLast())), MessageEntrancePlan())
        XCTAssertEqual(plan(rows: Array(Self.history.dropFirst())), MessageEntrancePlan())
    }

    func testAnotherConversationsMessageAnimatesNothing() {
        // The open conversation's snapshot is unchanged by a message stored for another one.
        XCTAssertEqual(plan(rows: Self.history, pendingSends: 1), MessageEntrancePlan())
    }

    func testASystemRowNeverEnters() {
        XCTAssertEqual(plan(rows: Self.history + [Self.row("t", .system)]), MessageEntrancePlan())
    }

    func testAReloadThatKeepsNoEarlierRowAnimatesNothing() {
        XCTAssertEqual(plan(rows: [Self.row("x", .incoming)]), MessageEntrancePlan())
    }

    // MARK: Bursts and the typing fade

    func testSeveralSimultaneousArrivalsStart70MillisecondsApartInOrder() {
        let rows = Self.history + [Self.row("d", .incoming), Self.row("e", .incoming), Self.row("f", .incoming)]
        let delays = plan(rows: rows).entrances.map(\.delay)
        XCTAssertEqual(plan(rows: rows).entrances.map(\.rowID), ["d", "e", "f"])
        XCTAssertEqual(delays.count, 3)
        for (delay, expected) in zip(delays, [0, 0.07, 0.14]) {
            XCTAssertEqual(delay, expected, accuracy: 1e-9)
        }
    }

    func testALargeBurstAnimatesOnlyItsNewestRowsAndAddsTheRestAtRest() {
        let burst = (0 ..< 9).map { Self.row("n\($0)", .incoming) }
        let result = plan(rows: Self.history + burst)
        XCTAssertEqual(MessageMotion.maxBurstEntrances, 4)
        XCTAssertEqual(result.entrances.map(\.rowID), ["n5", "n6", "n7", "n8"])
        XCTAssertEqual(result.entrances.last?.delay ?? 0, 0.21, accuracy: 1e-9, "the last row waited on the burst size")
    }

    func testTheTypingRowFadesOutBeforeAReceivedBubbleStarts() {
        let result = plan(rows: Self.history + [Self.row("d", .incoming)], typingCleared: true)
        XCTAssertTrue(result.fadesTyping)
        let entrance = result.entrances.first
        XCTAssertEqual(entrance?.kind, .receive)
        // The fade's window (0 … 140 ms) ends before the entrance starts.
        XCTAssertGreaterThanOrEqual(entrance?.delay ?? 0, MessageMotion.typingFadeDuration)
        XCTAssertEqual(entrance?.delay ?? 0, 0.14, accuracy: 1e-9)
    }

    func testATypingStopWithoutAReceivedMessageFadesNothing() {
        XCTAssertFalse(plan(rows: Self.history, typingCleared: true).fadesTyping, "a stop removes the row at once")
        let sent = plan(rows: Self.history + [Self.row("d", .outgoing)], pendingSends: 1, typingCleared: true)
        XCTAssertFalse(sent.fadesTyping)
        XCTAssertEqual(sent.entrances.first?.delay, 0)
    }

    // MARK: Helpers

    private static func row(_ id: String, _ kind: ConversationRow.Kind, caption: String = "14:02") -> ConversationRow {
        ConversationRow(
            id: id,
            kind: kind,
            text: "Body",
            caption: caption,
            quoteAuthor: nil,
            quoteText: nil,
            action: nil,
            isSafetyNumberChange: false
        )
    }
}
