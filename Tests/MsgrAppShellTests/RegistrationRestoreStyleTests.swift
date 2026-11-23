@testable import MsgrAppShell
import MsgrDesign
import SwiftUI
import XCTest
#if canImport(UIKit)
    import UIKit
#endif

/// MSGR-11.179-IOS: the restore key grid keeps the artboard's 4 columns at every standard Dynamic Type size, drops to
/// 2 at accessibility sizes, and its mono group face stops growing at the `backupKeyGroupMaxSize` token, so a group's
/// four characters fit their column.
final class RegistrationRestoreStyleTests: XCTestCase {
    private static let standard: [DynamicTypeSize] = [
        .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge,
    ]
    private static let accessibility: [DynamicTypeSize] = [
        .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5,
    ]

    func testTheGridKeepsFourColumnsAtEveryStandardSize() {
        for size in Self.standard {
            XCTAssertEqual(RegistrationRestoreStyle.gridColumns(for: size), 4, "\(size)")
        }
    }

    func testTheGridDropsToTwoColumnsAtEveryAccessibilitySize() {
        for size in Self.accessibility {
            XCTAssertEqual(RegistrationRestoreStyle.gridColumns(for: size), 2, "\(size)")
        }
    }

    func testTheGroupFaceIsCappedAtTheDesignToken() {
        XCTAssertEqual(RegistrationRestoreStyle.groupMaxSize, MsgrMetric.backupKeyGroupMaxSize)
        XCTAssertGreaterThan(RegistrationRestoreStyle.groupMaxSize, RegistrationRestoreStyle.groupSize)
    }

    #if canImport(UIKit)
        func testTheCapHoldsTheGroupFaceAtTheLargestAccessibilitySize() {
            let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
            let capped = MsgrFont.scaledUIFont(
                RegistrationRestoreStyle.groupFace,
                size: RegistrationRestoreStyle.groupSize,
                maximumSize: RegistrationRestoreStyle.groupMaxSize,
                compatibleWith: traits
            )
            let uncapped = MsgrFont.scaledUIFont(
                RegistrationRestoreStyle.groupFace,
                size: RegistrationRestoreStyle.groupSize,
                compatibleWith: traits
            )
            XCTAssertLessThanOrEqual(capped.pointSize, RegistrationRestoreStyle.groupMaxSize)
            XCTAssertGreaterThan(uncapped.pointSize, RegistrationRestoreStyle.groupMaxSize)
        }
    #endif
}
