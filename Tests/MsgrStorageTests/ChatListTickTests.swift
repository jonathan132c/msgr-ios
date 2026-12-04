import Foundation
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-31.14-IOS: a chat-list entry carries the tick of its newest message when this account sent it — `sending`
/// while the outgoing row is pending, then its stored status — and none for an incoming, system or absent message.
final class ChatListTickTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatListTickTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
    }

    override func tearDownWithError() throws {
        database = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheNewestMessageDecidesTheTick() throws {
        let store = try ConversationStore(database: XCTUnwrap(database))
        let rows = [
            NewMessage(id: "pending", conversationID: "pending", timestamp: 1001, body: "b", direction: .outgoing),
            NewMessage(
                id: "sent", conversationID: "sent", timestamp: 1002, body: "b", direction: .outgoing, status: .sent
            ),
            NewMessage(
                id: "delivered", conversationID: "delivered", timestamp: 1003, body: "b", direction: .outgoing,
                status: .delivered
            ),
            NewMessage(
                id: "read", conversationID: "read", timestamp: 1004, body: "b", direction: .outgoing, status: .read
            ),
            NewMessage(id: "incoming", conversationID: "incoming", timestamp: 1005, body: "b"),
            NewMessage(
                id: "system", conversationID: "system", timestamp: 1006, body: nil, kind: .system,
                direction: .outgoing, systemType: .unsupported
            ),
        ]
        try store.insertConversation(NewConversation(id: "empty", kind: .direct, title: "empty"))
        for row in rows {
            try store.insertConversation(NewConversation(id: row.conversationID, kind: .direct, title: row.id))
            try store.insertMessage(row)
        }

        let ticks = try Dictionary(
            uniqueKeysWithValues: store.snapshot(ChatListQuery()).entries.map { ($0.id, $0.outgoingTick) }
        )

        XCTAssertEqual(ticks["pending"], .some(.sending), "a pending outgoing message shows the sending tick")
        XCTAssertEqual(ticks["sent"], .some(.sent))
        XCTAssertEqual(ticks["delivered"], .some(.delivered))
        XCTAssertEqual(ticks["read"], .some(.read))
        XCTAssertEqual(ticks["incoming"], .some(nil), "an incoming message has no tick")
        XCTAssertEqual(ticks["system"], .some(nil), "a system row has no tick")
        XCTAssertEqual(ticks["empty"], .some(nil), "a chat without a message has no tick")
    }

    func testAnOlderOutgoingMessageUnderANewerIncomingOneShowsNoTick() throws {
        let store = try ConversationStore(database: XCTUnwrap(database))
        try store.insertConversation(NewConversation(id: "c", kind: .direct, title: "Mara"))
        try store.insertMessage(
            NewMessage(id: "out", conversationID: "c", timestamp: 1000, body: "hi", direction: .outgoing)
        )
        try store.insertMessage(NewMessage(id: "in", conversationID: "c", timestamp: 2000, body: "yo"))

        XCTAssertNil(try store.snapshot(ChatListQuery()).entries.first?.outgoingTick)
    }
}
