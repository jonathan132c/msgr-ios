@testable import MsgrChatsFeature
import SwiftUI
import XCTest

/// MSGR-11.208-IOS: `SheetToolbarButton` (the New folder sheet's Cancel and Create / Save, the New message sheet's
/// Cancel) frames its label at the 44 pt minimum hit target, like the New message sheet's Find button beside it, so
/// `MsgrPressStyle`'s press fill and the tappable area cover the whole target, not just the text.
@MainActor
final class SheetToolbarButtonLayoutTests: XCTestCase {
    func testTheSheetToolbarButtonsMeetTheMinimumHitTarget() {
        for title in ["Cancel", "Create", "Save"] {
            let size = AccentRender.fittingSize(SheetToolbarButton(title: title, action: {}))
            XCTAssertGreaterThanOrEqual(size.height, ChatListStyle.minHitTarget, "\(title) height \(size.height)")
            XCTAssertGreaterThanOrEqual(size.width, ChatListStyle.minHitTarget, "\(title) width \(size.width)")
        }
    }
}
