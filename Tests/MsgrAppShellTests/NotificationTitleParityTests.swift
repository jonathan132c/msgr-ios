import MsgrConversationFeature
import MsgrNotificationService
import XCTest

/// MSGR-11.86-IOS: the Notification Service Extension cannot import MsgrConversationFeature, so it carries its own copy
/// of the title rule (`NotificationPayload.title(from:)`). This target sees both modules, so it pins the copy equal to
/// the app's `ConversationPresenter.name` — the extension's rewrite and the app's banner title (and thread) a message
/// the same way.
final class NotificationTitleParityTests: XCTestCase {
    func testTheExtensionsTitleRuleIsTheAppsConversationName() {
        let titles: [String?] = [nil, "", " ", "  ", "\n", "\t \n", " Mara ", "Mara\n", "Mara", "Mara Oduya"]
        for title in titles {
            XCTAssertEqual(
                NotificationPayload.title(from: title),
                ConversationPresenter.name(title),
                "the extension and the app title \(String(describing: title).debugDescription) differently"
            )
        }
    }

    func testABlankTitleIsUnknownAndAPaddedOneIsTrimmed() {
        XCTAssertEqual(NotificationPayload.title(from: "  "), NotificationPayload.untitled)
        XCTAssertEqual(NotificationPayload.title(from: nil), "Unknown")
        XCTAssertEqual(NotificationPayload.title(from: " Mara\n"), "Mara")
    }
}
