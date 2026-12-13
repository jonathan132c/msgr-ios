import Foundation
@testable import MsgrChatsFeature
import MsgrStorage
import XCTest

/// MSGR-33.7-IOS: a chat row carries the warning dot only for a DIRECT conversation whose stored flag is true — never a
/// group (even when the store handed it a flag), Note to Self, or a peer whose flag is false or was never fetched. The
/// avatar view itself is hosted in MsgrDesignTests; the row on screen is ScreenshotWarningDotUITests.
final class ChatRowScreenshotWarningTests: XCTestCase {
    private let presenter = ChatRowPresenter(
        now: Date(timeIntervalSince1970: 1_800_000_000),
        calendar: Calendar(identifier: .gregorian),
        locale: Locale(identifier: "en_US")
    )

    private func entry(kind: ConversationKind = .direct, allowsScreenshots: Bool) -> ChatListEntry {
        ChatListEntry(
            id: "c",
            kind: kind,
            title: "Mara Okafor",
            unreadCount: 0,
            pinned: false,
            folderID: nil,
            lastMessageAt: nil,
            latestBody: nil,
            draft: nil,
            allowsScreenshots: allowsScreenshots
        )
    }

    func testADirectRowWithAStoredTrueFlagCarriesTheDot() {
        XCTAssertTrue(presenter.row(for: entry(allowsScreenshots: true)).allowsScreenshots)
    }

    func testAFalseOrAbsentFlagCarriesNone() {
        XCTAssertFalse(presenter.row(for: entry(allowsScreenshots: false)).allowsScreenshots)
        XCTAssertFalse(
            presenter.row(for: ChatListEntry(
                id: "c",
                kind: .direct,
                title: nil,
                unreadCount: 0,
                pinned: false,
                folderID: nil,
                lastMessageAt: nil,
                latestBody: nil,
                draft: nil
            )).allowsScreenshots,
            "an entry built without the flag defaults to none"
        )
    }

    /// Even a store row that carried a flag for a group or Note to Self must not draw it: the presenter checks `kind`.
    func testAGroupAndNoteToSelfNeverCarryTheDot() {
        XCTAssertFalse(presenter.row(for: entry(kind: .group, allowsScreenshots: true)).allowsScreenshots)
        XCTAssertFalse(presenter.row(for: entry(kind: .noteToSelf, allowsScreenshots: true)).allowsScreenshots)
    }
}
