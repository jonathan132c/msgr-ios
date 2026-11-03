import Foundation
import MsgrConversationFeature
import MsgrDesign
import XCTest

/// MSGR-6.5-IOS: Add members' copy as design/msgr/AddMembers.dc.html spells it, and the style's artboard values.
final class AddMembersPresenterTests: XCTestCase {
    func testTheButtonLabelForNoneOneAndMany() {
        XCTAssertEqual(AddMembersPresenter.addLabel(count: 0), "Select people to add")
        XCTAssertEqual(AddMembersPresenter.addLabel(count: 1), "Add 1 person")
        XCTAssertEqual(AddMembersPresenter.addLabel(count: 2), "Add 2 people")
        XCTAssertEqual(AddMembersPresenter.doneTitle(count: 1), "1 person added")
        XCTAssertEqual(AddMembersPresenter.doneTitle(count: 3), "3 people added")
    }

    func testNamesJoinLikeTheDesign() {
        XCTAssertEqual(AddMembersPresenter.joinedFirstNames(["Mara Okafor"]), "Mara")
        XCTAssertEqual(AddMembersPresenter.joinedFirstNames(["Mara Okafor", "Jonas Reyes"]), "Mara and Jonas")
        XCTAssertEqual(
            AddMembersPresenter.joinedFirstNames(["Mara Okafor", "Jonas Reyes", "Dad"]),
            "Mara, Jonas and Dad"
        )
        XCTAssertEqual(
            AddMembersPresenter.confirmTitle(names: ["Mara Okafor", "Jonas Reyes"], groupName: "Tenants Union"),
            "Add Mara and Jonas to Tenants Union?"
        )
        XCTAssertEqual(AddMembersPresenter.systemRow(names: ["Mara Okafor", "Jonas Reyes"]), "You added Mara and Jonas")
        XCTAssertEqual(AddMembersPresenter.removeLabel(name: "Mara Okafor"), "Remove Mara")
        XCTAssertEqual(AddMembersPresenter.firstName("   "), "Unknown")
    }

    func testTheArtboardsStaticCopy() {
        XCTAssertEqual(
            AddMembersPresenter.subtitle(groupName: "Tenants Union", memberCount: 248),
            "Tenants Union · 248 members"
        )
        XCTAssertEqual(AddMembersPresenter.subtitle(groupName: "Pair", memberCount: 1), "Pair · 1 member")
        XCTAssertEqual(
            AddMembersPresenter.contactsFootnote,
            "Only contacts who use the app are shown. Your address book is matched on this phone and never uploaded."
        )
        XCTAssertEqual(
            AddMembersPresenter.historyNote,
            "New members see messages from when they join, not earlier history."
        )
        XCTAssertEqual(AddMembersPresenter.noMatches(query: "jon"), "No one matches \"jon\"")
        XCTAssertEqual(
            AddMembersPresenter.rowLabel(name: "Mara Okafor", line: "Messaged today"),
            "Mara Okafor, Messaged today"
        )
        XCTAssertEqual(AddMembersPresenter.notAllowed, "Only admins can add members now")
        XCTAssertNil(AddMembersPresenter.findContactsText(.matched([])))
        XCTAssertNotNil(AddMembersPresenter.findContactsText(.limitedNoMatches))
    }

    func testRecencyIsJudgedOnTheInjectedClock() {
        let now = AddMembersPeople.now
        let calendar = AddMembersPeople.utc
        func line(_ secondsAgo: TimeInterval) -> String {
            AddMembersPresenter.recency(lastMessagedAt: AddMembersPeople.ms(secondsAgo), now: now, calendar: calendar)
        }
        XCTAssertEqual(line(60), "Messaged today")
        XCTAssertEqual(line(86400), "Messaged yesterday")
        XCTAssertEqual(line(2 * 86400), "Messaged this week")
        XCTAssertEqual(line(9 * 86400), "Messaged last week")
        XCTAssertEqual(line(30 * 86400), "Messaged a while ago")
    }

    func testTheStyleKeepsTheArtboardsMetricsAndHitTargets() {
        XCTAssertEqual(AddMembersStyle.rowHeight, 64)
        XCTAssertEqual(AddMembersStyle.titleSize, 24)
        XCTAssertEqual(AddMembersStyle.avatarSize, 44)
        XCTAssertEqual(AddMembersStyle.checkboxSize, 24)
        XCTAssertEqual(AddMembersStyle.buttonHeight, 52)
        XCTAssertGreaterThanOrEqual(AddMembersStyle.tabHeight, MsgrMetric.minHitTarget)
        XCTAssertGreaterThanOrEqual(AddMembersStyle.searchHeight, MsgrMetric.minHitTarget)
        XCTAssertEqual(AddMembersStyle.tabHeight + 2 * AddMembersStyle.tabsPadding, 48, "the control's height drifted")
    }
}
