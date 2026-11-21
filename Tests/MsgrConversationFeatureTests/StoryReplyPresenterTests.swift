import Foundation
@testable import MsgrConversationFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-23.6-IOS: what the conversation shows of a story reply and a story reaction, on both sides — the quote line
/// ("Story · …" / "Your story · …" / "Story no longer available" at the story's expiry) and the reaction rows, named
/// only by the conversation's title. The end-to-end cases run over a real encrypted store.
final class StoryReplyPresenterTests: XCTestCase {
    private static let mara = "00000000-0000-4000-8000-000000000011"
    private static let story: Int64 = 1_767_303_000_000
    private static let expiry = story + 86_400_000
    private static let tomatoes = "First tomatoes of the year. Bring a bag Saturday."

    private let presenter: ConversationPresenter = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return ConversationPresenter(calendar: calendar, locale: Locale(identifier: "en_GB"), tintCount: 5)
    }()

    private func reply(
        _ direction: MessageDirection, _ excerpt: StoryExcerpt?, kind: MessageKind = .text,
        system: SystemMessageType? = nil, body: String = "Count me in"
    ) -> ConversationMessage {
        ConversationMessage(
            id: "m", direction: direction, kind: kind, systemType: system, timestamp: Self.story + 1, body: body,
            status: nil, quote: nil, story: StoryReplyPreview(excerpt: excerpt, expiresAt: Self.expiry)
        )
    }

    func testTheSendersReplyQuotesTheStorysFirstLineOrPhotoOrVideo() {
        let line = presenter.row(
            for: reply(.outgoing, .text(Self.tomatoes)), peerName: "Mara Okafor", now: Self.story
        )
        XCTAssertEqual(line.storyQuote, "Story · First tomatoes of the year. Bring a bag Saturday.")
        XCTAssertEqual(line.text, "Count me in")
        XCTAssertTrue(line.accessibilityLabel.contains("replying to Story · First tomatoes"))
        XCTAssertEqual(presenter.row(for: reply(.outgoing, .photo), peerName: "M").storyQuote, "Story · Photo")
        XCTAssertEqual(presenter.row(for: reply(.outgoing, .video), peerName: "M").storyQuote, "Story · Video")
        let afterExpiry = presenter.row(
            for: reply(.outgoing, .text(Self.tomatoes)), peerName: "M", now: Self.expiry + 1
        )
        XCTAssertEqual(
            afterExpiry.storyQuote,
            "Story · First tomatoes of the year. Bring a bag Saturday.",
            "the sender's record of what it replied to outlives the story"
        )
    }

    /// The author's side, measured at the expiry boundary on the injected clock.
    func testTheAuthorSeesYourStoryUntilItExpiresThenStoryNoLongerAvailable() {
        let incoming = reply(.incoming, .text(Self.tomatoes))
        XCTAssertEqual(
            presenter.row(for: incoming, peerName: "Rose", now: Self.expiry - 1).storyQuote,
            "Your story · First tomatoes of the year. Bring a bag Saturday."
        )
        XCTAssertEqual(
            presenter.row(for: incoming, peerName: "Rose", now: Self.expiry).storyQuote, "Story no longer available"
        )
        XCTAssertEqual(
            presenter.row(for: reply(.incoming, nil), peerName: "Rose", now: Self.story).storyQuote,
            "Your story",
            "a story this device never held still reads as the user's own"
        )
        XCTAssertNil(presenter.row(for: ConversationMessage(
            id: "p", direction: .incoming, kind: .text, systemType: nil, timestamp: 1, body: "plain", status: nil,
            quote: nil
        ), peerName: "Rose").storyQuote)
    }

    func testTheStoryReactionRowsReadForEachSide() {
        let received = presenter.row(
            for: reply(.incoming, nil, kind: .system, system: .storyReaction, body: "❤️"), peerName: "Rose Lee"
        )
        XCTAssertEqual(received.kind, .system)
        XCTAssertEqual(received.text, "Rose Lee reacted ❤️ to your story")
        XCTAssertTrue(received.isStoryReaction)
        XCTAssertEqual(MessageBubbleView.systemGlyph(for: received), "face.smiling")
        let sent = presenter.row(
            for: reply(.outgoing, nil, kind: .system, system: .storyReaction, body: "❤️"), peerName: "Mara Okafor"
        )
        XCTAssertEqual(sent.text, "You reacted ❤️ to Mara Okafor's story")
    }

    // MARK: - Over the encrypted store

    private func withStore(_ body: (MessageStore, StoryStore, String) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StoryReplyPresenterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        try ConversationStore(database: database).insertConversation(NewConversation(
            id: "mara", kind: .direct, title: "Mara Okafor", recipientAci: Self.mara
        ))
        try body(MessageStore(database: database), StoryStore(database: database), "mara")
    }

    /// AC1's conversation half: Rose's sent reply to Mara's tomatoes story and her ❤️, as her 1:1 shows them.
    func testTheSendersConversationShowsTheQuoteAndTheReactionRow() throws {
        try withStore { messages, stories, conversation in
            XCTAssertNil(try stories.receive(
                NewStory(timestamp: Self.story, body: Self.tomatoes, background: "#3E6B14", font: "display"),
                authorAci: Self.mara, guid: "story", receivedAt: Self.story
            ))
            let story = InteractionTarget(timestamp: Self.story, authorAci: Self.mara)
            _ = try messages.insertOutgoingStoryReply(
                conversationID: conversation, body: "Count me in", timestamp: Self.story + 10, story: story
            )
            try messages.recordOwnStoryReaction(
                conversationID: conversation, story: story, emoji: "❤️", timestamp: Self.story + 20
            )

            let rows = try presenter.rows(for: messages.snapshot(conversationID: conversation), now: Self.story + 30)

            XCTAssertEqual(rows.map(\.storyQuote), ["Story · First tomatoes of the year. Bring a bag Saturday.", nil])
            XCTAssertEqual(rows.map(\.text), ["Count me in", "You reacted ❤️ to Mara Okafor's story"])
        }
    }

    /// AC2's receive half: a ❤️ to this account's story from Mara lands as her reaction row in the 1:1.
    func testTheAuthorsConversationShowsTheReceivedReactionRow() throws {
        try withStore { messages, _, conversation in
            let ownStory = InteractionTarget(timestamp: 5, authorAci: UUID().uuidString.lowercased())
            let outcome = try messages.apply(
                .storyReaction(story: ownStory, emoji: "❤️", timestamp: 6),
                guid: "g", sourceAci: Self.mara, sourceDeviceId: 1, receivedAt: 7
            )
            guard case let .storedStoryReaction(_, stored) = outcome else {
                return XCTFail("unexpected \(outcome)")
            }
            XCTAssertEqual(stored, conversation, "in the existing 1:1 with Mara")
            let rows = try presenter.rows(for: messages.snapshot(conversationID: conversation))
            XCTAssertEqual(rows.map(\.text), ["Mara Okafor reacted ❤️ to your story"])
        }
    }
}
