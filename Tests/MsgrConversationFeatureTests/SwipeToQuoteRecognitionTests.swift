import Foundation
@testable import MsgrConversationFeature
import XCTest

final class SwipeToQuoteRecognitionTests: XCTestCase {
    /// This predicate is called by the UIKit delegate before the recognizer may begin, not only by its action.
    func testRecognitionOnlyBeginsForMeasuredRightwardHorizontalMotion() {
        XCTAssertTrue(SwipeToQuote.begins(velocity: CGSize(width: 60, height: 10)))
        XCTAssertTrue(SwipeToQuote.begins(velocity: CGSize(width: 60, height: -10)))
        for velocity in [
            nil, .zero, CGSize(width: 0, height: 80), CGSize(width: 0, height: -80),
            CGSize(width: -60, height: 10), CGSize(width: 60, height: 60), CGSize(width: 60, height: -80),
            CGSize(width: CGFloat.nan, height: 0), CGSize(width: CGFloat.infinity, height: 0),
            CGSize(width: 60, height: CGFloat.nan), CGSize(width: 60, height: CGFloat.infinity),
        ] as [CGSize?] {
            XCTAssertFalse(
                SwipeToQuote.begins(velocity: velocity),
                "unexpected recognition for \(String(describing: velocity))"
            )
        }
    }
}
