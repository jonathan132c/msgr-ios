import Foundation
@testable import MsgrNotificationService
import MsgrStorage
import XCTest

/// MSGR-5.26-IOS: the ONE copy of a reaction notification's body, by the reaction's emoji — 👍 "<sender> liked your
/// message", 👎 "<sender> disliked your message", ❤️ "<sender> loves your message", any other emoji
/// "<sender> reacted to your message" — whatever the reacted message is, with `<sender>` the reacting contact's display
/// name. Red before the fix: the body named the TARGET ("liked your comment / photo / file") for every emoji.
final class ReactionNotificationCopyTests: XCTestCase {
    private func body(_ emoji: String) -> String {
        NotificationPayload.reactionBody(name: "Ana", emoji: emoji)
    }

    private func notification(title: String?, emoji: String, kind: ReactionTargetKind) -> ReactionNotification {
        ReactionNotification(
            notice: ReactionNotice(messageID: "m", reactorAci: "a", reactedAt: 1),
            conversationID: "c", title: title, emoji: emoji, kind: kind
        )
    }

    func testThumbsUpReadsLiked() {
        for emoji in ["👍", "👍🏻", "👍🏽", "👍🏿", "👍\u{FE0F}"] {
            XCTAssertEqual(body(emoji), "Ana liked your message", emoji)
        }
    }

    func testThumbsDownReadsDisliked() {
        for emoji in ["👎", "👎🏾", "👎\u{FE0F}"] {
            XCTAssertEqual(body(emoji), "Ana disliked your message", emoji)
        }
    }

    func testHeartReadsLoves() {
        for emoji in ["❤️", "\u{2764}", "\u{2764}\u{FE0E}", "\u{2764}\u{FE0F}"] {
            XCTAssertEqual(body(emoji), "Ana loves your message", emoji)
        }
    }

    /// Any other emoji reads "reacted to"; the rule is exact, so other hearts and ZWJ sequences fall back.
    func testAnyOtherEmojiFallsBackToReacted() {
        let others = ["😂", "🔥", "💙", "🧡", "❤️‍🔥", "👍\u{200D}🔥", "🇬🇧", "1️⃣", "😮"]
        for emoji in others {
            XCTAssertEqual(body(emoji), "Ana reacted to your message", emoji)
        }
    }

    func testTheSenderIsTheReactorsDisplayName() {
        let liked = NotificationPayload.reactionCopy(
            for: notification(title: "  Mara Jennings \n", emoji: "👍", kind: .photo)
        )
        XCTAssertEqual(liked.title, "Mara Jennings")
        XCTAssertEqual(liked.body, "Mara Jennings liked your message")

        for title in [nil, "", "  \n "] {
            let unknown = NotificationPayload.reactionCopy(for: notification(title: title, emoji: "😮", kind: .comment))
            XCTAssertEqual(unknown.title, "Unknown")
            XCTAssertEqual(unknown.body, "Unknown reacted to your message")
        }
    }

    /// The reacted message's kind no longer drives the copy: a comment, a photo and a file read the same.
    func testTheTargetKindNoLongerDrivesTheCopy() {
        for kind in [ReactionTargetKind.comment, .photo, .file] {
            let copy = NotificationPayload.reactionCopy(for: notification(title: "Mara", emoji: "❤️", kind: kind))
            XCTAssertEqual(copy.body, "Mara loves your message", "\(kind)")
        }
    }
}
