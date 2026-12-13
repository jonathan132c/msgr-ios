import Foundation
@testable import MsgrConversationFeature
import MsgrStorage
import XCTest

/// MSGR-32.5-IOS: the inspector's copy, pure — the artboard's strings spelled once (design/msgr/iPadGroupInfo.dc.html).
final class GroupInfoInspectorPresenterTests: XCTestCase {
    func testTheMemberLineAddsTheAdminClauseOnlyForAnAdmin() {
        XCTAssertEqual(GroupInfoPresenter.inspectorMemberLine(count: 18, isAdmin: true), "18 members · you’re an admin")
        XCTAssertEqual(GroupInfoPresenter.inspectorMemberLine(count: 18, isAdmin: false), "18 members")
        XCTAssertEqual(GroupInfoPresenter.inspectorMemberLine(count: 1, isAdmin: false), "1 member")
        XCTAssertEqual(GroupInfoPresenter.membersHeader(count: 18), "18 members")
    }

    func testTheMuteLabelReadsMuteThenMuted() {
        XCTAssertEqual(GroupInfoPresenter.muteLabel(isMuted: false), "Mute")
        XCTAssertEqual(GroupInfoPresenter.muteLabel(isMuted: true), "Muted")
    }

    func testTheGroupLinkValueNamesAdminApprovalOnlyWhileTheLinkNeedsIt() {
        var info = GroupInfoFixture.info
        XCTAssertNotNil(info.inviteLink)
        info.inviteLinkApproval = true
        XCTAssertEqual(GroupInfoPresenter.inspectorLinkValue(info), "Admin approval")
        info.inviteLinkApproval = false
        XCTAssertEqual(GroupInfoPresenter.inspectorLinkValue(info), "On")
        info.inviteLink = nil
        XCTAssertEqual(GroupInfoPresenter.inspectorLinkValue(info), "Off")
    }

    func testTheActionTilesAreAudioVideoMuteSearchWithCallsWaitingForGroupCalls() {
        let tiles = GroupInfoPresenter.inspectorActions
        XCTAssertEqual(tiles.map(\.label), ["Audio", "Video", "Mute", "Search"])
        XCTAssertEqual(tiles.map(\.isEnabled), [false, false, true, true])
        XCTAssertEqual(Set(tiles.map(\.identifier)).count, 4)
        XCTAssertTrue(tiles.allSatisfy { $0.identifier.hasPrefix("group-inspector-action-") })
    }

    func testTheHeaderAndCloseCopyNameTheGroupOrTheContact() {
        XCTAssertEqual(GroupInfoPresenter.inspectorTitle(isGroup: true), "Group info")
        XCTAssertEqual(GroupInfoPresenter.inspectorTitle(isGroup: false), "Contact info")
        XCTAssertEqual(GroupInfoPresenter.closeLabel(isGroup: true), "Close group info")
        XCTAssertEqual(GroupInfoPresenter.closeLabel(isGroup: false), "Close contact info")
        XCTAssertEqual(GroupInfoPresenter.hideChatInfo, "Hide chat info")
        XCTAssertEqual(GroupInfoPresenter.seeAll, "See all")
    }

    func testThePreviewShowsTheFirstThreeMembersWithTheirRole() {
        let members = (0 ..< 6).map {
            GroupInfoMember(
                id: "m\($0)", name: "Member \($0)", label: nil, isAdmin: $0 == 1, isSelf: $0 == 0,
                allowsScreenshots: $0 == 2
            )
        }
        let preview = GroupInfoPresenter.previewMembers(members)
        XCTAssertEqual(preview.map(\.id), ["m0", "m1", "m2"])
        XCTAssertEqual(preview.map(GroupInfoPresenter.inspectorRole), ["", "Admin", ""])
        XCTAssertEqual(GroupInfoPresenter.previewMembers(Array(members.prefix(2))).count, 2)
        // MSGR-33.7-IOS: the one-element row reads the warning dot as its label's last phrase, only when flagged.
        XCTAssertEqual(GroupInfoPresenter.inspectorMemberLabel(members[2]), "Member 2, Allows screenshots")
        XCTAssertEqual(GroupInfoPresenter.inspectorMemberLabel(members[1]), "Member 1, Admin")
    }
}
