@testable import MsgrConversationFeature
import MsgrDesign
import XCTest

/// MSGR-27.21-IOS: the header's adjacent action buttons sit a third of the base header gap apart (8 / 3 = 2.67, rounded
/// to 3); the base gap, the 22 pt glyphs and the 44 pt targets are unchanged. `ConversationHeaderActionGapTests`
/// measures the same gap in a hosted header.
final class ConversationHeaderActionGapTokenTests: XCTestCase {
    func testHeaderActionGapIsOneThirdOfTheBaseHeaderGap() {
        XCTAssertEqual(MsgrMetric.conversationHeaderActionGap, 3)
        XCTAssertEqual(ConversationStyle.headerActionGap, 3)
        XCTAssertEqual(ConversationStyle.headerActionGap, (ConversationStyle.headerGap / 3).rounded())
        XCTAssertEqual(ConversationStyle.headerGap, 8, "the base gap is unchanged")
        XCTAssertEqual(ConversationStyle.iconSize, 22)
        XCTAssertEqual(ConversationStyle.minHitTarget, 44)
    }
}
