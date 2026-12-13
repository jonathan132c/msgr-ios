import Foundation
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrStorage
import XCTest

/// MSGR-33.7-IOS: the shell maps each stored roster flag onto Group info's member rows; this account's own row takes
/// the shell's local setting (`ownAllowsScreenshots`) and never the stored (absent) profile flag of itself.
final class GroupInfoScreenshotMappingTests: XCTestCase {
    private func snapshot() -> GroupInfoSnapshot {
        GroupInfoSnapshot(
            groupID: "g",
            conversationID: "c",
            name: "Tenants",
            description: "",
            timerSeconds: 0,
            permissions: GroupPermissions(
                addMembers: .members,
                sendMessages: .members,
                editInfo: .admins,
                pinMessages: .admins
            ),
            inviteLinkId: nil,
            inviteLinkApproval: false,
            membership: .member,
            members: [
                GroupMemberSnapshot(memberID: "you", name: nil, label: nil, role: .admin, isSelf: true),
                GroupMemberSnapshot(
                    memberID: "ines",
                    name: "Ines Vidal",
                    label: nil,
                    role: .member,
                    isSelf: false,
                    allowsScreenshots: true
                ),
                GroupMemberSnapshot(memberID: "priya", name: "Priya Nair", label: nil, role: .member, isSelf: false),
            ]
        )
    }

    private func flags(_ info: GroupInfo) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: info.members.map { ($0.id, $0.allowsScreenshots) })
    }

    func testEachMemberCarriesItsStoredFlagAndTheOwnRowIsNeverTheStoredOne() throws {
        let base = try XCTUnwrap(URL(string: "https://msgr.example"))

        let off = LiveConversationMessaging.info(snapshot(), baseURL: base)
        XCTAssertEqual(flags(off), ["you": false, "ines": true, "priya": false])

        let on = LiveConversationMessaging.info(snapshot(), baseURL: base, ownAllowsScreenshots: true)
        XCTAssertEqual(flags(on), ["you": true, "ines": true, "priya": false], "the own row follows the local setting")
    }
}
