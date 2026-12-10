import Foundation
@testable import MsgrChatsFeature
import MsgrStorage
import XCTest

/// A chat-list preview and its VoiceOver label are independent of the newest message's delivery status.
final class ChatRowTickTests: XCTestCase {
    private let presenter = ChatRowPresenter(
        now: Date(timeIntervalSince1970: 1_700_000_000),
        calendar: Calendar(identifier: .gregorian),
        locale: Locale(identifier: "en_US_POSIX")
    )

    private func entry(_ tick: ChatListTick?) -> ChatListEntry {
        ChatListEntry(
            id: "c", kind: .direct, title: "Mara Okafor", unreadCount: 0, pinned: false, folderID: nil,
            lastMessageAt: nil, latestBody: "hi", draft: nil, outgoingTick: tick
        )
    }

    func testDeliveryStatusDoesNotChangeThePreviewOrVoiceOverLabel() {
        let incoming = presenter.row(for: entry(nil))
        XCTAssertEqual(incoming.preview, "hi")
        for status in [ChatListTick.sending, .sent, .delivered, .read] {
            let outgoing = presenter.row(for: entry(status))
            XCTAssertEqual(outgoing, incoming)
            XCTAssertEqual(ChatRowPresenter.rowAccessibilityLabel(for: outgoing, avatar: .initials), "Mara Okafor")
        }
    }
}
