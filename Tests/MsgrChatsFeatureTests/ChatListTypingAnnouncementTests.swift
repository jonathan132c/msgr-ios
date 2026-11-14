import Foundation
import XCTest

/// MSGR-22.4-IOS AC9: "no accessibility announcement is posted when rows change". XCUITest cannot observe a VoiceOver
/// announcement, so this pins the source: within MsgrChatsFeature an announcement is posted ONLY by the two folder
/// toasts that were already allowed to (the Undo toast and the reorder failure). The chat list's model, rows, typing
/// line and seam post none — a typing row appearing, changing or clearing goes red here if any of them starts to.
final class ChatListTypingAnnouncementTests: XCTestCase {
    /// The only files of the module allowed to post an announcement (each a toast, never a row change).
    private static let announcingFiles: Set = ["ChatFolderDeleteViews.swift", "FolderReorderFailedRow.swift"]

    /// The calls that post a VoiceOver announcement (SwiftUI, UIKit, AppKit).
    private static let postingCalls = [
        "AccessibilityNotification.Announcement",
        "UIAccessibility.post",
        "NSAccessibility.post",
        "accessibilityNotification",
    ]

    private static let moduleDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/MsgrChatsFeature")

    func testNoChatListFileButTheFolderToastsPostsAnAnnouncement() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.moduleDirectory.path)
            .filter { $0.hasSuffix(".swift") }
        // The typing path itself must be among what is scanned, or this pins nothing.
        for name in [
            "ChatRowTypingView.swift",
            "ConversationRowView.swift",
            "ChatListModel+Typing.swift",
            "ChatRow.swift",
        ] {
            XCTAssertTrue(files.contains(name), "\(name) moved: the scan no longer covers the typing rows")
        }
        var posting: [String] = []
        for name in files where !Self.announcingFiles.contains(name) {
            let source = try String(contentsOf: Self.moduleDirectory.appendingPathComponent(name), encoding: .utf8)
            for call in Self.postingCalls where source.contains(call) {
                posting.append("\(name): \(call)")
            }
        }
        XCTAssertEqual(posting, [], "a chat-list file posts an accessibility announcement")
    }

    func testTheScanSeesTheToastsAnnouncements() throws {
        // Proves the scan can go red: the allowed toasts really contain a posting call it matches.
        for name in Self.announcingFiles {
            let source = try String(contentsOf: Self.moduleDirectory.appendingPathComponent(name), encoding: .utf8)
            XCTAssertTrue(
                Self.postingCalls.contains { source.contains($0) },
                "\(name) no longer announces: the scan's patterns may have gone stale"
            )
        }
    }
}
