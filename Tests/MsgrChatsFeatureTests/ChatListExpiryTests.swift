import Foundation
import MsgrChatsFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-5.3-IOS AC3's chat-list leg: when the newest message of a conversation expires and is deleted, the live list's
/// row previews the previous surviving message (the `latest_body` subquery falls back on its own). Waits are on the
/// model's own observed change, bounded.
@MainActor
final class ChatListExpiryTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let sentAt = Date(timeIntervalSince1970: 1_800_000_000)

    private var directory: URL?
    private var database: MsgrDatabase?
    private var model: ChatListModel?

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatListExpiryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        database = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheRowPreviewsThePreviousMessageOnceTheLatestExpired() async throws {
        let database = try XCTUnwrap(database)
        let conversations = ConversationStore(database: database)
        let messages = MessageStore(database: database)
        let conversation = try conversations.openOrCreateDirectConversation(aci: Self.peer)
        let sentMilliseconds = Int64(Self.sentAt.timeIntervalSince1970 * 1000)
        try conversations.insertMessage(NewMessage(
            id: "previous",
            conversationID: conversation,
            timestamp: sentMilliseconds - 60000,
            body: "See you at six"
        ))
        try messages.setLocalTimer(conversationID: conversation, seconds: 30, timestamp: 1)
        try messages.insertOutgoing(
            conversationID: conversation,
            body: "secret",
            quote: nil,
            timestamp: sentMilliseconds
        )
        let sentAt = Self.sentAt
        let model = ChatListModel(
            makeStore: { conversations },
            now: { sentAt },
            calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: "en_US_POSIX")
        )
        self.model = model
        model.start()
        await waitUntil("the latest message is previewed") {
            model.rows.first { $0.id == conversation }?.preview.contains("secret") == true
        }

        try messages.deleteExpired(now: Self.sentAt.addingTimeInterval(30))

        await waitUntil("the preview fell back to the previous message") {
            model.rows.first { $0.id == conversation }?.preview.contains("See you at six") == true
        }
    }
}
