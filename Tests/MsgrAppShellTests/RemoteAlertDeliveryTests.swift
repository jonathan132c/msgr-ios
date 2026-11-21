import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrNotificationService
import MsgrProtocol
import MsgrStorage
import UserNotifications
import XCTest

/// The "Show message text" setting as the Notifications screen leaves it, flipped by the test between two pushes.
private final class PreviewSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var isOn: Bool

    init(_ isOn: Bool) {
        self.isOn = isOn
    }

    var value: Bool {
        get { lock.withLock { isOn } }
        set { lock.withLock { isOn = newValue } }
    }
}

/// Plays the Notification Service Extension winning the race for the FIRST stored text: it marks that message as
/// announced (`extension_notified`) after the app's drain committed it and before the app's banner lookup runs.
private final class ExtensionAnnouncesFirst: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [String] = []

    /// Every text the drain reported, in order.
    var storedIDs: [String] {
        lock.withLock { ids }
    }

    func stored(_ messageID: String, in messages: MessageStore) {
        let isFirst = lock.withLock {
            ids.append(messageID)
            return ids.count == 1
        }
        if isFirst {
            try? messages.markExtensionNotified(messageIDs: [messageID])
        }
    }
}

/// The production alert payload drives the real encrypted drain, notification callback and tap parser.
@MainActor
final class RemoteAlertDeliveryTests: XCTestCase {
    private var payload: [AnyHashable: Any] {
        [
            "aps": ["alert": ["title": "msgr", "body": "New message"], "sound": "default", "content-available": 1],
            "msgr.remote-alert": true,
        ]
    }

    /// Bob's backgrounded delivery model over the fixture's real stores; `previews` is read per post like the live
    /// `PrivacyPreferencesCache.storedMessagePreviews()`; `appLock` is the stored App lock flag (no controller: a
    /// background push launch).
    private func makeDelivery(
        _ fixture: VoIPPushFixture,
        notifier: any NewMessageNotifying,
        previews: @escaping @Sendable () -> Bool?,
        appLock: Bool = false,
        onStored: @escaping @Sendable (String, MessageStore) -> Void = { _, _ in }
    ) -> (DeliveryModel, MessageStore) {
        let store = MsgrSignalProtocolStore(database: fixture.bob.database, keychain: fixture.bob.keychain)
        let messages = MessageStore(database: fixture.bob.database)
        let client = fixture.bob.server.client
        let credential = fixture.bob.credential
        let delivery = DeliveryModel(
            client: client,
            makeParts: { hooks in
                let processor = EnvelopeProcessor(
                    store: store, messages: messages,
                    sender: MessageSender(store: store, messages: messages, client: client),
                    localAci: credential.aci, localDeviceId: credential.deviceId
                )
                return DeliveryModel.Parts(coordinator: DeliveryCoordinator(
                    processor: processor, messages: messages, client: client,
                    afterDrain: hooks.afterDrain,
                    onNewText: { messageID in
                        onStored(messageID, messages)
                        await hooks.onNewText(messageID)
                    }
                ), messages: messages)
            },
            notifier: notifier,
            sleep: { _ in },
            messagePreviews: previews,
            storedAppLock: { appLock }
        )
        return (delivery, messages)
    }

    /// MSGR-4.27-IOS (replacing MSGR-4.24-IOS's app banner, which beside the extension's displayed empty content was
    /// the duplicate): an alert push's drain stores and acks the text but posts NO banner, whatever the "Show message
    /// text" setting — the push's own presentation (the extension's toggle-honoring rewrite) is its one notification —
    /// and leaves the message unmarked so the extension can announce it. Red before MSGR-4.27-IOS: one banner per push.
    func testAnAlertDrainStoresAndAcksButPostsNoBannerWithTheToggleInEitherState() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let first = try await fixture.sealedText("First private text")
        let second = try await fixture.sealedText("Second private text")
        try fixture.serve([first])
        try fixture.serve([second])
        let notifier = RecordingNotifier()
        let setting = PreviewSwitch(true)
        let (delivery, messages) = makeDelivery(fixture, notifier: notifier, previews: { setting.value })

        let received = try await delivery.handlePush(presentedRemotely: RemoteMessageAlert.isPresent(in: payload))
        setting.value = false
        let receivedAgain = try await delivery.handlePush(
            presentedRemotely: RemoteMessageAlert.isPresent(in: payload)
        )

        XCTAssertTrue(received)
        XCTAssertTrue(receivedAgain)
        XCTAssertTrue(notifier.messageIDs.isEmpty, "an alert drain posted a banner beside the push's own notification")
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(first.guid)").count, 1)
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(second.guid)").count, 1)
        let conversation = try ConversationStore(database: fixture.bob.database)
            .openOrCreateDirectConversation(aci: fixture.aliceAci)
        let stored = try messages.snapshot(conversationID: conversation).messages
        XCTAssertEqual(stored.compactMap(\.body), ["First private text", "Second private text"])
        for message in stored {
            XCTAssertFalse(
                try messages.wasExtensionNotified(messageID: message.id),
                "a message the app did not announce must stay announceable by the extension"
            )
        }
    }

    /// The legacy silent wake (no relay alert: `alertNotifications: false` fallback, or a content-available-only
    /// push) still owns its local banner, with a sound, honouring a "Show message text" flip on the very next push of
    /// the same running model — and since MSGR-4.27-IOS marks each banner as announced.
    func testASilentWakeStillPostsItsToggleHonouringBannerAndMarksIt() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let first = try await fixture.sealedText("First private text")
        let second = try await fixture.sealedText("Second private text")
        try fixture.serve([first])
        try fixture.serve([second])
        let notifier = RecordingNotifier()
        let setting = PreviewSwitch(true)
        let (delivery, messages) = makeDelivery(fixture, notifier: notifier, previews: { setting.value })

        let received = try await delivery.handlePush()
        setting.value = false
        let receivedAgain = try await delivery.handlePush()

        XCTAssertTrue(received)
        XCTAssertTrue(receivedAgain)
        XCTAssertEqual(notifier.previews, ["First private text", nil], "the banner body follows the toggle")
        XCTAssertEqual(notifier.silents, [false, false], "each wake's only banner sounds")
        for id in notifier.messageIDs {
            XCTAssertTrue(try messages.wasExtensionNotified(messageID: id), "a bannered message is marked announced")
        }
    }

    /// MSGR-4.27-IOS: a socket callback can already be looking up its preview when the alert wake starts. Recheck
    /// ownership after that lookup, so the callback cannot post a banner beside the push's own presentation.
    func testAnAlertDrainStartingDuringThePreviewLookupPreventsALocalBanner() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        try await fixture.serve([fixture.sealedText("Stored before the alert")])
        try fixture.serve([])
        let notifier = RecordingNotifier()
        let lookupStarted = expectation(description: "the socket callback reached its preview lookup")
        let callbackFinished = expectation(description: "the socket callback finished its banner decision")
        let alertFetched = expectation(description: "the alert drain is waiting for its mailbox response")
        let releaseLookup = DispatchSemaphore(value: 0)
        defer { releaseLookup.signal() }
        let (delivery, messages) = makeDelivery(fixture, notifier: notifier, previews: {
            lookupStarted.fulfill()
            XCTAssertEqual(releaseLookup.wait(timeout: .now() + 10), .success)
            return true
        })
        _ = try await delivery.handlePush(presentedRemotely: true)
        let conversation = try ConversationStore(database: fixture.bob.database)
            .openOrCreateDirectConversation(aci: fixture.aliceAci)
        let storedID = try XCTUnwrap(messages.snapshot(conversationID: conversation).messages.last?.id)
        let callback = Task {
            await delivery.newText(messageID: storedID)
            callbackFinished.fulfill()
        }
        await fulfillment(of: [lookupStarted], timeout: 5)

        fixture.bob.server.hold(VoIPPushFixture.getMessages) { alertFetched.fulfill() }
        let alert = Task { try await delivery.handlePush(presentedRemotely: true) }
        await fulfillment(of: [alertFetched], timeout: 5)
        releaseLookup.signal()
        await fulfillment(of: [callbackFinished], timeout: 5)
        fixture.bob.server.release(VoIPPushFixture.getMessages)
        _ = try await alert.value
        await callback.value

        XCTAssertTrue(notifier.messageIDs.isEmpty, "the suspended callback added a second notification")
        XCTAssertFalse(
            try messages.wasExtensionNotified(messageID: storedID), "the message stays available to the extension"
        )
    }

    /// MSGR-4.27-IOS: both the alert drain AND the extension's rewrite finish while a socket callback is suspended
    /// in its preview lookup. An active-drain guard alone is now false; the final per-message check must still
    /// suppress the callback's banner. Exercise both toggle states through the real extension entry point.
    func testACompletedAlertAndExtensionRewritePreventASuspendedSocketCallbackFromPosting() async throws {
        for previews in [true, false] {
            try await assertCompletedAlertSuppressesSuspendedCallback(previews: previews)
        }
    }

    /// A silent wake's coalescer keeps it to one banner per conversation, so a later message of the same conversation
    /// in the same drain adds none.
    func testAnUnpreviewedMessageInASilentWakePostsOneGenericBannerForItsConversation() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let first = try await fixture.sealedText("Not previewed")
        let second = try await fixture.sealedText("Previewed text")
        try fixture.serve([first, second])
        let notifier = RecordingNotifier()
        let posts = PreviewSwitch(false)
        // The first post reads "off", every later one "on": one message without, one with an allowed preview.
        let (delivery, _) = makeDelivery(fixture, notifier: notifier, previews: {
            defer { posts.value = true }
            return posts.value
        })

        let received = try await delivery.handlePush()

        XCTAssertTrue(received)
        XCTAssertEqual(notifier.previews, [nil], "one generic banner for the conversation, no text")
        XCTAssertEqual(notifier.silents, [false], "the wake's banner sounds")
    }

    /// MSGR-4.10-IOS's lock gate still holds on a silent wake: with App lock on, its ONE banner carries no text even
    /// while "Show message text" is on.
    func testASilentWakeWithTheAppLockOnPostsOneGenericBannerEvenWithPreviewsOn() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let envelope = try await fixture.sealedText("Locked private text")
        try fixture.serve([envelope])
        let notifier = RecordingNotifier()
        let (delivery, _) = makeDelivery(fixture, notifier: notifier, previews: { true }, appLock: true)

        let received = try await delivery.handlePush()

        XCTAssertTrue(received)
        XCTAssertEqual(notifier.messageIDs.count, 1, "exactly one banner for the stored text")
        XCTAssertEqual(notifier.previews, [nil], "a locked app's banner must not carry the text")
        XCTAssertFalse(notifier.titles.contains("Locked private text"), "the text appears nowhere")
    }

    /// `wasExtensionNotified` keeps a drain from posting a duplicate banner for a message the extension already
    /// announced. The extension marks the first of two texts of the same conversation; the drain posts no banner for
    /// it, so the conversation's one banner is the second text's.
    func testADrainPostsNoBannerForAMessageTheExtensionAlreadyAnnounced() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let first = try await fixture.sealedText("Announced by the extension")
        let second = try await fixture.sealedText("Only the app announces this")
        try fixture.serve([first, second])
        let notifier = RecordingNotifier()
        let race = ExtensionAnnouncesFirst()
        let (delivery, messages) = makeDelivery(
            fixture, notifier: notifier, previews: { true },
            onStored: { id, store in race.stored(id, in: store) }
        )

        let received = try await delivery.handlePush()

        XCTAssertTrue(received)
        let stored = race.storedIDs
        XCTAssertEqual(stored.count, 2, "the drain stored both texts")
        let announced = try XCTUnwrap(stored.first)
        XCTAssertTrue(try messages.wasExtensionNotified(messageID: announced))
        XCTAssertFalse(notifier.messageIDs.contains(announced), "the extension's message gets no app banner")
        XCTAssertEqual(notifier.messageIDs, [stored[1]], "the conversation's one banner is the unannounced text's")
        XCTAssertEqual(notifier.previews, ["Only the app announces this"])
    }

    func testGenericAlertTapWaitsForUnlockedTabsThenOpensInboxWithoutProtectedData() throws {
        let tap = try XCTUnwrap(MessageNotificationTap(userInfo: payload))
        let route = NotificationRoute()
        route.receive(messageID: UUID().uuidString)
        route.receive(tap)
        XCTAssertNil(route.pendingMessageID, "a generic alert cannot route into a previously selected conversation")
        XCTAssertNotNil(route.pendingInboxRequest)
        XCTAssertTrue(route.consumeInboxRequest())
        XCTAssertFalse(route.consumeInboxRequest())
        route.receive(tap)
        route.clear()
        XCTAssertNil(route.pendingInboxRequest)
    }

    func testSilentOrUnmarkedPushesCannotSuppressLocalAlertsOrRequestInboxNavigation() {
        for value: [AnyHashable: Any] in [
            ["aps": ["content-available": 1]],
            ["aps": ["content-available": 1], "msgr.remote-alert": true],
            ["aps": ["alert": "New message"]],
        ] {
            XCTAssertFalse(RemoteMessageAlert.isPresent(in: value))
            XCTAssertNil(MessageNotificationTap(userInfo: value))
        }
    }
}

private extension RemoteAlertDeliveryTests {
    func assertCompletedAlertSuppressesSuspendedCallback(previews: Bool) async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: previews, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText("Suspended socket text")])
        try fixture.serve([])
        try fixture.serve([])
        let notifier = RecordingNotifier()
        let lookupStarted = expectation(description: "the socket callback suspended in its preview lookup")
        let callbackFinished = expectation(description: "the resumed socket callback finished its banner decision")
        let releaseLookup = DispatchSemaphore(value: 0)
        let (delivery, messages) = makeDelivery(fixture, notifier: notifier, previews: {
            lookupStarted.fulfill()
            XCTAssertEqual(releaseLookup.wait(timeout: .now() + 10), .success)
            return previews
        })
        _ = try await delivery.handlePush(presentedRemotely: true)
        let storedID = try XCTUnwrap(messages.snapshot(conversationID: conversation).messages.last?.id)
        let callback = Task {
            await delivery.newText(messageID: storedID)
            callbackFinished.fulfill()
        }
        await fulfillment(of: [lookupStarted], timeout: 5)

        let content: UNNotificationContent
        do {
            let alertReceived = try await delivery.handlePush(presentedRemotely: true)
            XCTAssertFalse(alertReceived, "the app's alert drain completed without storing another message")
            content = try await harness.deliverContent(NotificationServiceHarness.request(
                userInfo: NotificationServiceHarness.relayPayload
            ))
            XCTAssertTrue(try messages.wasExtensionNotified(messageID: storedID), "the extension finished announcing")
        } catch {
            releaseLookup.signal()
            await callback.value
            throw error
        }
        releaseLookup.signal()
        await fulfillment(of: [callbackFinished], timeout: 5)
        await callback.value

        XCTAssertEqual(content.title, "Mara")
        XCTAssertEqual(content.body, previews ? "Suspended socket text" : NotificationPayload.genericBody)
        XCTAssertEqual(content.userInfo[NotificationPayload.localMessageIDKey] as? String, storedID)
        XCTAssertTrue(notifier.messageIDs.isEmpty, "the resumed callback posted a second banner after the rewrite")
    }
}
