import Foundation
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrStorage
import XCTest

/// MSGR-6.3-IOS: the shell's invite-link parsing (only `<base>/g/<32 hex>` on the base host reaches
/// `POST /groups/join`) and the live seam's mapping of a stored group to the screen's `GroupInfo`.
final class GroupInviteLinkTests: XCTestCase {
    private let base = URL(string: "https://chat.example")

    func testOnlyAnInviteLinkOnTheBaseHostYieldsALinkId() throws {
        let base = try XCTUnwrap(base)
        let id = "0123456789ABCDEF0123456789abcdef"
        func parse(_ string: String) throws -> String? {
            try GroupInviteLink.linkId(from: XCTUnwrap(URL(string: string)), base: base)
        }
        XCTAssertEqual(try parse("https://chat.example/g/\(id)"), id.lowercased())
        XCTAssertEqual(try parse("https://CHAT.example/g/\(id)/"), id.lowercased())
        XCTAssertNil(try parse("https://evil.example/g/\(id)"), "another host joined")
        XCTAssertNil(try parse("http://chat.example/g/\(id)"), "a cleartext link joined")
        XCTAssertNil(try parse("https://chat.example/u/\(id)"))
        XCTAssertNil(try parse("https://chat.example/g/\(id)/extra"))
        XCTAssertNil(try parse("https://chat.example/g/0123"), "a short id")
        XCTAssertNil(try parse("https://chat.example/g/zz23456789abcdef0123456789abcdef"), "a non-hex id")
    }

    func testTheStoredGroupMapsToTheScreensInfo() throws {
        let base = try XCTUnwrap(base)
        let snapshot = GroupInfoSnapshot(
            groupID: "g",
            conversationID: "c",
            name: "Tenants Union",
            description: "Building updates and meeting notes",
            timerSeconds: 2_419_200,
            permissions: .defaults,
            inviteLinkId: "0123456789abcdef0123456789abcdef",
            inviteLinkApproval: true,
            membership: .member,
            members: [
                GroupMemberSnapshot(memberID: "me", name: nil, label: "Floor 3 rep", role: .admin, isSelf: true),
                GroupMemberSnapshot(memberID: "iv", name: "Ines Vidal", label: nil, role: .admin, isSelf: false),
                GroupMemberSnapshot(memberID: "x", name: nil, label: nil, role: .member, isSelf: false),
                GroupMemberSnapshot(memberID: "p", name: "Priya Nair", label: nil, role: .pending, isSelf: false),
            ]
        )

        let info = LiveConversationMessaging.info(snapshot, baseURL: base)

        XCTAssertEqual(info.memberCount, 3, "a pending joiner was counted")
        XCTAssertEqual(info.members.map(\.name), ["You", "Ines Vidal", "Unknown"])
        XCTAssertEqual(info.members.map(\.isAdmin), [true, true, false])
        XCTAssertEqual(info.requests.map(\.name), ["Priya Nair"])
        XCTAssertEqual(info.inviteLink?.absoluteString, "https://chat.example/g/0123456789abcdef0123456789abcdef")
        XCTAssertTrue(info.isAdmin)
        XCTAssertFalse(info.isPending)
        XCTAssertEqual(GroupInfoPresenter.inviteLinkValue(info), "Admin approval on")
    }

    func testAPendingJoinerSeesTheWaitingState() throws {
        let snapshot = GroupInfoSnapshot(
            groupID: "g",
            conversationID: "c",
            name: nil,
            description: "",
            timerSeconds: 0,
            permissions: .defaults,
            inviteLinkId: nil,
            inviteLinkApproval: true,
            membership: .pending,
            members: [GroupMemberSnapshot(memberID: "me", name: nil, label: nil, role: .pending, isSelf: true)]
        )
        let info = try LiveConversationMessaging.info(snapshot, baseURL: XCTUnwrap(base))
        XCTAssertTrue(info.isPending)
        XCTAssertEqual(info.name, "Unknown")
        XCTAssertEqual(info.requests, [], "this account was listed as its own request")
        XCTAssertEqual(GroupJoinBanner.text(.pending), "Waiting for an admin to approve")
    }
}
