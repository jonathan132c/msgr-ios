import MsgrConversationFeature
import MsgrProtocol
import XCTest

/// MSGR-6.9-IOS: the persisted group row and Add members' done text share the same first-name rules.
final class GroupPresenterTextParityTests: XCTestCase {
    func testMemberCountsAndUnnamedMembersProduceIdenticalText() {
        let cases: [(names: [String], expected: String)] = [
            ([], "You added "),
            (["Mara Okafor"], "You added Mara"),
            (["Mara Okafor", "Jonas Reyes"], "You added Mara and Jonas"),
            (["Mara Okafor", "Jonas Reyes", "Dad"], "You added Mara, Jonas and Dad"),
            (["Mara Okafor", "Jonas Reyes", "Dad", "Amir Nasser"], "You added Mara, Jonas, Dad and Amir"),
            ([""], "You added Unknown"),
            (["", "   "], "You added Unknown and Unknown"),
            (["Jonas Reyes", "", "Mara Okafor"], "You added Jonas, Unknown and Mara"),
            ([" Mara   Okafor ", " Jonas  Reyes "], "You added Mara and Jonas"),
        ]
        for (names, expected) in cases {
            let row = GroupPresenterText.added(names: names.map { Optional($0) })
            let doneRow = AddMembersPresenter.systemRow(names: names)

            XCTAssertEqual(row, expected)
            XCTAssertEqual(doneRow, expected)
            XCTAssertEqual(doneRow, row)
        }
    }

    func testSurroundingNewlinesProduceIdenticalText() {
        let names = ["\n Mara Okafor \r\n", "\tJonas Reyes\n", " \n\t "]
        let row = GroupPresenterText.added(names: names.map { Optional($0) })
        let doneRow = AddMembersPresenter.systemRow(names: names)

        XCTAssertEqual(row, "You added Mara, Jonas and Unknown")
        XCTAssertEqual(doneRow, "You added Mara, Jonas and Unknown")
        XCTAssertEqual(doneRow, row)
    }

    func testTheGroupRowKeepsMembersWhoseNamesAreMissing() {
        XCTAssertEqual(GroupPresenterText.added(names: [nil]), "You added Unknown")
        XCTAssertEqual(GroupPresenterText.added(names: [nil, ""]), "You added Unknown and Unknown")
        XCTAssertEqual(
            GroupPresenterText.added(names: ["Jonas Reyes", nil, "Mara Okafor"]),
            "You added Jonas, Unknown and Mara"
        )
    }

    func testDoneBodyQuotesNormalizedGroupRow() {
        let names = ["\n Mara Okafor \r\n", "\tJonas Reyes\n"]
        let row = GroupPresenterText.added(names: names.map { Optional($0) })
        let body = AddMembersPresenter.doneBody(names: names)

        XCTAssertEqual(row, "You added Mara and Jonas")
        XCTAssertEqual(body, "The group now shows \"You added Mara and Jonas\".")
        XCTAssertEqual(body, "The group now shows \"\(row)\".")
    }

    func testJoinedCompatibilityPreservesPreparedStrings() {
        XCTAssertEqual(GroupPresenterText.joined([]), "")
        XCTAssertEqual(GroupPresenterText.joined([" Mara Okafor "]), " Mara Okafor ")
        XCTAssertEqual(GroupPresenterText.joined(["Mara Okafor", "Jonas Reyes"]), "Mara Okafor and Jonas Reyes")
        XCTAssertEqual(GroupPresenterText.joined(["Mara", "Jonas", "Dad"]), "Mara, Jonas and Dad")
        XCTAssertEqual(GroupPresenterText.joined(["Mara", "Jonas", "Dad", "Amir"]), "Mara, Jonas, Dad and Amir")
        XCTAssertEqual(GroupPresenterText.joined(["", "Jonas"]), " and Jonas")
    }

    func testFirstNameForwardersKeepConfirmationChipAndContactCopyConsistent() {
        let name = "\n Mara Okafor \r\n"

        XCTAssertEqual(AddMembersPresenter.firstName(name), "Mara")
        XCTAssertEqual(AddMembersPresenter.firstName(" \n\t "), "Unknown")
        XCTAssertEqual(AddMembersPresenter.joinedFirstNames([name, "Jonas Reyes"]), "Mara and Jonas")
        XCTAssertEqual(
            AddMembersPresenter.confirmTitle(names: [name, "Jonas Reyes"], groupName: "Tenants Union"),
            "Add Mara and Jonas to Tenants Union?"
        )
        XCTAssertEqual(AddMembersPresenter.removeLabel(name: name), "Remove Mara")
        XCTAssertEqual(ContactProfilePresenter.blockButtonTitle(name: name, isBlocked: false), "Block Mara")
        XCTAssertEqual(ContactProfilePresenter.blockConfirmTitle(name: name), "Block Mara?")
    }
}
