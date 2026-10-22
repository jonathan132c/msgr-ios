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

    func testTheSystemPreviewNeverReceivesTheRecoveryKey() {
        let text = "public recovery-key fixture"
        let item = RecoveryKeyActivityItem(text)
        let controller = RecoveryKeyShareSheet(text: text).activityController()
        XCTAssertNil(item.activityViewController(controller, itemForActivityType: nil))
        XCTAssertEqual(item.activityViewControllerPlaceholderItem(controller) as? String, "msgr recovery key")
        XCTAssertEqual(item.activityViewController(controller, itemForActivityType: .airDrop) as? String, text)
        XCTAssertTrue(controller.excludedActivityTypes?.contains(.print) == true)
        XCTAssertTrue(controller.excludedActivityTypes?.contains(.markupAsPDF) == true)
    }
}
