import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-33.17-IOS: the part 6 system row of a screenshot-requirement change as storage writes it — only when the STORED
/// VALUE changes, in the writer's own transaction, untyped, never an aci in its body.
final class MessageStoreScreenshotRowTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let own = "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d"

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

    private func chat(title: String? = "Mara") throws -> String {
        let id = try ConversationStore(database: XCTUnwrap(database)).openOrCreateDirectConversation(aci: Self.peer)
        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: "UPDATE conversations SET title = ? WHERE id = ?", arguments: [title, id])
        }
        return id
    }

    private struct Stored: Equatable {
        let body: String?
        let direction: String?
        let status: String?
        let kind: String?
        let systemType: String?
    }

    private func rows() throws -> [Stored] {
        try XCTUnwrap(database).queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT body, direction, status, kind, system_type FROM messages ORDER BY timestamp, rowid"
            ).map {
                Stored(
                    body: $0["body"], direction: $0["direction"], status: $0["status"], kind: $0["kind"],
                    systemType: $0["system_type"]
                )
            }
        }
    }

    private func bodies() throws -> [String?] {
        try rows().map(\.body)
    }

    private func peer(_ on: Bool, at timestamp: Int64, guid: String, _ store: MessageStore) throws {
        try store.applyScreenshotPolicy(peerAci: Self.peer, on: on, timestamp: timestamp, guid: guid, receivedAt: 1)
    }

    func testANewerPeerPolicyThatFlipsTheValueAddsOneUntypedRow() throws {
        _ = try chat()
        let store = try store()

        try peer(true, at: 100, guid: "a", store)

        XCTAssertEqual(
            try rows(),
            [Stored(
                body: "Mara requires screenshot blocking", direction: "incoming", status: nil, kind: "system",
                systemType: nil
            )]
        )
        try peer(false, at: 200, guid: "b", store)
        XCTAssertEqual(
            try bodies(),
            ["Mara requires screenshot blocking", "Mara stopped requiring screenshot blocking"]
        )
    }

    func testStaleEqualAndUnchangedPoliciesAddNothing() throws {
        let id = try chat()
        let store = try store()
        try peer(true, at: 200, guid: "a", store)

        try peer(false, at: 100, guid: "older", store)
        try peer(false, at: 200, guid: "equal", store)
        try peer(true, at: 300, guid: "same-value-newer", store)

        XCTAssertEqual(try rows().count, 1)
        XCTAssertTrue(try store.peerScreenshotRequirement(conversationID: id))
        let stamp = try XCTUnwrap(database).queue.read {
            try Int64.fetchOne(
                $0,
                sql: "SELECT peer_screenshot_requirement_at FROM conversations WHERE id = ?",
                arguments: [id]
            )
        }
        XCTAssertEqual(stamp, 300, "a same-value newer document still moves the stamp")
    }

    func testAFirstEverFalseWithNoStoredStampIsNotAChange() throws {
        _ = try chat()

        try peer(false, at: 50, guid: "a", store())

        XCTAssertEqual(try rows().count, 0)
    }

    func testABlankTitleNamesUnknownNeverTheAci() throws {
        _ = try chat(title: "  ")

        try peer(true, at: 100, guid: "a", store())

        XCTAssertEqual(try bodies(), ["Unknown requires screenshot blocking"])
    }

    func testAnUnknownAciRecordsOnlyItsGuid() throws {
        let store = try store()

        try peer(true, at: 100, guid: "stranger", store)

        XCTAssertTrue(try store.isProcessed(guid: "stranger"))
        XCTAssertEqual(try rows().count, 0)
    }

    func testAnOwnDevicesSyncAddsAnOutgoingYouRowOnlyWhenItFlipsTheOwnValue() throws {
        _ = try chat()
        let store = try store()

        try store.applyOwnScreenshotPolicySync(
            destinationAci: Self.peer, on: true, timestamp: 100, guid: "s1", receivedAt: 1
        )
        try store.applyOwnScreenshotPolicySync(
            destinationAci: Self.peer, on: true, timestamp: 200, guid: "s2", receivedAt: 1
        )

        XCTAssertEqual(
            try rows(),
            [Stored(
                body: "You required screenshot blocking", direction: "outgoing", status: "sent", kind: "system",
                systemType: nil
            )]
        )
    }

    func testTheLocalToggleAddsARowOnlyWhenTheValueFlips() throws {
        let id = try chat()
        let store = try store()

        try store.setOwnScreenshotRequirement(conversationID: id, on: false, timestamp: 10)
        XCTAssertEqual(try rows().count, 0, "turning off what was already off is no change")
        try store.setOwnScreenshotRequirement(conversationID: id, on: true, timestamp: 20)
        try store.setOwnScreenshotRequirement(conversationID: id, on: true, timestamp: 30)
        try store.setOwnScreenshotRequirement(conversationID: id, on: false, timestamp: 40)

        XCTAssertEqual(
            try bodies(), ["You required screenshot blocking", "You stopped requiring screenshot blocking"]
        )
        XCTAssertEqual(try rows().map(\.direction), ["outgoing", "outgoing"])
    }

    /// A text that re-teaches the requirement writes no row: only a policy document announces a change.
    func testATextRelearningTheRequirementWritesNoRow() throws {
        let id = try chat()

        try XCTUnwrap(database).queue.write { db in
            try MessageStore.raisePeerScreenshotRequirement(db, conversationID: id, timestamp: 100)
        }

        XCTAssertTrue(try store().peerScreenshotRequirement(conversationID: id))
        XCTAssertEqual(try rows().count, 0)
    }

    func testAGroupRefreshWritesTheRowOnlyForAConfirmedStoredGroupWhoseFlagChanged() throws {
        let groups = try GroupStore(database: XCTUnwrap(database))
        let groupID = "00000000-0000-4000-8000-0000000000ab"
        var record = GroupRecord(id: groupID, key: nil, revision: 1, name: "Tenants")
        XCTAssertNil(
            try groups.saveRefreshed(record, ownAci: Self.own, rowTimestamp: 1),
            "an unstored group is a baseline"
        )
        record.blockScreenshotters = true
        let id = try XCTUnwrap(groups.saveRefreshed(record, ownAci: Self.own, rowTimestamp: 2))
        XCTAssertNil(
            try groups.saveRefreshed(record, ownAci: Self.own, rowTimestamp: 3),
            "the same value is no change"
        )
        record.blockScreenshotters = false
        XCTAssertNotNil(try groups.saveRefreshed(record, ownAci: Self.own, rowTimestamp: 4))

        XCTAssertEqual(
            try bodies(),
            [
                "Screenshot blocking is now required in this group",
                "Screenshot blocking is no longer required in this group",
            ]
        )
        XCTAssertFalse(id.isEmpty)
    }

    func testAnUnconfirmedPlaceholderGroupIsABaselineNotAChange() throws {
        let groups = try GroupStore(database: XCTUnwrap(database))
        let groupID = "00000000-0000-4000-8000-0000000000ac"
        try groups.save(GroupRecord(id: groupID, key: nil, revision: 0, name: nil, serverConfirmed: false))

        let row = try groups.saveRefreshed(
            GroupRecord(id: groupID, key: nil, revision: 1, name: "Tenants", blockScreenshotters: true),
            ownAci: Self.own,
            rowTimestamp: 5
        )

        XCTAssertNil(row)
        XCTAssertEqual(try rows().count, 0)
    }

    /// AC3(b) on the admin's OTHER devices: the GET names no actor, but only an admin may change the flag, so when this
    /// account is the only admin (stored and fetched) the change is its own and reads "You …", outgoing.
    func testTheOnlyAdminsOtherDeviceSeesTheYouRowNotTheGroupRow() throws {
        let groups = try GroupStore(database: XCTUnwrap(database))
        var record = GroupRecord(
            id: "00000000-0000-4000-8000-0000000000ad", key: nil, revision: 1, name: "Tenants",
            members: [GroupMember(aci: Self.own, role: .admin), GroupMember(aci: Self.peer, role: .member)]
        )
        try groups.save(record)
        record.blockScreenshotters = true
        try groups.saveRefreshed(record, ownAci: Self.own, rowTimestamp: 2)
        record.blockScreenshotters = false
        try groups.saveRefreshed(record, ownAci: Self.own, rowTimestamp: 3)

        XCTAssertEqual(
            try bodies(), ["You required screenshot blocking", "You stopped requiring screenshot blocking"]
        )
        XCTAssertEqual(try rows().map(\.direction), ["outgoing", "outgoing"])
        XCTAssertEqual(try rows().map(\.status), ["sent", "sent"])
    }

    /// With another admin on either roster the change cannot be attributed, so a member, and a co-admin, see the group
    /// form.
    func testAnotherAdminOnTheRosterKeepsTheGroupForm() throws {
        let groups = try GroupStore(database: XCTUnwrap(database))
        let coAdmins = [GroupMember(aci: Self.own, role: .admin), GroupMember(aci: Self.peer, role: .admin)]
        var shared = GroupRecord(
            id: "00000000-0000-4000-8000-0000000000ae", key: nil, revision: 1, name: "Shared", members: coAdmins
        )
        try groups.save(shared)
        shared.blockScreenshotters = true
        try groups.saveRefreshed(shared, ownAci: Self.own, rowTimestamp: 2)
        var member = GroupRecord(
            id: "00000000-0000-4000-8000-0000000000af", key: nil, revision: 1, name: "Member",
            members: [GroupMember(aci: Self.peer, role: .admin), GroupMember(aci: Self.own, role: .member)]
        )
        try groups.save(member)
        member.blockScreenshotters = true
        try groups.saveRefreshed(member, ownAci: Self.own, rowTimestamp: 3)

        XCTAssertEqual(
            try bodies(),
            [
                "Screenshot blocking is now required in this group",
                "Screenshot blocking is now required in this group",
            ]
        )
        XCTAssertEqual(try rows().map(\.direction), ["incoming", "incoming"])
    }

    /// An admin promoted or demoted in the same fetch is not the ONLY admin on both rosters: the group form.
    func testAnAdminOnlyOnTheFetchedRosterKeepsTheGroupForm() throws {
        let groups = try GroupStore(database: XCTUnwrap(database))
        var record = GroupRecord(
            id: "00000000-0000-4000-8000-0000000000b0", key: nil, revision: 1, name: "Tenants",
            members: [GroupMember(aci: Self.own, role: .admin), GroupMember(aci: Self.peer, role: .admin)]
        )
        try groups.save(record)
        record.members = [GroupMember(aci: Self.own, role: .admin), GroupMember(aci: Self.peer, role: .member)]
        record.blockScreenshotters = true
        try groups.saveRefreshed(record, ownAci: Self.own, rowTimestamp: 2)

        XCTAssertEqual(try bodies(), ["Screenshot blocking is now required in this group"])
    }
}
