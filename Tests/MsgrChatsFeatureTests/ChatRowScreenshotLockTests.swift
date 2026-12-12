import Foundation
@testable import MsgrChatsFeature
import MsgrDesign
import MsgrStorage
import XCTest

/// MSGR-33.10-IOS AC5, the chat row: while the other side's screenshot requirement applies and this device allows
/// screenshots the row keeps its name and avatar but reads exactly "Locked: screenshots allowed" — never a draft, the
/// typing copy, an attachment glyph or the latest body, in the row and in what VoiceOver reads. Every other row is
/// unchanged.
final class ChatRowScreenshotLockTests: XCTestCase {
    private let presenter = ChatRowPresenter(
        now: Date(timeIntervalSince1970: 1_791_385_200),
        calendar: Calendar(identifier: .gregorian),
        locale: Locale(identifier: "en_US_POSIX")
    )

    private func entry(
        applies: Bool,
        draft: String? = nil,
        attachment: AttachmentSummary? = nil
    ) -> ChatListEntry {
        ChatListEntry(
            id: "c",
            kind: .direct,
            title: "Mara Okafor",
            unreadCount: 2,
            pinned: false,
            folderID: nil,
            lastMessageAt: nil,
            latestBody: "the secret plan",
            draft: draft,
            latestAttachment: attachment,
            avatar: Data([1, 2, 3]),
            screenshotRequirementApplies: applies
        )
    }

    func testALockedRowReadsExactlyTheLockedLineEvenWithADraftOrAnAttachment() {
        XCTAssertEqual(ChatRowPresenter.lockedPreview, "Locked: screenshots allowed")
        let variants = [
            entry(applies: true),
            entry(applies: true, draft: "do not leak this draft"),
            entry(applies: true, attachment: .photo),
        ]
        for variant in variants {
            let row = presenter.row(for: variant)
            XCTAssertTrue(row.isLocked(blockScreenshots: false))
            XCTAssertEqual(
                ChatRowPresenter.previewLine(for: row, blockScreenshots: false), "Locked: screenshots allowed"
            )
        }
    }

    func testTheNameAvatarAndBadgeOfALockedRowAreUnchanged() {
        let locked = presenter.row(for: entry(applies: true))
        let open = presenter.row(for: entry(applies: false))

        XCTAssertEqual(locked.name, "Mara Okafor")
        XCTAssertEqual(locked.initials, open.initials)
        XCTAssertEqual(locked.avatar, open.avatar)
        XCTAssertEqual(locked.badgeText, open.badgeText)
        XCTAssertEqual(locked.timeLabel, open.timeLabel)
        XCTAssertEqual(locked.accessibilityLabel, open.accessibilityLabel)
    }

    func testRowsThatAreNotLockedAreUnchanged() {
        let open = presenter.row(for: entry(applies: false))
        let blocking = presenter.row(for: entry(applies: true))

        XCTAssertEqual(ChatRowPresenter.previewLine(for: open, blockScreenshots: false), "the secret plan")
        XCTAssertEqual(ChatRowPresenter.previewLine(for: open, blockScreenshots: true), "the secret plan")
        XCTAssertEqual(
            ChatRowPresenter.previewLine(for: blocking, blockScreenshots: true),
            "the secret plan",
            "Block screenshots on must restore the preview"
        )
        XCTAssertFalse(blocking.isLocked(blockScreenshots: true))
    }

    func testALockedRowsVoiceOverLabelNeverSpeaksTheTypingCopyOrAnyBody() {
        var row = presenter.row(for: entry(applies: true))
        row.typingText = "typing"

        let locked = ChatRowPresenter.rowAccessibilityLabel(for: row, avatar: .image, blockScreenshots: false)
        let unlocked = ChatRowPresenter.rowAccessibilityLabel(for: row, avatar: .image, blockScreenshots: true)

        XCTAssertFalse(locked.contains("typing"), locked)
        XCTAssertFalse(locked.contains("secret"), locked)
        XCTAssertTrue(unlocked.hasSuffix(", typing"), "an unlocked row lost its typing phrase: \(unlocked)")
    }

    func testTheEntryCarriesTheFlagFromStorage() {
        XCTAssertTrue(presenter.row(for: entry(applies: true)).screenshotRequirementApplies)
        XCTAssertFalse(presenter.row(for: entry(applies: false)).screenshotRequirementApplies)
    }
}
