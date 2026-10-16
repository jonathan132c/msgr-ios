import Foundation
@testable import MsgrAppShell
import XCTest

final class LocalMessageNotifierTests: XCTestCase {
    func testProductionNotificationCarriesOnlyLocalRouteAndGenericBody() {
        let messageID = UUID().uuidString.lowercased()
        let content = LocalMessageNotifier.content(title: "Alice", messageID: messageID)
        XCTAssertEqual(content.title, "Alice")
        XCTAssertEqual(content.body, "New message")
        XCTAssertEqual(content.userInfo as? [String: String], [NotificationRoute.messageKey: messageID])
    }
}
