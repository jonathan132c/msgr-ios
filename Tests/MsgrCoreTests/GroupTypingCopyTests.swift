import MsgrCore
import XCTest

/// MSGR-22.4-IOS: the one group typing copy the chat row and the conversation screen both read.
final class GroupTypingCopyTests: XCTestCase {
    func testNoTypersHasNoCopy() {
        XCTAssertNil(GroupTypingCopy.text(firstNames: []))
    }

    func testOneTwoThenNPeople() {
        XCTAssertEqual(GroupTypingCopy.text(firstNames: ["Ines"]), "Ines is typing")
        XCTAssertEqual(GroupTypingCopy.text(firstNames: ["Ines", "Jonas"]), "Ines and Jonas are typing")
        XCTAssertEqual(GroupTypingCopy.text(firstNames: ["Ines", "Jonas", "Mara"]), "3 people are typing")
        XCTAssertEqual(GroupTypingCopy.text(firstNames: ["A", "B", "C", "D"]), "4 people are typing")
    }
}
