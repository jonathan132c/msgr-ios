import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-6.19-IOS: a group text sent from another of the account's devices (a group `sentSync`) applied over a real
/// encrypted temp database — ONE outgoing, sent row in the HELD group's conversation, in the same transaction as its
/// guid; a replay adds nothing, and a group not held here writes nothing and invents no group.
final class MessageStoreGroupSyncTests: XCTestCase {
    private static let groupID = "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00"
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

    private func store() throws -> MessageStore {
        try MessageStore(database: XCTUnwrap(database))
    }

    private func holdGroup() throws -> String {
        try GroupStore(database: XCTUnwrap(database)).save(GroupRecord(
            id: Self.groupID, key: nil, revision: 1, name: "Tenants",
            members: [GroupMember(aci: Self.own, role: .admin, displayName: "Jonas")]
        ))
    }

    private func sentGroupText(_ groupID: String, body: String = "x", timer: Int? = nil) -> IncomingContent {
        .sentGroupText(groupID: groupID, timestamp: 90, body: body, quote: nil, expireTimerSeconds: timer)
    }

    private func count(_ table: String) throws -> Int {
        try XCTUnwrap(database).queue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? -1 }
    }

    func testAGroupSentSyncIsOneOutgoingSentRowInTheGroupsConversation() throws {
        let store = try store()
        let conversation = try holdGroup()

        let outcome = try store.apply(
            sentGroupText(Self.groupID.uppercased(), body: "from my laptop", timer: 30),
            guid: "s", sourceAci: Self.own, sourceDeviceId: 2, receivedAt: 91
        )

        guard case let .storedSentSync(id, conversationID) = outcome else { return XCTFail("unexpected \(outcome)") }
        XCTAssertEqual(conversationID, conversation)
        let message = try XCTUnwrap(store.snapshot(conversationID: conversation).messages.first)
        XCTAssertEqual(message.id, id)
        XCTAssertEqual(message.direction, .outgoing)
        XCTAssertEqual(message.status, .sent)
        XCTAssertEqual(message.body, "from my laptop")
        XCTAssertEqual(message.timestamp, 90)
        XCTAssertTrue(try store.unreadIncoming(conversationID: conversation).isEmpty, "our own message is never unread")
        XCTAssertTrue(try store.isProcessed(guid: "s"))
        XCTAssertEqual(try count("conversations"), 1, "a 1:1 conversation was filed")
    }

    /// Applies `content` from the own aci's device 2 under `guid`.
    private func applyOwn(_ content: IncomingContent, guid: String) throws -> IncomingApplyOutcome {
        try store().apply(content, guid: guid, sourceAci: Self.own, sourceDeviceId: 2, receivedAt: 1)
    }

    func testAReplayedGroupSentSyncAddsNothing() throws {
        _ = try holdGroup()
        _ = try applyOwn(sentGroupText(Self.groupID), guid: "a")

        XCTAssertEqual(try applyOwn(sentGroupText(Self.groupID), guid: "a"), .duplicate)
        XCTAssertEqual(
            try applyOwn(sentGroupText(Self.groupID), guid: "b"), .ignored, "the same copy under a new guid"
        )
        XCTAssertTrue(try store().isProcessed(guid: "b"))
        XCTAssertEqual(try count("messages"), 1)
    }

    func testAGroupSentSyncForAGroupNotHeldRecordsOnlyTheGuid() throws {
        let outcome = try applyOwn(sentGroupText(Self.groupID), guid: "u")

        XCTAssertEqual(outcome, .ignored)
        XCTAssertTrue(try store().isProcessed(guid: "u"))
        XCTAssertEqual(try count("messages"), 0)
        XCTAssertEqual(try count("groups"), 0, "a placeholder group was invented")
        XCTAssertEqual(try count("conversations"), 0, "a conversation was invented")
        XCTAssertEqual(try applyOwn(sentGroupText("not-a-group"), guid: "n"), .ignored)
    }
}
