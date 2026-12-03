import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrDesign
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-6.3-IOS: the Group info screen's deterministic leg against design/msgr/Group.dc.html — the copy and values the
/// artboard draws for the seeded group, the permission rows in order, the style tokens, and @mention completion. The
/// simulator leg (GroupInfoUITests) checks the rendered screen.
final class GroupInfoPresenterTests: XCTestCase {
    func testTheArtboardGroupReadsAsDrawn() {
        let info = GroupInfoFixture.info
        XCTAssertEqual(
            GroupInfoPresenter.memberLine(count: info.memberCount, description: info.description),
            "248 members · Building updates and meeting notes"
        )
        let rows = GroupInfoPresenter.permissionRows(info)
        XCTAssertEqual(rows.map(\.title), ["Edit group info", "Add members", "Send messages", "Pin messages"])
        XCTAssertEqual(rows.map(\.value), ["Admins only", "All members", "All members", "Admins only"])
        XCTAssertEqual(rows.map(\.identifier), [
            "group-permission-edit-info",
            "group-permission-add-members",
            "group-permission-send-messages",
            "group-permission-pin-messages",
        ])
        XCTAssertEqual(GroupInfoPresenter.inviteLinkValue(info), "Admin approval on")
        XCTAssertEqual(GroupInfoPresenter.timerValue(info), "4 weeks")
        XCTAssertEqual(info.members.map(\.name), ["You", "Ines Vidal"])
        XCTAssertEqual(info.members.map(\.label), ["Floor 3 rep", "Treasurer"])
        XCTAssertTrue(info.members.allSatisfy(\.isAdmin))
        XCTAssertEqual(GroupInfoPresenter.actions.map(\.label), ["Call", "Mentions", "Search", "Poll"])
        XCTAssertEqual(GroupInfoPresenter.leave, "Leave group")
    }

    func testValuesForOtherStates() {
        XCTAssertEqual(GroupInfoPresenter.memberLine(count: 1, description: "  "), "1 member")
        var info = GroupInfoFixture.info
        info.inviteLinkApproval = false
        XCTAssertEqual(GroupInfoPresenter.inviteLinkValue(info), "Admin approval off")
        info.inviteLink = nil
        XCTAssertEqual(GroupInfoPresenter.inviteLinkValue(info), "Off")
        info.timerSeconds = 0
        XCTAssertEqual(GroupInfoPresenter.timerValue(info), "Off")
        XCTAssertEqual(GroupInfoPresenter.pendingText, "Waiting for an admin to approve")
        XCTAssertEqual(GroupInfoPresenter.failureText(GroupActionError.conflict), GroupInfoPresenter.conflictText)
        XCTAssertEqual(GroupInfoPresenter.failureText(GroupActionError.failed), GroupInfoPresenter.failedText)
    }

    func testEditIsOfferedToAdminsOrWhenMembersMayEdit() {
        var info = GroupInfoFixture.info
        XCTAssertTrue(info.canEditInfo)
        info.isAdmin = false
        XCTAssertFalse(info.canEditInfo, "a member edits an admins-only group")
        info.permissions.editInfo = .members
        XCTAssertTrue(info.canEditInfo)
        info.isPending = true
        XCTAssertFalse(info.canEditInfo, "a pending joiner edits")
    }

    func testMemberTilesMatchTheArtboard() {
        let info = GroupInfoFixture.info
        XCTAssertEqual(info.members.map(GroupInfoPresenter.avatarText), ["You", "IV"])
        // You: the accent on the green avatar tint (#2B3A1C / #F2F4F1); Ines: sky on navy (#1C2F3A / #9BD3F5).
        XCTAssertEqual(info.members.map { GroupInfoPresenter.tintIndex($0) }, [0, 3])
        XCTAssertEqual(GroupInfoPresenter.accessibilityLabel(info.members[1]), "Ines Vidal, Treasurer, Admin")
        // Tenants Union: rust (#3A2A1C / #FFB199).
        XCTAssertEqual(
            AvatarMonogram.tintIndex(for: GroupInfoFixture.conversationID, count: MsgrColor.avatarTints.count),
            2
        )
    }

    func testMentionCandidatesAndCompletion() {
        let names = ["Ines Vidal", "Priya Nair", "Mara Okafor"]
        XCTAssertEqual(GroupInfoPresenter.mentionCandidates(draft: "see you @", names: names), names)
        XCTAssertEqual(GroupInfoPresenter.mentionCandidates(draft: "hi @pr", names: names), ["Priya Nair"])
        XCTAssertEqual(GroupInfoPresenter.mentionCandidates(draft: "hi @nai", names: names), ["Priya Nair"])
        XCTAssertEqual(GroupInfoPresenter.mentionCandidates(draft: "hi pr", names: names), [])
        XCTAssertEqual(GroupInfoPresenter.mentionCandidates(draft: "@ines ok", names: names), [])
        XCTAssertEqual(GroupInfoPresenter.completing(draft: "thanks @in", with: "Ines Vidal"), "thanks @Ines Vidal ")
    }

    func testEveryVisualValueIsAToken() {
        XCTAssertEqual(GroupInfoStyle.screenBackground, MsgrColor.background)
        XCTAssertEqual(GroupInfoStyle.editForeground, MsgrColor.accent)
        XCTAssertEqual(GroupInfoStyle.memberLine, MsgrColor.muted)
        XCTAssertEqual(GroupInfoStyle.cardFill, MsgrColor.surface)
        XCTAssertEqual(GroupInfoStyle.actionFill, MsgrNeutralFill(disabled: MsgrColor.surface))
        XCTAssertEqual(GroupInfoStyle.rowDivider, MsgrColor.background)
        XCTAssertEqual(GroupInfoStyle.rowIcon, MsgrColor.accent)
        XCTAssertEqual(GroupInfoStyle.badge, MsgrColor.accent)
        XCTAssertEqual(GroupInfoStyle.leaveFill, MsgrColor.warnSoft)
        XCTAssertEqual(GroupInfoStyle.leaveForeground, MsgrColor.warn)
        XCTAssertEqual(GroupInfoStyle.avatarSize, 72, "the ticket's 72 pt avatar")
        XCTAssertEqual(GroupInfoStyle.avatarCornerRadius, 22)
        XCTAssertEqual(GroupInfoStyle.actionHeight, 60)
        XCTAssertEqual(GroupInfoStyle.permissionRowHeight, 48)
        XCTAssertEqual(GroupInfoStyle.linkRowHeight, 52)
        XCTAssertEqual(GroupInfoStyle.memberRowHeight, 56)
        XCTAssertEqual(GroupInfoStyle.memberAvatarSize, 40)
        XCTAssertEqual(GroupInfoStyle.badgeHeight, 24)
        XCTAssertEqual(GroupInfoStyle.leaveHeight, 48)
        XCTAssertGreaterThanOrEqual(GroupInfoStyle.headerHeight, MsgrMetric.minHitTarget)
    }

    /// `MsgrPressStyle` neither tints nor dims, so the edit sheet's Save carries its own disabled colour.
    func testADisabledEditActionIsMuted() {
        XCTAssertEqual(GroupInfoStyle.editActionForeground(isEnabled: true), MsgrColor.accent)
        XCTAssertEqual(GroupInfoStyle.editActionForeground(isEnabled: false), MsgrColor.muted)
    }
}
