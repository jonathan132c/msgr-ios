import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrConversationFeature
@testable import MsgrNotificationService
import MsgrProtocol
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-4.21-IOS AC1 / AC3 / AC5 through the PRODUCTION entry point, `NotificationServiceCore.didReceive`: a real
/// envelope Alice sealed is pulled from Bob's relay stub, decrypted, stored and acked by the app's own pull path in the
/// extension's own connection, and the relay's generic alert is rewritten.
@MainActor
final class NotificationServiceCoreTests: XCTestCase {
    func testNextRequestResumesBeforeOpeningExistingDatabase() async throws {
        let fixture = try await VoIPPushFixture()
        defer {
            MsgrDatabase.resume()
            fixture.bob.remove()
        }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try fixture.serve([])
        let trace = ExtensionLifecycleTrace()
        var environment = harness.environment
        let containerRoot = environment.containerRoot
        environment.resumeDatabase = {
            trace.record("resume")
            MsgrDatabase.resume()
        }
        environment.containerRoot = {
            trace.record("open")
            return try containerRoot()
        }
        let core = NotificationServiceCore(environment: environment)
        for _ in 0 ..< 2 {
            MsgrDatabase.suspend()
            let content = await harness.deliver(to: core)
            assertIsSilent(content)
            let finished = expectation(description: "extension request completed before process reuse")
            Task {
                await core.waitForDelivery()
                finished.fulfill()
            }
            await fulfillment(of: [finished], timeout: 10)
        }
        XCTAssertEqual(trace.events, ["resume", "open", "resume", "open"])
    }

    /// AC1: previews on, no app lock — the body is the decrypted text, the title the conversation's title.
    func testDidReceiveRewritesBodyAndTitle() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        let envelope = try await fixture.sealedText("See you at eight")
        try fixture.serve([envelope])

        let delivered = try await harness.deliverContent()

        XCTAssertEqual(delivered.body, "See you at eight")
        XCTAssertEqual(delivered.title, "Mara")
        XCTAssertEqual(delivered.threadIdentifier, "Mara", "grouped by conversation")
        XCTAssertNotNil(delivered.sound, "the relay's sound is kept")
        XCTAssertEqual(
            fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1,
            "acked once, after the extension's commit"
        )
        let stored = try fixture.messages.snapshot(conversationID: conversation).messages
        XCTAssertEqual(stored.compactMap(\.body), ["See you at eight"], "stored exactly once")
    }

    /// AC3 (metadata + route): the rewrite's metadata is the stored row's local id ONLY, and the app's own tap parser
    /// and route open that message's conversation from it.
    func testMetadataCarriesOnlyTheLocalMessageIDAndTheTapOpensThatConversation() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: false, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText("Private words")])

        let delivered = try await harness.deliverContent()

        let storedID = try XCTUnwrap(fixture.messages.snapshot(conversationID: conversation).messages.last?.id)
        XCTAssertEqual(delivered.userInfo.count, 1, "the metadata carries nothing but the local message id")
        XCTAssertEqual(delivered.userInfo[NotificationPayload.localMessageIDKey] as? String, storedID)
        guard case let .message(tapped) = MessageNotificationTap(userInfo: delivered.userInfo) else {
            return XCTFail("the rewritten notification's tap must name its message, not the inbox")
        }
        let route = NotificationRoute()
        route.receive(.message(tapped))
        let messages = fixture.messages
        let opened = await route.resolve { try messages.notificationConversation(messageID: $0) }
        XCTAssertEqual(opened, conversation, "the tap opens that message's conversation")
    }

    /// Several messages in one push: the newest text is shown, grouped by its conversation.
    func testSeveralMessagesShowTheNewestText() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        _ = try harness.titleConversation("Mara")
        let first = try await fixture.sealedText("First")
        let second = try await fixture.sealedText("Second")
        try fixture.serve([first, second])

        let delivered = try await harness.deliverContent()

        XCTAssertEqual(delivered.body, "Second")
        XCTAssertEqual(delivered.threadIdentifier, "Mara")
    }

    /// Only the message the rewrite announces is marked extension-notified: a message it stored but did not name
    /// (another conversation's, an older one) is never suppressed as "already shown".
    func testOnlyTheAnnouncedMessageIsMarkedExtensionNotified() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        let first = try await fixture.sealedText("Earlier")
        let second = try await fixture.sealedText("Newest")
        try fixture.serve([first, second])

        let delivered = try await harness.deliverContent()

        let stored = try fixture.messages.snapshot(conversationID: conversation).messages
        let earlier = try XCTUnwrap(stored.first { $0.body == "Earlier" }?.id)
        let newest = try XCTUnwrap(stored.first { $0.body == "Newest" }?.id)
        XCTAssertEqual(delivered.userInfo[NotificationPayload.localMessageIDKey] as? String, newest)
        XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: newest))
        XCTAssertFalse(
            try fixture.messages.wasExtensionNotified(messageID: earlier),
            "a stored message the notification did not announce must not be marked as shown"
        )
    }

    func testAPushWithoutTheRelayMarkerIsHandedBackUntouched() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        let request = NotificationServiceHarness.request(userInfo: ["aps": ["alert": "Hello"]])

        let delivered = try await harness.deliverContent(request)

        XCTAssertEqual(delivered.title, "msgr")
        XCTAssertTrue(fixture.bob.server.requests(VoIPPushFixture.getMessages).isEmpty, "nothing was pulled")
    }

    /// AC5: what the extension showed is marked in the shared store, so the app — which never sees those envelopes
    /// again — posts no second banner for them, while a message the extension did not show still gets the app's.
    func testTheAppPostsNoDuplicateBannerForAMessageTheExtensionShowed() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        // The relay's next two pages: the extension's drain takes the first, the app's the second.
        let first = try await fixture.sealedText("Shown by the extension")
        let later = try await fixture.sealedText("Only the app saw this")
        try fixture.serve([first])
        try fixture.serve([later])
        _ = await harness.deliver()
        let shown = try XCTUnwrap(fixture.messages.snapshot(conversationID: conversation).messages.last?.id)
        XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: shown))

        let notifier = RecordingNotifier()
        let bob = fixture.bob
        let delivery = DeliveryModel(
            client: bob.server.client,
            makeParts: { hooks in
                let store = MsgrSignalProtocolStore(database: bob.database, keychain: bob.keychain)
                let messages = MessageStore(database: bob.database)
                let processor = EnvelopeProcessor(
                    store: store, messages: messages,
                    sender: MessageSender(store: store, messages: messages, client: bob.server.client),
                    localAci: bob.credential.aci, localDeviceId: bob.credential.deviceId
                )
                return DeliveryModel.Parts(coordinator: DeliveryCoordinator(
                    processor: processor, messages: messages, client: bob.server.client,
                    afterDrain: hooks.afterDrain, onNewText: hooks.onNewText
                ), messages: messages)
            },
            notifier: notifier,
            sleep: { _ in },
            messagePreviews: { true },
            storedAppLock: { false }
        )
        _ = try await delivery.handlePush()
        await delivery.newText(messageID: shown)

        XCTAssertEqual(notifier.previews, ["Only the app saw this"], "one banner, never the extension's message")
        XCTAssertFalse(notifier.messageIDs.contains(shown))
    }

    /// MSGR-11.86-IOS: a stored but blank title reads "Unknown" in the extension's rewrite — title AND thread — exactly
    /// as the app's own banner names it (`ConversationPresenter.name`), never a whitespace-only title.
    func testABlankConversationTitleReadsUnknown() async throws {
        for blank in ["  ", "\n"] {
            let fixture = try await VoIPPushFixture()
            defer { fixture.bob.remove() }
            let harness = try NotificationServiceHarness(fixture: fixture)
            try harness.storeSettings(previews: false, appLock: false)
            _ = try harness.titleConversation(blank)
            try await fixture.serve([fixture.sealedText("Hidden words")])

            let delivered = try await harness.deliverContent()

            XCTAssertEqual(delivered.title, ConversationPresenter.name(blank), "title for \(blank.debugDescription)")
            XCTAssertEqual(delivered.title, "Unknown")
            XCTAssertEqual(delivered.threadIdentifier, "Unknown", "thread for \(blank.debugDescription)")
            XCTAssertEqual(delivered.body, NotificationPayload.genericBody, "the title rule never opens the preview")
        }
    }

    /// MSGR-11.86-IOS: a title with surrounding whitespace is trimmed in the extension's rewrite, as in the app's.
    func testAPaddedConversationTitleIsTrimmed() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        _ = try harness.titleConversation(" Mara\n")
        try await fixture.serve([fixture.sealedText("See you")])

        let delivered = try await harness.deliverContent()

        XCTAssertEqual(delivered.title, "Mara")
        XCTAssertEqual(delivered.threadIdentifier, "Mara")
        XCTAssertEqual(delivered.body, "See you", "the preview is decided independently of the title")
    }

    // MARK: - MSGR-4.24-IOS: a drain that completes with nothing new completes silently

    /// The app's content-available wake already pulled the push's envelope, so the mailbox is empty: the drain
    /// completes with nothing new and the extension hands back an EMPTY content (no alert, sound or route) — iOS shows
    /// nothing beside the app's own banner. Red before MSGR-4.24-IOS: the original generic alert came back.
    func testADrainThatCompletesWithNothingNewHandsBackAnEmptyContent() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        _ = try harness.titleConversation("Mara")
        try fixture.serve([])

        let delivered = await harness.deliver(
            NotificationServiceHarness.request(userInfo: NotificationServiceHarness.relayPayload)
        )

        assertIsSilent(delivered)
        XCTAssertEqual(fixture.bob.server.requests(VoIPPushFixture.getMessages).count, 1, "the drain did run")
    }

    /// The relay serves the extension an envelope the app already processed (the app's DELETE had not landed yet): a
    /// duplicate, acked again and nothing new — silent. Red before MSGR-4.24-IOS: the original generic alert.
    func testADrainOfOnlyAlreadyProcessedEnvelopesHandsBackAnEmptyContent() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        _ = try harness.titleConversation("Mara")
        let envelope = try await fixture.sealedText("Already stored by the app")
        try fixture.messages.markProcessed(guid: envelope.guid, receivedAt: fixture.clock.milliseconds)
        try fixture.serve([envelope])

        let delivered = await harness.deliver(
            NotificationServiceHarness.request(userInfo: NotificationServiceHarness.relayPayload)
        )

        assertIsSilent(delivered)
        XCTAssertEqual(
            fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1,
            "the duplicate is still acked"
        )
    }

    /// The extension's untitled fallback is the app's own.
    func testTheUntitledFallbackIsTheAppsConversationName() {
        XCTAssertEqual(NotificationPayload.untitled, ConversationPresenter.name(nil))
        XCTAssertEqual(NotificationPayload.genericBody, LocalMessageNotifier.body)
    }
}
