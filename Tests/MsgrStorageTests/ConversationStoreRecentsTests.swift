import Foundation
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-6.5-IOS AC2: Add members' Recent chats — accepted, unblocked 1:1 peers newest first. Every excluded kind is
/// seeded NEWER than the listed people, so a missing filter would put it at the top and fail the exact-order assertion.
final class ConversationStoreRecentsTests: XCTestCase {
    private static let own = "00000000-0000-4000-8000-000000000001"
    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testRecentPeersAreAcceptedUnblockedDirectChatsNewestFirst() throws {
        let store = try ConversationStore(database: XCTUnwrap(database))
        try store.ensureNoteToSelf()
        let base: Int64 = 1_700_000_000_000
        try direct(store, "mara", title: "Mara Okafor", at: base + 3000)
        try direct(store, "dad", title: "Dad", at: base + 2000)
        try direct(store, "jonas", title: "Jonas Reyes", at: base + 1000)
        try direct(store, "silent", title: "No messages yet", at: nil)
        // Each of these is newer than Mara and must still never appear.
        try direct(store, "blocked", title: "Blocked Person", at: base + 9000)
        try store.setBlocked(true, conversationID: "blocked")
        try direct(store, "request", title: "A Stranger", at: base + 9100, request: true)
        try direct(store, "own", title: "Myself", at: base + 9200, aci: Self.own)
        try store.insertConversation(NewConversation(id: "group", kind: .group, title: "Tenants Union"))
        try message(store, conversation: "group", at: base + 9300)
        try message(store, conversation: ConversationStore.noteToSelfID, at: base + 9400)

        let peers = try store.recentDirectPeers(excludingAci: Self.own.uppercased())

        XCTAssertEqual(peers.map(\.title), ["Mara Okafor", "Dad", "Jonas Reyes"])
        XCTAssertEqual(peers.map(\.lastMessageAt), [base + 3000, base + 2000, base + 1000])
        XCTAssertEqual(peers.first?.aci, Self.aci("mara"))
        XCTAssertEqual(peers.first?.conversationID, "mara")
    }

    func testAnUntitledPeerHasNoTitle() throws {
        let store = try ConversationStore(database: XCTUnwrap(database))
        try direct(store, "anon", title: "  ", at: 10)

        XCTAssertEqual(try store.recentDirectPeers(excludingAci: Self.own).map(\.title), [nil])
    }

    private static func aci(_ name: String) -> String {
        var hex = Array(name.utf8.map { String(format: "%02x", $0) }.joined().prefix(12))
        while hex.count < 12 {
            hex.append("0")
        }
        return "11111111-1111-4111-8111-" + String(hex)
    }

    private func direct(
        _ store: ConversationStore,
        _ id: String,
        title: String,
        at timestamp: Int64?,
        request: Bool = false,
        aci: String? = nil
    ) throws {
        try store.insertConversation(NewConversation(
            id: id,
            kind: .direct,
            title: title,
            recipientAci: aci ?? Self.aci(id),
            isMessageRequest: request
        ))
        if let timestamp {
            try message(store, conversation: id, at: timestamp)
        }
    }

    private func message(_ store: ConversationStore, conversation: String, at timestamp: Int64) throws {
        try store.insertMessage(NewMessage(
            id: "\(conversation)-\(timestamp)",
            conversationID: conversation,
            timestamp: timestamp,
            body: "hello"
        ))
    }
}
