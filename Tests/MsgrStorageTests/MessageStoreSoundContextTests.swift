import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-20.8-IOS: `MessageStore.incomingSoundContext` over a real encrypted database — the mute flag (v19), the group
/// kind and the mention of the own member name (resolved like a roster row), for incoming messages only.
final class MessageStoreSoundContextTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?
    private let groupID = "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00"
    private let own = "00000000-0000-4000-8000-000000000001"
    private let mara = "00000000-0000-4000-8000-000000000002"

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

    private func store() throws -> MessageStore {
        try MessageStore(database: XCTUnwrap(database))
    }

    private func directConversation() throws -> String {
        try ConversationStore(database: XCTUnwrap(database)).openOrCreateDirectConversation(aci: mara)
    }

    private func groupConversation() throws -> String {
        let members = [
            GroupMember(aci: own, role: .member, displayName: " Jonas "),
            GroupMember(aci: mara, role: .member, displayName: "Mara"),
        ]
        return try GroupStore(database: XCTUnwrap(database))
            .save(GroupRecord(id: groupID, key: nil, revision: 1, name: "Tenants", members: members))
    }

    /// A message row in `conversationID`, as a drain or a send stores it.
    private func insertMessage(
        _ conversationID: String,
        body: String,
        direction: String = "incoming"
    ) throws -> String {
        let id = UUID().uuidString
        try XCTUnwrap(database).queue.write { db in
            try db.execute(
                sql: """
                INSERT INTO messages (id, conversation_id, sender_aci, timestamp, body, kind, direction)
                VALUES (?, ?, ?, 1, ?, 'text', ?)
                """,
                arguments: [id, conversationID, mara, body, direction]
            )
        }
        return id
    }

    func testAnUnmutedDirectMessageIsEligible() throws {
        let conversation = try directConversation()
        let message = try insertMessage(conversation, body: "See you at 6")

        let context = try store().incomingSoundContext(messageID: message, localAci: own)

        XCTAssertEqual(context, IncomingSoundContext(isMuted: false, isGroup: false, mentionsSelf: false))
        XCTAssertEqual(context?.isSoundEligible, true)
    }

    func testAMutedDirectMessageIsNotEligibleEvenWithAnAtName() throws {
        let conversation = try directConversation()
        try store().setMuted(true, conversationID: conversation)
        let message = try insertMessage(conversation, body: "@Jonas see you at 6")

        let context = try store().incomingSoundContext(messageID: message, localAci: own)

        XCTAssertEqual(context, IncomingSoundContext(isMuted: true, isGroup: false, mentionsSelf: false))
        XCTAssertEqual(context?.isSoundEligible, false, "a mention only lifts a GROUP's mute")
    }

    func testAMutedGroupWithoutAMentionIsNotEligible() throws {
        let conversation = try groupConversation()
        try store().setMuted(true, conversationID: conversation)
        let message = try insertMessage(conversation, body: "Rent is due")

        let context = try store().incomingSoundContext(messageID: message, localAci: own)

        XCTAssertEqual(context, IncomingSoundContext(isMuted: true, isGroup: true, mentionsSelf: false))
        XCTAssertEqual(context?.isSoundEligible, false)
    }

    func testAMutedGroupMentioningTheOwnMemberIsEligibleCaseInsensitively() throws {
        let conversation = try groupConversation()
        try store().setMuted(true, conversationID: conversation)
        let message = try insertMessage(conversation, body: "rent is due, @jONAS")

        let context = try store().incomingSoundContext(messageID: message, localAci: own.uppercased())

        XCTAssertEqual(context, IncomingSoundContext(isMuted: true, isGroup: true, mentionsSelf: true))
        XCTAssertEqual(context?.isSoundEligible, true)
    }

    func testAMentionOfAnotherMemberOrWithoutTheOwnAciIsNoMention() throws {
        let conversation = try groupConversation()
        try store().setMuted(true, conversationID: conversation)
        let other = try insertMessage(conversation, body: "@Mara rent is due")
        let mention = try insertMessage(conversation, body: "@Jonas rent is due")

        XCTAssertEqual(try store().incomingSoundContext(messageID: other, localAci: own)?.mentionsSelf, false)
        XCTAssertEqual(try store().incomingSoundContext(messageID: mention, localAci: nil)?.mentionsSelf, false)
    }

    func testAnUnmutedGroupIsEligible() throws {
        let conversation = try groupConversation()
        let message = try insertMessage(conversation, body: "Rent is due")

        XCTAssertEqual(try store().incomingSoundContext(messageID: message, localAci: own)?.isSoundEligible, true)
    }

    func testAnOutgoingOrUnknownMessageHasNoContext() throws {
        let conversation = try directConversation()
        let outgoing = try insertMessage(conversation, body: "On my way", direction: "outgoing")

        XCTAssertNil(try store().incomingSoundContext(messageID: outgoing, localAci: own))
        XCTAssertNil(try store().incomingSoundContext(messageID: UUID().uuidString, localAci: own))
    }

    func testTheMentionRuleNeedsANonBlankName() {
        XCTAssertTrue(IncomingSoundContext.mentions("hi @Jonas!", ownName: "jonas"))
        XCTAssertFalse(IncomingSoundContext.mentions("hi Jonas", ownName: "Jonas"))
        XCTAssertFalse(IncomingSoundContext.mentions("hi @ everyone", ownName: "  "))
    }
}
