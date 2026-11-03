import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-4.21-IOS AC5 (storage half): the Notification Service Extension writes through its OWN connection to the shared
/// file (a second process). The app's next open — and its live chat list, once told — shows each such message exactly
/// once; the extension-notified marks survive into the app's connection; the cross-process lock excludes a second
/// holder until it is released.
final class SharedStoreReadbackTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The app's and the extension's connections on one file, one Keychain (as on device).
    private func twoConnections() throws -> (app: MsgrDatabase, extension: MsgrDatabase) {
        let url = try Fixture.databaseURL(in: XCTUnwrap(directory))
        let keychain = InMemoryKeychain()
        let app = try MsgrDatabase.open(at: url, keychain: keychain)
        let other = try MsgrDatabase.openExisting(at: url, keychain: keychain)
        return (app, other)
    }

    func testAMessageTheExtensionStoredIsReadByTheAppExactlyOnce() throws {
        let (app, other) = try twoConnections()
        let conversation = try ConversationStore(database: app)
            .openOrCreateDirectConversation(aci: UUID().uuidString.lowercased())

        let stored = try MessageStore(database: other).insertOutgoing(
            conversationID: conversation, body: "stored by the extension", quote: nil, timestamp: 2000
        )
        try MessageStore(database: other).markExtensionNotified(messageIDs: [stored, stored])

        let messages = try MessageStore(database: app).snapshot(conversationID: conversation).messages
        XCTAssertEqual(messages.map(\.id), [stored], "exactly one row, no duplicate")
        XCTAssertTrue(try MessageStore(database: app).wasExtensionNotified(messageID: stored))
        XCTAssertTrue(try MessageStore(database: app).wasExtensionNotified(messageID: stored.uppercased()))
        XCTAssertFalse(try MessageStore(database: app).wasExtensionNotified(messageID: UUID().uuidString))
    }

    /// GRDB observes only its own connection's writes: the app's foreground tells its live chat list to fetch again,
    /// and the extension's message appears in it.
    func testTheLiveChatListShowsTheExtensionsMessageOnceTheAppIsToldOfExternalChanges() async throws {
        let (app, other) = try twoConnections()
        let store = ConversationStore(database: app)
        let conversation = try store.openOrCreateDirectConversation(aci: UUID().uuidString.lowercased())
        let firstSnapshot = expectation(description: "the chat list's first snapshot")
        let sawExternalMessage = expectation(description: "the chat list shows the extension's message")
        let watcher = Task {
            var first = true
            for try await snapshot in store.chatList(ChatListQuery()) {
                if first {
                    first = false
                    firstSnapshot.fulfill()
                }
                let entry = snapshot.entries.first { $0.id == conversation }
                if entry?.latestBody == "from the extension" {
                    sawExternalMessage.fulfill()
                    return
                }
            }
        }
        defer { watcher.cancel() }
        await fulfillment(of: [firstSnapshot], timeout: 10)

        _ = try MessageStore(database: other).insertOutgoing(
            conversationID: conversation, body: "from the extension", quote: nil, timestamp: 3000
        )
        try app.notifyExternalChanges()

        await fulfillment(of: [sawExternalMessage], timeout: 10)
    }

    func testTheCrossProcessLockExcludesASecondHolderUntilReleased() async throws {
        let url = try XCTUnwrap(directory).appendingPathComponent(SharedContainer.deliveryLockName)
        let extensionSide = CrossProcessLock(url: url)
        let appSide = CrossProcessLock(url: url)

        let first = await extensionSide.acquire(timeout: .seconds(1))
        XCTAssertTrue(first)
        let whileHeld = await appSide.acquire(timeout: .milliseconds(100))
        XCTAssertFalse(whileHeld, "a held lock must time out, not be shared")

        extensionSide.release()
        let afterRelease = await appSide.acquire(timeout: .seconds(1))
        XCTAssertTrue(afterRelease)
        XCTAssertTrue(appSide.isHeld)
        appSide.release()
        XCTAssertFalse(appSide.isHeld)
    }
}
