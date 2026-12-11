@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-32.12-IOS: the `-msgr-ui-test-chats split` launch really seeds the split view artboard. The iPad UI pass taps
/// the rows this fixture seeds, so the launch argument is pinned on its SIGNAL — parsed to `.split`, and seeding the
/// three folders, seven chats and pending request through the same `openSeededDatabase` the app's launch uses — not
/// only on the seeding function a hosted test calls directly.
final class UITestSplitFixtureTests: XCTestCase {
    private static let arguments = ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "split"]

    func testTheSplitLaunchArgumentNamesTheSplitFixture() {
        XCTAssertEqual(UITestLaunchMode.chatsFixture(arguments: Self.arguments), .split)
        XCTAssertEqual(UITestLaunchMode.ChatsFixture(rawValue: "split"), .split)
        XCTAssertNotEqual(UITestLaunchMode.chatsFixture(arguments: ["-msgr-ui-test-chats", "artboard"]), .split)
    }

    func testTheSplitLaunchSeedsTheThreeFoldersTheSevenChatsAndThePendingRequest() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("UITestSplitFixtureTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try UITestLaunchMode.openSeededDatabase(
            keychain: InMemoryKeychain(),
            attachmentStore: EncryptedAttachmentStore(root: root),
            arguments: Self.arguments
        )

        let snapshot = try ConversationStore(database: database).snapshot(ChatListQuery())

        XCTAssertEqual(snapshot.folders.map(\.name), ChatListFixture.splitFolderNames)
        XCTAssertEqual(snapshot.entries.map(\.id), ChatListFixture.splitOrder)
        XCTAssertEqual(snapshot.folders.map(\.chatCount), [3, 2, 1])
        XCTAssertEqual(snapshot.allChatsCount, 7)
        XCTAssertEqual(snapshot.unreadChatsCount, 1)
        XCTAssertEqual(snapshot.requestCount, 1)
    }

    func testAnotherFixtureSeedsNoSplitFolders() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("UITestSplitFixtureTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try UITestLaunchMode.openSeededDatabase(
            keychain: InMemoryKeychain(),
            attachmentStore: EncryptedAttachmentStore(root: root),
            arguments: ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "artboard"]
        )

        let snapshot = try ConversationStore(database: database).snapshot(ChatListQuery())

        XCTAssertEqual(snapshot.folders.map(\.name), ["Work", "Family"], "the artboard fixture gained a folder")
        XCTAssertFalse(snapshot.folders.map(\.name).contains("Friends"))
    }
}
