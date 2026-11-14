@testable import MsgrConversationFeature
import XCTest

extension AddMembersModelTests {
    func testFixtureCandidateFlagsPreserveUsername() async throws {
        let recent = try XCTUnwrap(AddMembersPeople.recents.first { $0.id == "jonas" })
        let contact = try XCTUnwrap(AddMembersPeople.contacts.first { $0.id == recent.id })
        let groups = FixtureGroupManaging(addMembers: AddMembersFixture(
            recents: { [recent] },
            contacts: .matched([contact]),
            memberIDs: []
        ))

        let before = try await groups.addMemberCandidates(conversationID: "group")
        XCTAssertEqual(before.recents, [recent])
        XCTAssertEqual(before.contacts, .matched([contact]))
        let added = try await groups.addMembers([recent.id], conversationID: "group")
        XCTAssertEqual(added, [recent.name])
        let after = try await groups.addMemberCandidates(conversationID: "group")
        let joinedRecent = AddMemberCandidate(
            id: recent.id,
            name: recent.name,
            username: recent.username,
            lastMessagedAt: recent.lastMessagedAt,
            isMember: true
        )
        let joinedContact = AddMemberCandidate(
            id: contact.id,
            name: contact.name,
            username: contact.username,
            lastMessagedAt: contact.lastMessagedAt,
            isMember: true
        )
        XCTAssertEqual(after.recents, [joinedRecent])
        XCTAssertEqual(after.contacts, .matched([joinedContact]))
    }
}
