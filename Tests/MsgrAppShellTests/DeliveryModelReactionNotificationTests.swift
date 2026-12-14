import Foundation
@testable import MsgrAppShell
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-19.5-IOS AC1 / AC2 / AC3 / AC5 on the app's side: `DeliveryModel.reaction` (the coordinator's `onReaction`)
/// posts the local notification while the app is not active and shows the in-app banner over any other chat while it
/// is, both titled with the reactor's name over the emoji's copy (MSGR-5.26-IOS: "<name> liked / disliked / loves /
/// reacted to your message") — and nothing for a reaction the user is not owed. Red before the fix: the model had no
/// reaction path at all.
@MainActor
final class DeliveryModelReactionNotificationTests: XCTestCase {
    private var fixture: ShellFixture?
    private let peer = "00000000-0000-4000-8000-000000000002"

    override func tearDown() async throws {
        fixture?.remove()
        fixture = nil
    }

    /// Bob's conversation with Mara Jennings and one of his own messages: a text, or with an attachment of `type`.
    private func seeded(_ fixture: ShellFixture, attachment type: String? = nil) throws -> (MessageStore, String) {
        let messages = MessageStore(database: fixture.database)
        let conversation = try ConversationStore(database: fixture.database).openOrCreateDirectConversation(aci: peer)
        try fixture.database.queue.write { db in
            try db.execute(
                sql: "UPDATE conversations SET title = 'Mara Jennings' WHERE id = ?", arguments: [conversation]
            )
        }
        if let type {
            try messages.insertOutgoingAttachment(
                conversationID: conversation, body: nil,
                attachments: [NewAttachment(
                    remoteID: nil, contentType: type, size: 1, digest: Data(count: 32), state: .failed
                )],
                timestamp: 100
            )
        } else {
            try messages.insertOutgoing(conversationID: conversation, body: "See you", quote: nil, timestamp: 100)
        }
        return (messages, conversation)
    }

    /// Mara's reaction (stored through the production apply) to Bob's message at 100, or `author`'s message.
    private func reaction(
        _ messages: MessageStore, at timestamp: Int64 = 200, author: String = "00000000-0000-4000-8000-000000000001",
        emoji: String = "❤️"
    ) throws -> ReactionNotice {
        let outcome = try messages.apply(
            .reaction(
                target: InteractionTarget(timestamp: 100, authorAci: author), emoji: emoji, remove: false,
                timestamp: timestamp
            ),
            guid: UUID().uuidString, sourceAci: peer, sourceDeviceId: 1, receivedAt: timestamp
        )
        guard case let .reactionApplied(_, notice?) = outcome else { throw CancellationError() }
        return notice
    }

    private func delivery(
        _ fixture: ShellFixture, notifier: RecordingNotifier?, previews: @escaping @Sendable () -> Bool? = { true }
    ) -> DeliveryModel {
        let parts = fixture.deliveryParts(profiles: nil)
        return DeliveryModel(
            client: fixture.server.client, makeParts: { _ in parts }, notifier: notifier,
            messagePreviews: previews, storedAppLock: { false }
        )
    }

    /// A backgrounded model whose delivery parts exist (the coordinator that calls `onReaction` was built).
    private func backgrounded(_ model: DeliveryModel) -> DeliveryModel {
        model.foreground()
        model.background()
        return model
    }

    private func unlocked(_ model: DeliveryModel, lock: AppLockController, visible: String? = nil) {
        model.appLock = lock
        model.foreground()
        var context = model.inAppBanner.context
        context.tabsVisible = true
        context.visibleConversationID = visible
        model.inAppBanner.updateContext(context)
    }

    /// Held here: the model references its app lock weakly, as in production.
    private var heldLock: AppLockController?

    private func lock() -> AppLockController {
        let lock = AppLockController(enabled: false, authenticator: ReactionAuthenticator())
        heldLock = lock
        return lock
    }

    // MARK: - Backgrounded: the system notification (AC1 / AC2)

    func testBackgroundedTheReactionPostsTheReactorsNameAndTheEmojisCopy() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let (messages, _) = try seeded(fixture)
        let notice = try reaction(messages)
        let sink = RecordingNotifier()
        let model = backgrounded(delivery(fixture, notifier: sink))

        await model.reaction(notice)

        XCTAssertEqual(sink.titles, ["Mara Jennings"])
        XCTAssertEqual(sink.previews, ["Mara Jennings loves your message"])
        XCTAssertEqual(sink.messageIDs, [notice.messageID], "the tap routes by the reacted message")
        XCTAssertEqual(sink.silents, [false])
        XCTAssertEqual(try messages.reactionNotification(for: notice)?.alreadyNotified, true, "announced once")

        await model.reaction(notice)
        XCTAssertEqual(sink.messageIDs.count, 1, "the same reaction notified twice")
    }

    /// MSGR-5.26-IOS: the copy follows the emoji, never the target — a photo and a file read "your message" too.
    func testBackgroundedAPhotoOrAFileSaysYourMessage() async throws {
        for type in ["image/png", "audio/mp4"] {
            let fixture = try ShellFixture()
            defer { fixture.remove() }
            let (messages, _) = try seeded(fixture, attachment: type)
            let sink = RecordingNotifier()

            try await backgrounded(delivery(fixture, notifier: sink)).reaction(reaction(messages))

            XCTAssertEqual(sink.previews, ["Mara Jennings loves your message"], type)
        }
    }

    /// MSGR-5.26-IOS: the stored emoji picks the local notification's copy.
    func testBackgroundedEachEmojiPostsItsCopy() async throws {
        for (emoji, body) in [
            ("👍", "Mara Jennings liked your message"), ("👎", "Mara Jennings disliked your message"),
            ("😂", "Mara Jennings reacted to your message"),
        ] {
            let fixture = try ShellFixture()
            defer { fixture.remove() }
            let (messages, _) = try seeded(fixture)
            let sink = RecordingNotifier()

            try await backgrounded(delivery(fixture, notifier: sink)).reaction(reaction(messages, emoji: emoji))

            XCTAssertEqual(sink.titles, ["Mara Jennings"], emoji)
            XCTAssertEqual(sink.previews, [body], emoji)
        }
    }

    /// AC5: the user's own reaction never resolves to a notification (sender = this account, not the chat's peer).
    func testTheUsersOwnReactionPostsNothing() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let (messages, conversation) = try seeded(fixture)
        let own = try XCTUnwrap(messages.snapshot(conversationID: conversation).messages.first?.id)
        let me = fixture.credential.aci
        try messages.recordOwnReaction(messageID: own, emoji: "👍", remove: false, localAci: me, at: 300)
        let sink = RecordingNotifier()

        let notice = ReactionNotice(messageID: own, reactorAci: me, reactedAt: 300)
        await backgrounded(delivery(fixture, notifier: sink)).reaction(notice)

        XCTAssertTrue(sink.messageIDs.isEmpty)
    }

    // MARK: - Open on another chat: the in-app banner (AC3)

    func testOpenOnAnotherChatTheReactionRaisesTheBannerWithTheSameTitleAndBody() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let (messages, conversation) = try seeded(fixture, attachment: "image/jpeg")
        let sink = RecordingNotifier()
        let model = delivery(fixture, notifier: sink, previews: { false })
        unlocked(model, lock: lock(), visible: "some-other-chat")
        let notice = try reaction(messages)

        await model.reaction(notice)
        await model.inAppBanner.settled()

        let banner = try XCTUnwrap(model.inAppBanner.current, "no banner for the reaction")
        XCTAssertEqual(banner.title, "Mara Jennings")
        XCTAssertEqual(banner.body, "Mara Jennings loves your message", "shown whatever Show message text says")
        XCTAssertEqual(banner.conversationID, conversation)
        XCTAssertEqual(banner.messageID, notice.messageID)
        XCTAssertTrue(sink.messageIDs.isEmpty, "the active app posted a system notification")
    }

    /// MSGR-5.26-IOS: the banner reads the stored emoji too (👎 over another chat, previews off).
    func testTheBannerUsesTheEmojisCopy() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let (messages, _) = try seeded(fixture)
        let model = delivery(fixture, notifier: RecordingNotifier(), previews: { false })
        unlocked(model, lock: lock(), visible: "some-other-chat")

        try await model.reaction(reaction(messages, emoji: "👎"))
        await model.inAppBanner.settled()

        let banner = try XCTUnwrap(model.inAppBanner.current, "no banner for the reaction")
        XCTAssertEqual(banner.title, "Mara Jennings")
        XCTAssertEqual(banner.body, "Mara Jennings disliked your message")
    }

    /// "That chat is not on screen": with the reacted conversation open, no banner (asserted after the decision).
    func testWithTheReactedChatOnScreenNoBannerShows() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let (messages, conversation) = try seeded(fixture)
        let model = delivery(fixture, notifier: nil)
        unlocked(model, lock: lock(), visible: conversation)

        try await model.reaction(reaction(messages))
        await model.inAppBanner.settled()

        XCTAssertNil(model.inAppBanner.current)
    }

    /// Each reaction is its own event (a replaced emoji shows again); the same one never shows twice.
    func testEachReactionShowsOnceAndIsNeverCountedAsAMessage() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let (messages, _) = try seeded(fixture)
        let model = delivery(fixture, notifier: nil)
        unlocked(model, lock: lock())
        let first = try reaction(messages, at: 200)

        await model.reaction(first)
        await model.inAppBanner.settled()
        XCTAssertEqual(model.inAppBanner.current?.count, 1)
        model.inAppBanner.dismiss()
        await model.reaction(first)
        await model.inAppBanner.settled()
        XCTAssertNil(model.inAppBanner.current, "the same reaction showed twice")

        let second = try reaction(messages, at: 300)
        await model.reaction(second)
        await model.inAppBanner.settled()
        XCTAssertEqual(model.inAppBanner.current?.body, "Mara Jennings loves your message")
        XCTAssertEqual(model.inAppBanner.current?.count, 1)
    }

    func testTheReactionPresentationIgnoresTheMessageCount() {
        let message = InAppBannerMessage(
            messageID: "m", conversationID: "c", title: " Mara Jennings ", preview: "Mara Jennings loves your message",
            isReaction: true
        )

        let presentation = InAppBannerPresenter.presentation(message, count: 3, previewsOn: false)

        XCTAssertEqual(presentation.title, "Mara Jennings")
        XCTAssertEqual(presentation.body, "Mara Jennings loves your message")
        XCTAssertEqual(presentation.count, 1)
        XCTAssertTrue(presentation.isReaction)
    }
}

private struct ReactionAuthenticator: DeviceOwnerAuthenticating {
    func canAuthenticate() -> Bool {
        true
    }

    func authenticate(reason _: String) async -> Bool {
        true
    }
}
