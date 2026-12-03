import MsgrDesign
@testable import MsgrStoriesFeature
import SwiftUI
import XCTest

/// MSGR-27.12-IOS (Stories): the source audit's dispositions for the Stories tab. The header icon buttons (New text
/// story, New photo story) and the tappable My story card, formerly filled with flat `surface`, are the shared neutral
/// fade while enabled and their former flat token while disabled; the screen background stays flat.
final class StoriesNeutralFillAuditTests: XCTestCase {
    func testHeaderButtonsAndMyStoryCardUseTheNeutralFadeAndStayFlatWhileDisabled() {
        for (role, fill) in [
            ("Stories header icon button", StoriesStyle.headerButtonFill),
            ("My story card", StoriesStyle.cardFill),
        ] {
            XCTAssertEqual(fill.fill(isEnabled: true), .fade(MsgrColor.neutralFade), role)
            XCTAssertEqual(fill.fill(isEnabled: false), .flat(MsgrColor.surface), role)
        }
    }

    func testTheScreenBackgroundStaysFlat() {
        XCTAssertEqual(StoriesStyle.background, MsgrColor.background)
    }
}
