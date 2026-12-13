import Foundation
@testable import MsgrConversationFeature
import MsgrStorage
import XCTest

/// MSGR-33.7-IOS: Add members' rows carry each candidate's screenshot flag (the row view draws the dot from it), and
/// keep it after the person is added (the row turns into "Already in this group").
@MainActor
final class AddMembersScreenshotWarningTests: XCTestCase {
    private static let people = AddMemberContacts.matched([
        AddMemberCandidate(id: "amir", name: "Amir Nasser", allowsScreenshots: true),
        AddMemberCandidate(id: "mara", name: "Mara Okafor"),
    ])

    private func makeModel() async -> AddMembersModel {
        let now = AddMembersPeople.now
        let model = AddMembersModel(
            conversationID: "group",
            groupName: "Tenants Union",
            memberCount: 248,
            groups: ScriptedAddGroups(contacts: Self.people, granted: Self.people),
            now: { now },
            calendar: AddMembersPeople.utc
        )
        await model.load()
        model.tab = .contacts
        return model
    }

    func testEachRowCarriesItsCandidatesFlag() async {
        let model = await makeModel()

        XCTAssertEqual(model.rows.map(\.id), ["amir", "mara"])
        XCTAssertEqual(model.rows.map(\.allowsScreenshots), [true, false])
    }

    /// The chip's button label replaces the dot's own, so the label itself must end with the dot's phrase.
    func testAChipReadsTheDotOnlyWhenThePersonAllowsScreenshots() {
        XCTAssertEqual(
            AddMembersPresenter.chipLabel(name: "Amir Nasser", allowsScreenshots: true),
            "Remove Amir, Allows screenshots"
        )
        XCTAssertEqual(AddMembersPresenter.chipLabel(name: "Mara Okafor", allowsScreenshots: false), "Remove Mara")
    }

    func testTheFlagSurvivesBeingAdded() async {
        let model = await makeModel()
        model.toggle("amir")
        await model.confirm()?.value

        let amir = model.rows.first { $0.id == "amir" }
        XCTAssertEqual(amir?.isMember, true, "the add did not complete")
        XCTAssertEqual(amir?.allowsScreenshots, true, "marking the person joined dropped their flag")
    }
}
