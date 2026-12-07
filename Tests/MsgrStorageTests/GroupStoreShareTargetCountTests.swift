import Foundation
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-11.223-IOS: the camera's Send to sheet counts every group's non-pending members in ONE read
/// (`GroupStore.memberCountsByConversation`) instead of loading one roster per chat; the counts equal what the
/// per-chat roster load gave.
final class GroupStoreShareTargetCountTests: XCTestCase {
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

    private static func aci(_ index: Int) -> String {
        String(format: "00000000-0000-4000-8000-%012d", index)
    }

    private static func members(_ count: Int, pending: Int = 0) -> [GroupMember] {
        (0 ..< count).map { GroupMember(aci: aci($0 + 10), role: $0 == 0 ? .admin : .member) }
            + (0 ..< pending).map { GroupMember(aci: aci($0 + 90), role: .pending) }
    }

    func testCountsOnlyNonPendingMembersPerGroupConversation() throws {
        let store = try GroupStore(database: XCTUnwrap(database))
        let tenants = try store.save(GroupRecord(
            id: UUID().uuidString, key: nil, revision: 1, name: "Tenants Union", members: Self.members(5, pending: 2)
        ))
        let club = try store.save(GroupRecord(
            id: UUID().uuidString, key: nil, revision: 1, name: "book club", members: Self.members(3)
        ))
        let waiting = try store.save(GroupRecord(
            id: UUID().uuidString, key: nil, revision: 1, name: "Only pending", members: Self.members(0, pending: 2)
        ))

        let counts = try store.memberCountsByConversation()

        XCTAssertEqual(counts, [tenants: 5, club: 3, waiting: 0], "pending members are never counted")
        for id in [tenants, club, waiting] {
            let roster = try XCTUnwrap(store.group(conversationID: id)).members.filter { $0.role != .pending }
            XCTAssertEqual(counts[id], roster.count, "same count as the roster load")
        }
        XCTAssertNil(counts["not-a-group"], "a conversation that is not a group is absent")
    }

    func testNoGroupsCountsNothing() throws {
        XCTAssertEqual(try GroupStore(database: XCTUnwrap(database)).memberCountsByConversation(), [:])
    }
}
