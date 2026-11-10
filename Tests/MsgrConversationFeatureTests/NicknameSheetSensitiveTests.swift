import Foundation
import XCTest

/// MSGR-18.5-IOS review: the nickname sheet is a `.sheet`, presented in its own controller outside the contact
/// profile's `.msgrSensitiveScreen(.conversation)` container, so it must register as `.conversation` itself — it shows
/// the private nickname being typed, the peer's profile name or username and the preview card.
final class NicknameSheetSensitiveTests: XCTestCase {
    func testTheNicknameSheetRegistersAsTheSensitiveConversationScreen() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/MsgrConversationFeature/ContactProfileNicknameSheet.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let start = try XCTUnwrap(
            text.range(of: "struct ContactProfileNicknameSheet: View"),
            "ContactProfileNicknameSheet is not declared"
        )
        let rest = text[start.upperBound...]
        let end = rest.range(of: "\nstruct ")?.lowerBound ?? rest.endIndex
        XCTAssertTrue(
            rest[..<end].contains(".msgrSensitiveScreen(.conversation)"),
            "ContactProfileNicknameSheet is not covered by the secure container"
        )
    }
}
