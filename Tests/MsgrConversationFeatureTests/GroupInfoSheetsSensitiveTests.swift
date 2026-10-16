import Foundation
import XCTest

/// MSGR-6.3-IOS review: a `.sheet` is presented in its own controller, outside the Group info screen's
/// `.msgrSensitiveScreen(.conversation)` container, so every Group info sheet (Edit: the name and description; Invite
/// link: the join link; Mentions / Search: decrypted bodies and sender names) must register as `.conversation` itself.
final class GroupInfoSheetsSensitiveTests: XCTestCase {
    private static let sheets = ["GroupEditSheet", "InviteLinkSheet", "GroupMatchesSheet"]

    func testEveryGroupInfoSheetRegistersAsTheSensitiveConversationScreen() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/MsgrConversationFeature/GroupInfoSheets.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        for sheet in Self.sheets {
            let body = try XCTUnwrap(Self.declaration(of: sheet, in: text), "\(sheet) is not declared")
            XCTAssertTrue(
                body.contains(".msgrSensitiveScreen(.conversation)"),
                "\(sheet) is not covered by the secure container"
            )
        }
    }

    /// The source of `struct name: View`, up to the next top-level declaration.
    private static func declaration(of name: String, in text: String) -> Substring? {
        guard let start = text.range(of: "struct \(name): View") else { return nil }
        let rest = text[start.upperBound...]
        let end = rest.range(of: "\nstruct ")?.lowerBound ?? rest.endIndex
        return rest[..<end]
    }
}
