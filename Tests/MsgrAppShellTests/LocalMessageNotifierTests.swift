import Foundation
@testable import MsgrAppShell
import XCTest

/// The live notification's whole content surface. MSGR-4.10-IOS: an allowed preview is the body; without one the body
/// is the generic "New message" and the text appears nowhere; title, thread and the tap route are the same either way.
final class LocalMessageNotifierTests: XCTestCase {
    func testProductionNotificationCarriesOnlyLocalRouteAndGenericBody() {
        let messageID = UUID().uuidString.lowercased()
        let content = LocalMessageNotifier.content(title: "Alice", preview: nil, messageID: messageID)
        XCTAssertEqual(content.title, "Alice")
        XCTAssertEqual(content.body, "New message")
        XCTAssertEqual(content.subtitle, "")
        XCTAssertEqual(content.threadIdentifier, "Alice")
        XCTAssertEqual(content.userInfo as? [String: String], [NotificationRoute.messageKey: messageID])
    }

    func testAnAllowedPreviewIsTheBodyAndTheRouteIsUnchanged() {
        let messageID = UUID().uuidString.lowercased()
        let content = LocalMessageNotifier.content(title: "Alice", preview: "See you at 6", messageID: messageID)
        XCTAssertEqual(content.body, "See you at 6")
        XCTAssertEqual(content.title, "Alice")
        XCTAssertEqual(content.threadIdentifier, "Alice", "the thread is still only the title")
        XCTAssertEqual(
            content.userInfo as? [String: String],
            [NotificationRoute.messageKey: messageID],
            "the tap still routes by the opaque message id alone"
        )
    }
}
