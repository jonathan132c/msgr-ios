import Foundation
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-23.15-IOS: the story composer's Send to card lists every server-confirmed, named group this account is a
/// member of — never a placeholder, a pending join or a group it left — with its non-pending member count.
final class GroupStoryAudienceTests: XCTestCase {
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

    func testOnlyConfirmedNamedMemberGroupsAreListedByNameWithTheirMemberCount() throws {
        let store = try GroupStore(database: XCTUnwrap(database))
        let tenants = "5E1B8A3C-0D2F-4B6A-9C7E-1F2A3B4C5D6E"
        try store.save(GroupRecord(
            id: tenants, key: nil, revision: 1, name: "Tenants Union", members: Self.members(5, pending: 2)
        ))
        try store.save(GroupRecord(
            id: UUID().uuidString, key: nil, revision: 1, name: "book club", members: Self.members(3)
        ))
        try store.save(GroupRecord(
            id: UUID().uuidString, key: nil, revision: 1, name: "Placeholder", members: Self.members(2),
            serverConfirmed: false
        ))
        try store.save(GroupRecord(
            id: UUID().uuidString, key: nil, revision: 1, name: "Asked to join", membership: .pending,
            members: Self.members(2)
        ))
        try store.save(GroupRecord(
            id: UUID().uuidString, key: nil, revision: 1, name: "Left", membership: .left, members: Self.members(2)
        ))
        try store.save(GroupRecord(id: UUID().uuidString, key: nil, revision: 1, name: "  ", members: Self.members(2)))
        try store.save(GroupRecord(id: UUID().uuidString, key: nil, revision: 1, name: nil, members: Self.members(2)))

        let listed = try store.storyAudiences()

        XCTAssertEqual(listed.map(\.name), ["book club", "Tenants Union"], "by name, case-insensitively")
        let row = try XCTUnwrap(listed.last)
        XCTAssertEqual(row.id, tenants.lowercased())
        XCTAssertEqual(row.memberCount, 5, "pending members are not counted")
    }

    func testNoGroupsListsNothing() throws {
        XCTAssertEqual(try GroupStore(database: XCTUnwrap(database)).storyAudiences(), [])
    }
}
