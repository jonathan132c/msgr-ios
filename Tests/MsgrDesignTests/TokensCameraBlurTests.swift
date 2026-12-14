import CoreGraphics
@testable import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-31.8-IOS: a blur area's dashed outline is the artboard's `outline: 1.5px dashed rgba(255,255,255,.7);
/// outline-offset: 4px` — white at 70 % on the camera's dark stage in both appearances — and its dash and gap lengths
/// (not in the artboard) are positive, derived values the outline can alternate between.
final class TokensCameraBlurTests: XCTestCase {
    func testTheOutlineIsWhiteAtSeventyPercentInBothAppearances() {
        for appearance in [ColorScheme.light, .dark] {
            let color = MsgrColor.cameraBlurOutline.resolve(in: MsgrAppearance.environment(appearance))
            XCTAssertEqual(color.red, 1, accuracy: 0.002, "\(appearance)")
            XCTAssertEqual(color.green, 1, accuracy: 0.002, "\(appearance)")
            XCTAssertEqual(color.blue, 1, accuracy: 0.002, "\(appearance)")
            XCTAssertEqual(color.opacity, 0.7, accuracy: 0.002, "\(appearance)")
        }
    }

    func testTheOutlineMetricsAreTheArtboardsAndTheDashIsDerived() {
        XCTAssertEqual(MsgrMetric.cameraSendBlurOutlineWidth, 1.5)
        XCTAssertEqual(MsgrMetric.cameraSendBlurOutlineOffset, 4)
        XCTAssertGreaterThan(MsgrMetric.cameraSendBlurDash, MsgrMetric.cameraSendBlurOutlineWidth)
        XCTAssertGreaterThan(MsgrMetric.cameraSendBlurDashGap, MsgrMetric.cameraSendBlurOutlineWidth)
    }
}
