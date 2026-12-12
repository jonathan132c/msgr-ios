@testable import MsgrConversationFeature
import MsgrDesign
import XCTest

/// MSGR-34.2-IOS: the pure spacing rule. Each clause of the ticket is its own assertion at the exact boundary, in ms.
final class ConversationTimeGapTests: XCTestCase {
    private let base: Int64 = 1_791_000_000_000

    private func spacing(after delta: Int64) -> ConversationTimeGap.Spacing {
        ConversationTimeGap.spacing(previousSentAt: base, sentAt: base + delta)
    }

    func testUnderTwentyMinutesIsTheExistingDefaultGapWithNoLabel() {
        let result = spacing(after: 1_199_000)

        XCTAssertEqual(result.gapAbove, ConversationStyle.bubbleGap)
        XCTAssertEqual(result.gapAbove, 3, "the MSGR-4.14-IOS default, so a changed default goes red")
        XCTAssertFalse(result.showsLabel)
        XCTAssertEqual(spacing(after: 0).gapAbove, 3)
        XCTAssertEqual(spacing(after: 60000).gapAbove, 3)
    }

    func testExactlyTwentyMinutesIsTwelvePointsWithNoLabel() {
        let result = spacing(after: 1_200_000)

        XCTAssertEqual(result.gapAbove, 12)
        XCTAssertEqual(result.gapAbove, ConversationStyle.timeGap)
        XCTAssertFalse(result.showsLabel)
    }

    func testExactlyTwoHoursIsTwelvePointsWithNoLabel() {
        let result = spacing(after: 7_200_000)

        XCTAssertEqual(result.gapAbove, 12)
        XCTAssertFalse(result.showsLabel, "the label needs MORE than 2 h")
    }

    func testTwoHoursAndOneSecondIsTwentyPointsAboveALabel() {
        let result = spacing(after: 7_201_000)

        XCTAssertEqual(result.gapAbove, 20)
        XCTAssertEqual(result.gapAbove, ConversationStyle.timeLabelGap)
        XCTAssertTrue(result.showsLabel)
    }

    func testTheFirstMessageOfAConversationAlwaysHasALabel() {
        let result = ConversationTimeGap.spacing(previousSentAt: nil, sentAt: base)

        XCTAssertTrue(result.showsLabel)
        XCTAssertEqual(result.gapAbove, ConversationStyle.timeLabelGap)
    }

    /// A pending row stamped before a stored one (clock skew) is not "a long time after": the default gap, no label.
    func testANegativeDifferenceIsTheDefaultGapWithNoLabel() {
        let result = spacing(after: -3_600_000)

        XCTAssertEqual(result.gapAbove, ConversationStyle.bubbleGap)
        XCTAssertFalse(result.showsLabel)
    }

    func testTheThresholdsAreTheTicketsValues() {
        XCTAssertEqual(ConversationTimeGap.widerGapAfter, 1_200_000)
        XCTAssertEqual(ConversationTimeGap.labelAfter, 7_200_000)
    }

    /// The style mirrors come from the tokens (design/msgr/TimeGapsConversation.dc.html's separator: 12 pt, semibold,
    /// `muted`), and the MSGR-4.14-IOS defaults stay exactly as they were.
    func testTheStyleMirrorsTheTokensAndTheLabelIsMuted() {
        XCTAssertEqual(ConversationStyle.timeGap, MsgrMetric.timeGapSpacing)
        XCTAssertEqual(ConversationStyle.timeLabelGap, MsgrMetric.timeGapLabelSpacing)
        XCTAssertEqual(ConversationStyle.timeGap, 12)
        XCTAssertEqual(ConversationStyle.timeLabelGap, 20)
        XCTAssertEqual(ConversationStyle.timeLabelText, MsgrColor.muted)
        XCTAssertEqual(ConversationStyle.bubbleGap, 3, "the MSGR-4.14-IOS default is not changed")
        XCTAssertEqual(ConversationStyle.messageSpacing, 10)
    }
}
