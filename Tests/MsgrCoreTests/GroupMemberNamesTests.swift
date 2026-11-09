import MsgrCore
import XCTest

/// MSGR-6.9-IOS: first names keep input order, unnamed members read Unknown, and lists use the shared grammar.
final class GroupMemberNamesTests: XCTestCase {
    func testNoMembersProduceAnEmptyList() {
        XCTAssertEqual(GroupMemberNames.joinedFirstNames([]), "")
    }

    func testOneMemberUsesTheirFirstName() {
        XCTAssertEqual(GroupMemberNames.joinedFirstNames(["Mara Okafor"]), "Mara")
    }

    func testTwoMembersJoinWithAnd() {
        XCTAssertEqual(GroupMemberNames.joinedFirstNames(["Mara Okafor", "Jonas Reyes"]), "Mara and Jonas")
    }

    func testThreeOrMoreMembersUseCommasThenAnd() {
        XCTAssertEqual(
            GroupMemberNames.joinedFirstNames(["Mara Okafor", "Jonas Reyes", "Dad"]),
            "Mara, Jonas and Dad"
        )
        XCTAssertEqual(
            GroupMemberNames.joinedFirstNames(["Mara Okafor", "Jonas Reyes", "Dad", "Amir Nasser"]),
            "Mara, Jonas, Dad and Amir"
        )
    }

    func testMissingEmptyAndBlankNamesAreUnknown() {
        XCTAssertEqual(GroupMemberNames.firstName(nil), "Unknown")
        XCTAssertEqual(GroupMemberNames.firstName(""), "Unknown")
        XCTAssertEqual(GroupMemberNames.firstName("   "), "Unknown")
        XCTAssertEqual(GroupMemberNames.firstName(" \t\r\n "), "Unknown")
        XCTAssertEqual(GroupMemberNames.joinedFirstNames([nil, ""]), "Unknown and Unknown")
        XCTAssertEqual(GroupMemberNames.joinedFirstNames([" \t\r\n "]), "Unknown")
    }

    func testMixedNamedAndUnnamedMembersKeepTheirOrder() {
        XCTAssertEqual(
            GroupMemberNames.joinedFirstNames(["Jonas Reyes", nil, "Mara Okafor", ""]),
            "Jonas, Unknown, Mara and Unknown"
        )
        XCTAssertEqual(GroupMemberNames.joinedFirstNames(["Dad", "Dad"]), "Dad and Dad")
    }

    func testSurroundingWhitespaceAndNewlinesAreTrimmedBeforeTakingTheFirstWord() {
        XCTAssertEqual(GroupMemberNames.firstName(" \t\nMara   Okafor \r\n"), "Mara")
        XCTAssertEqual(
            GroupMemberNames.joinedFirstNames(["\n Mara   Okafor \r\n", "\tJonas  Reyes\n"]),
            "Mara and Jonas"
        )
    }

    func testOnlyLiteralSpacesSeparateWordsWithinAName() {
        XCTAssertEqual(GroupMemberNames.firstName("Mara\tOkafor"), "Mara\tOkafor")
        XCTAssertEqual(GroupMemberNames.firstName("Mara\nOkafor"), "Mara\nOkafor")
    }

    func testJoiningPreparedStringsDoesNotExtractOrNormalizeNames() {
        XCTAssertEqual(GroupMemberNames.joined([]), "")
        XCTAssertEqual(GroupMemberNames.joined([" Mara Okafor "]), " Mara Okafor ")
        XCTAssertEqual(GroupMemberNames.joined(["Mara Okafor", "Jonas Reyes"]), "Mara Okafor and Jonas Reyes")
        XCTAssertEqual(GroupMemberNames.joined(["Mara", "Jonas", "Dad"]), "Mara, Jonas and Dad")
        XCTAssertEqual(GroupMemberNames.joined(["Mara", "Jonas", "Dad", "Amir"]), "Mara, Jonas, Dad and Amir")
        XCTAssertEqual(GroupMemberNames.joined(["", "Jonas"]), " and Jonas")
    }
}
