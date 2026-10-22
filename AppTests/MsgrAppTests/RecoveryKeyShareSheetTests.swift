@testable import MsgrSettingsFeature
import UIKit
import XCTest

/// System Copy must not bypass the recovery key's expiring, local-only clipboard action.
@MainActor
final class RecoveryKeyShareSheetTests: XCTestCase {
    func testPasswordManagerSheetExcludesUnboundedClipboardCopy() {
        let controller = RecoveryKeyShareSheet(text: "public test fixture").activityController()

        XCTAssertTrue(
            controller.excludedActivityTypes?.contains(.copyToPasteboard) == true,
            "The system Copy activity bypasses the recovery key's clipboard expiration and local-only policy"
        )
    }
}
