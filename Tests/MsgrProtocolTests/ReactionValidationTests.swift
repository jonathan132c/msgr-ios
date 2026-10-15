import Foundation
import MsgrProtocol
import XCTest

final class ReactionValidationTests: XCTestCase {
    func testHostileReactionTextIsUnsupported() throws {
        for emoji in [
            "Read · 14:02",
            String(repeating: "a", count: 10000),
            "a",
            "1",
            "👍👍",
            "👍\u{202E}",
            "👍" + String(repeating: "\u{0301}", count: 100),
        ] {
            let wire: [String: Any] = [
                "v": 1,
                "kind": "reaction",
                "timestamp": 2,
                "targetTimestamp": 1,
                "targetAuthorAci": "peer",
                "emoji": emoji,
            ]
            let data = try JSONSerialization.data(withJSONObject: wire)
            XCTAssertEqual(ContentDocument.decode(data), .unsupported(timestamp: 2), emoji)
        }
    }

    func testLegitimateEmojiRoundTrip() {
        for emoji in ["👍", "❤️", "👍🏽", "👨‍👩‍👧‍👦", "🇨🇦", "1️⃣", "🏳️‍🌈", "👩🏽‍💻"] {
            let reaction = ContentDocument.reaction(
                timestamp: 2,
                target: .init(timestamp: 1, authorAci: "peer"),
                emoji: emoji,
                remove: false
            )
            XCTAssertEqual(ContentDocument.decode(reaction.encoded()), reaction, emoji)
        }
    }
}
