import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrNotificationService
@testable import MsgrProtocol
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-19.5-IOS through the PRODUCTION entry point, `NotificationServiceCore.didReceive`: Alice's REAL encrypted
/// reaction to one of Bob's own messages is pulled from Bob's relay stub, decrypted and committed by the app's own pull
/// path, and the relay's content-free alert is rewritten on the device as "Mara Jennings" / the reaction's copy
/// (MSGR-5.26-IOS: "… liked / disliked / loves / reacted to your message" by the emoji, whatever the target is).
/// A reaction to Alice's own message, or a removal, raises nothing (an empty content); a
/// reaction that fails to decrypt keeps the original alert. Red before the fix: every applied reaction was stored
/// unannounced, so each push showed the generic "New message" original.
@MainActor
final class ExtensionReactionNotificationTests: XCTestCase {
    private static let name = "Mara Jennings"

    /// Bob's fixture with "Show message text" on and no App lock unless told otherwise, Alice titled `name`.
    private func harness(
        _ fixture: VoIPPushFixture, previews: Bool = true, appLock: Bool = false
    ) throws -> (NotificationServiceHarness, String) {
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: previews, appLock: appLock)
        return try (harness, harness.titleConversation(Self.name))
    }

    private func photo(_ contentType: String) -> NewAttachment {
        NewAttachment(remoteID: nil, contentType: contentType, size: 1, digest: Data(count: 32), state: .failed)
    }

    // MARK: - AC1 / AC2: the rewritten notification

    func testAReactionToTheUsersTextIsRewrittenWithTheEmojisCopy() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let (harness, conversation) = try harness(fixture)
        let own = try fixture.messages.insertOutgoing(
            conversationID: conversation, body: "See you at 4", quote: nil, timestamp: 1000
        )
        let envelope = try await fixture.sealedReaction(target: 1000, author: fixture.bob.credential.aci)
        try fixture.serve([envelope])

        let delivered = try await harness.deliverContent(
            NotificationServiceHarness.request(userInfo: NotificationServiceHarness.relayPayload)
        )

        XCTAssertEqual(delivered.title, Self.name)
        XCTAssertEqual(delivered.body, "Mara Jennings loves your message")
        XCTAssertEqual(delivered.threadIdentifier, Self.name)
        XCTAssertNotNil(delivered.sound, "a reaction notification sounds like a message")
        XCTAssertEqual(delivered.userInfo.count, 1, "the metadata is the reacted message's local id only")
        XCTAssertEqual(delivered.userInfo[NotificationPayload.localMessageIDKey] as? String, own)
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1)
        let route = NotificationRoute()
        route.receive(messageID: own)
        let messages = fixture.messages
        let opened = await route.resolve { try messages.notificationConversation(messageID: $0) }
        XCTAssertEqual(opened, conversation, "the tap opens the reacted message's conversation")
    }

    /// MSGR-5.26-IOS: the copy follows the emoji, never the target — a photo and a file read "your message" too.
    func testAReactionToAPhotoOrAFileSaysYourMessage() async throws {
        for (contentType, body) in [
            ("image/jpeg", "Mara Jennings loves your message"), ("application/pdf", "Mara Jennings loves your message"),
        ] {
            let fixture = try await VoIPPushFixture()
            defer { fixture.bob.remove() }
            let (harness, conversation) = try harness(fixture)
            try fixture.messages.insertOutgoingAttachment(
                conversationID: conversation, body: nil, attachments: [photo(contentType)], timestamp: 1000
            )
            try await fixture.serve([fixture.sealedReaction(target: 1000, author: fixture.bob.credential.aci)])

            let delivered = try await harness.deliverContent()

            XCTAssertEqual(delivered.title, Self.name, contentType)
            XCTAssertEqual(delivered.body, body, contentType)
        }
    }

    /// MSGR-5.26-IOS: the REAL encrypted reaction's emoji picks the copy — 👍 liked, 👎 disliked, ❤️ loves, any
    /// other emoji "reacted to" — through the production rewrite.
    func testEachReactionEmojiPicksItsCopyInTheRewrittenAlert() async throws {
        for (emoji, body) in [
            ("👍", "Mara Jennings liked your message"), ("👎", "Mara Jennings disliked your message"),
            ("❤️", "Mara Jennings loves your message"), ("😂", "Mara Jennings reacted to your message"),
        ] {
            let fixture = try await VoIPPushFixture()
            defer { fixture.bob.remove() }
            let (harness, conversation) = try harness(fixture)
            try fixture.messages.insertOutgoing(
                conversationID: conversation, body: "See you at 4", quote: nil, timestamp: 1000
            )
            try await fixture.serve([
                fixture.sealedReaction(target: 1000, author: fixture.bob.credential.aci, emoji: emoji),
            ])

            let delivered = try await harness.deliverContent()

            XCTAssertEqual(delivered.title, Self.name, emoji)
            XCTAssertEqual(delivered.body, body, emoji)
        }
    }

    /// The copy carries no message text, so it is shown — like the title — with previews off and App lock on.
    func testThePreviewGateNeverHidesTheReactionCopy() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let (harness, conversation) = try harness(fixture, previews: false, appLock: true)
        try fixture.messages.insertOutgoing(conversationID: conversation, body: "Secret", quote: nil, timestamp: 1000)
        try await fixture.serve([fixture.sealedReaction(target: 1000, author: fixture.bob.credential.aci)])

        let delivered = try await harness.deliverContent()

        XCTAssertEqual(delivered.body, "Mara Jennings loves your message")
        XCTAssertFalse(visibleStrings(of: delivered).contains { $0.contains("Secret") }, "the reacted text leaked")
    }

    // MARK: - AC4: the wake stays content-free; the copy is composed after decryption

    func testTheWakePayloadCarriesNoNameReactionOrIDAndTheCopyComesFromTheStore() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let (harness, conversation) = try harness(fixture)
        let own = try fixture.messages.insertOutgoing(
            conversationID: conversation, body: "See you", quote: nil, timestamp: 1000
        )
        let envelope = try await fixture.sealedReaction(target: 1000, author: fixture.bob.credential.aci)
        try fixture.serve([envelope])
        let wake = NotificationServiceHarness.relayPayload

        let wakeText = "\(wake)"
        for secret in [Self.name, "Mara", "❤️", "liked", "loves", fixture.aliceAci, own] {
            XCTAssertFalse(wakeText.contains(secret), "the wake payload carries \(secret)")
        }
        XCTAssertFalse(envelope.content.isEmpty)
        XCTAssertNil(
            String(data: envelope.content, encoding: .utf8)?.range(of: "❤️"), "the relay saw the reaction in clear"
        )

        let delivered = try await harness.deliverContent(NotificationServiceHarness.request(userInfo: wake))

        XCTAssertEqual(
            delivered.body, "Mara Jennings loves your message", "composed on the device after decrypting"
        )
        let keys = Set(delivered.userInfo.keys.compactMap { $0 as? String })
        XCTAssertEqual(keys, [NotificationPayload.localMessageIDKey])
    }

    /// A reaction envelope that does not decrypt is never rewritten: the original content-free alert stands.
    func testAReactionThatFailsToDecryptKeepsTheOriginalAlert() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let (harness, conversation) = try harness(fixture)
        try fixture.messages.insertOutgoing(conversationID: conversation, body: "See you", quote: nil, timestamp: 1000)
        let sealed = try await fixture.sealedReaction(target: 1000, author: fixture.bob.credential.aci)
        let corrupt = IncomingEnvelope(
            guid: sealed.guid, type: sealed.type, sourceAci: sealed.sourceAci, sourceDeviceId: sealed.sourceDeviceId,
            timestamp: sealed.timestamp, content: Data(repeating: 7, count: sealed.content.count)
        )
        try fixture.serve([corrupt])

        let delivered = await harness.deliver()

        assertIsOriginalAlert(delivered)
        XCTAssertNil(try fixture.messages.newestOwedReaction(receivedSince: 0))
    }

    // MARK: - AC5: nothing for a reaction the user is not owed

    func testAReactionToThePeersOwnMessageHandsBackAnEmptyContent() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let (harness, conversation) = try harness(fixture)
        try ConversationStore(database: fixture.bob.database).insertMessage(NewMessage(
            id: UUID().uuidString.lowercased(), conversationID: conversation, timestamp: 1000, body: "Mine",
            direction: .incoming
        ))
        try await fixture.serve([fixture.sealedReaction(target: 1000, author: fixture.aliceAci)])

        let delivered = await harness.deliver(
            NotificationServiceHarness.request(userInfo: NotificationServiceHarness.relayPayload)
        )

        assertIsSilent(delivered)
    }

    func testARemovedReactionHandsBackAnEmptyContent() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let (harness, conversation) = try harness(fixture)
        try fixture.messages.insertOutgoing(conversationID: conversation, body: "See you", quote: nil, timestamp: 1000)
        let removal = try await fixture.sealedReaction(target: 1000, author: fixture.bob.credential.aci, remove: true)
        try fixture.serve([removal])

        let delivered = await harness.deliver()

        assertIsSilent(delivered)
    }

    // MARK: - One notification per reaction, whichever process stored it

    /// The app's alert-push wake stored the reaction first (posting nothing): the extension still announces it.
    func testAReactionTheAppsAlertWakeStoredIsAnnouncedByTheExtension() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let (harness, conversation) = try harness(fixture)
        try fixture.messages.insertOutgoing(conversationID: conversation, body: "See you", quote: nil, timestamp: 1000)
        try await fixture.serve([fixture.sealedReaction(target: 1000, author: fixture.bob.credential.aci)])
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: true, appLock: false)
        _ = try await app.handlePush(presentedRemotely: true)
        XCTAssertTrue(notifier.messageIDs.isEmpty, "an alert wake posted a banner beside the push")
        try fixture.serve([])

        let delivered = try await harness.deliverContent()

        XCTAssertEqual(delivered.body, "Mara Jennings loves your message")
    }

    /// A silent wake's app notification announced it: the extension's push for the same reaction shows nothing more.
    func testAReactionTheAppAnnouncedIsNeverAnnouncedAgain() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let (harness, conversation) = try harness(fixture)
        let own = try fixture.messages.insertOutgoing(
            conversationID: conversation, body: "See you", quote: nil, timestamp: 1000
        )
        try await fixture.serve([fixture.sealedReaction(target: 1000, author: fixture.bob.credential.aci)])
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: true, appLock: false)
        _ = try await app.handlePush()
        XCTAssertEqual(notifier.titles, [Self.name])
        XCTAssertEqual(notifier.previews, ["Mara Jennings loves your message"])
        XCTAssertEqual(notifier.messageIDs, [own])
        try fixture.serve([])

        let delivered = await harness.deliver(
            NotificationServiceHarness.request(userInfo: NotificationServiceHarness.relayPayload)
        )

        assertIsSilent(delivered)
    }

    // MARK: - The signal: production wiring hands the reaction to the shell

    func testLiveDeliveryPartsHandAReactionToOnReaction() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let conversation = try NotificationServiceHarness(fixture: fixture).titleConversation(Self.name)
        let own = try fixture.messages.insertOutgoing(
            conversationID: conversation, body: "See you", quote: nil, timestamp: 1000
        )
        try await fixture.serve([fixture.sealedReaction(target: 1000, author: fixture.bob.credential.aci)])
        let bob = fixture.bob
        let environment = AppEnvironment(
            baseURL: bob.server.client.baseURL, keychain: bob.keychain, database: bob.launch,
            preferences: PrivacyPreferencesCache(database: bob.launch),
            profiles: ProfileHub(database: bob.launch, baseURL: bob.server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(root: bob.directory.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
        let received = ReactionRecorder()
        var hooks = DeliveryModel.Hooks(afterDrain: {}, onNewText: { _ in }, onReplaced: {}, onAttachmentAcked: {})
        hooks.onReaction = { received.append($0) }

        let parts = try environment.makeDeliveryParts(
            hooks: hooks, client: bob.server.client, credential: bob.credential
        )
        _ = try await parts.coordinator.drain()

        XCTAssertEqual(received.notices.map(\.messageID), [own], "live delivery never handed the reaction on")
        XCTAssertEqual(received.notices.first?.reactorAci, fixture.aliceAci)
    }
}

/// Every notice `onReaction` received, in order.
final class ReactionRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [ReactionNotice] = []

    var notices: [ReactionNotice] {
        lock.withLock { received }
    }

    func append(_ notice: ReactionNotice) {
        lock.withLock { received.append(notice) }
    }
}
