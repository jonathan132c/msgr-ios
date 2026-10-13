@testable import MsgrChatsFeature
import MsgrDesign
import SwiftUI
import XCTest

/// AC6, the deterministic leg: the roles the acceptance criterion names resolve to the design's values. The simulator
/// leg (ChatListUITests) samples the same colors from a screenshot.
final class ChatListStyleTests: XCTestCase {
    private func assertColor(
        _ color: Color,
        _ hex: UInt32,
        _ role: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let resolved = color.resolve(in: EnvironmentValues())
        let expected = [(hex >> 16) & 0xFF, (hex >> 8) & 0xFF, hex & 0xFF].map { Float($0) / 255 }
        let actual = [resolved.red, resolved.green, resolved.blue]
        for (channel, (want, got)) in zip(["red", "green", "blue"], zip(expected, actual)) {
            XCTAssertEqual(got, want, accuracy: 0.5 / 255, "\(role) \(channel)", file: file, line: line)
        }
    }

    func testSearchFieldBackgroundIs1F262A() {
        assertColor(ChatListStyle.searchBackground, 0x1F262A, "searchBackground")
    }

    func testSelectedChipIsC8F169On111A00() {
        assertColor(ChatListStyle.selectedChipFill, 0xC8F169, "selectedChipFill")
        assertColor(ChatListStyle.selectedChipText, 0x111A00, "selectedChipText")
    }

    func testFabIs56PointsInTheAccent() {
        XCTAssertEqual(ChatListStyle.fabSize, 56)
        assertColor(ChatListStyle.fabFill, 0xC8F169, "fabFill")
    }

    func testTitleUsesTheDisplayFamily() {
        XCTAssertEqual(ChatListStyle.titleFamily, MsgrFont.display)
        XCTAssertEqual(ChatListStyle.titleFamily, "Bricolage Grotesque")
        XCTAssertEqual(ChatListStyle.titleSize, 32)
    }

    func testRowGeometryMatchesTheArtboard() {
        XCTAssertEqual(ChatListStyle.rowHeight, 68)
        XCTAssertEqual(ChatListStyle.avatarSize, 48)
        XCTAssertEqual(ChatListStyle.avatarCornerRadius, ChatListStyle.avatarSize / 2, "the avatar is a circle")
        XCTAssertEqual(ChatListStyle.nameSize, 16)
        XCTAssertEqual(ChatListStyle.searchCornerRadius, 16)
        XCTAssertGreaterThanOrEqual(ChatListStyle.minHitTarget, 44)
    }

    /// MSGR-2.7-IOS: the verified check is the header's accent check at the header's 16 pt.
    func testTheVerifiedCheckIsTheAccentAt16Points() {
        assertColor(ChatListStyle.verified, 0xC8F169, "verified")
        XCTAssertEqual(ChatListStyle.verifiedIconSize, 16)
        XCTAssertEqual(ChatListStyle.verifiedIconSize, MsgrMetric.verifiedIconSize)
    }

    func testAvatarTintsAreTheArtboardPairs() {
        let tints = MsgrColor.avatarTints
        XCTAssertEqual(tints.count, 5)
        assertColor(tints[0].background, 0x2B3A1C, "tint 0 background")
        assertColor(tints[0].foreground, 0xC8F169, "tint 0 foreground")
        assertColor(tints[3].foreground, 0x9BD3F5, "tint 3 foreground")
        assertColor(tints[4].foreground, 0xD8B4F5, "tint 4 foreground")
    }
}
