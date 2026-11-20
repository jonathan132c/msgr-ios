import Foundation
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-22.4-IOS: the chat list's entries carry the muted (v19) and blocked flags, so the list can refuse typing for
/// those rows; and `MessageStore.typingConversation` resolves a typing signal to the sender's direct conversation, or
/// to a group's only for an active member — never a group signal to a direct conversation.
final class ChatListTypingFlagsTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?

    private let mara = "11111111-1111-4111-8111-111111111111"
    private let ines = "22222222-2222-4222-8222-222222222222"
    private let group = "5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatListTypingFlagsTests-\(UUID().uuidString)", isDirectory: true)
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

    private func firstSnapshot(_ store: ConversationStore) async throws -> ChatListSnapshot {
        for try await snapshot in store.chatList(ChatListQuery()) {
            return snapshot
        }
        throw MsgrStorageError.readFailed
    }

    func testEntriesCarryTheMutedAndBlockedFlags() async throws {
        let database = try XCTUnwrap(database)
        let store = ConversationStore(database: database)
        for id in ["plain", "muted", "blocked"] {
            try store.insertConversation(NewConversation(id: id, kind: .direct, title: id))
        }
        try MessageStore(database: database).setMuted(true, conversationID: "muted")
        try store.setBlocked(true, conversationID: "blocked")

        let entries = try await firstSnapshot(store).entries
        let flags = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, ($0.isMuted, $0.isBlocked)) })

        XCTAssertEqual(flags["plain"]?.0, false)
        XCTAssertEqual(flags["plain"]?.1, false)
        XCTAssertEqual(flags["muted"]?.0, true)
        XCTAssertEqual(flags["muted"]?.1, false)
        XCTAssertEqual(flags["blocked"]?.0, false)
        XCTAssertEqual(flags["blocked"]?.1, true)
    }

    func testATypingSignalResolvesToTheDirectConversationOrAnActiveMembersGroup() throws {
        let database = try XCTUnwrap(database)
        let conversations = ConversationStore(database: database)
        let messages = MessageStore(database: database)
        let direct = try conversations.openOrCreateDirectConversation(aci: mara)
        let groupConversation = try GroupStore(database: database).save(
            GroupRecord(
                id: group,
                key: nil,
                revision: 1,
                name: "Tenants Union",
                members: [GroupMember(aci: mara, role: .member), GroupMember(aci: ines, role: .pending)]
            )
        )

        XCTAssertEqual(try messages.typingConversation(sourceAci: mara.uppercased(), groupID: nil), direct)
        XCTAssertEqual(try messages.typingConversation(sourceAci: mara, groupID: group.uppercased()), groupConversation)
        XCTAssertNil(try messages.typingConversation(sourceAci: ines, groupID: group), "a pending member typed")
        XCTAssertNil(try messages.typingConversation(sourceAci: ines, groupID: nil), "no 1:1 with Ines exists")
        XCTAssertNil(
            try messages.typingConversation(sourceAci: mara, groupID: "0f0f0f0f-0d2f-4b6a-9c7e-1f2a3b4c5d6e"),
            "an unknown group resolved to a conversation"
        )
    }
}
