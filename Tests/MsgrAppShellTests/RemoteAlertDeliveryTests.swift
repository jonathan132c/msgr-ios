import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrProtocol
import MsgrStorage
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
        notifier: RecordingNotifier,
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

    /// MSGR-4.24-IOS (updated from MSGR-4.20-IOS, which relied on the relay's alert here and so pinned the duplicate):
    /// with "Show message text" OFF the drain that stored the text posts ONE generic banner for it, with the push's
    /// sound — the extension completes the same push with no alert and no sound once it finds the envelope stored.
    func testRemoteAlertDrainsAndAcknowledgesEncryptedTextAndPostsOneGenericBannerWithPreviewsOff() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let first = try await fixture.sealedText("First private text")
        let second = try await fixture.sealedText("Second private text")
        try fixture.serve([first])
        try fixture.serve([second])
        let notifier = RecordingNotifier()
        let (delivery, messages) = makeDelivery(fixture, notifier: notifier, previews: { false })

        let received = try await delivery.handlePush(presentedRemotely: RemoteMessageAlert.isPresent(in: payload))

        XCTAssertTrue(received)
        XCTAssertEqual(notifier.messageIDs.count, 1, "the stored text's one notification is the app's banner")
        XCTAssertEqual(notifier.previews, [nil], "previews off: the banner carries no message content")
        XCTAssertEqual(notifier.silents, [false], "the extension completed silently: the banner plays the push's sound")
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(first.guid)").count, 1)
        let conversation = try ConversationStore(database: fixture.bob.database)
            .openOrCreateDirectConversation(aci: fixture.aliceAci)
        XCTAssertEqual(
            try messages.snapshot(conversationID: conversation).messages.compactMap(\.body),
            ["First private text"]
        )

        // A later legacy silent wake still owns its local banner, with a sound.
        let receivedAgain = try await delivery.handlePush()
        XCTAssertTrue(receivedAgain)
        XCTAssertEqual(notifier.messageIDs.count, 2)
        XCTAssertEqual(notifier.previews, [nil, nil], "previews off: no banner carries message content")
        XCTAssertEqual(notifier.silents, [false, false], "each wake's only banner sounds")
    }

    /// MSGR-4.20-IOS: with "Show message text" on, an alert push's drain posts the decrypted text as the banner body
    /// (with the push's one sound), and turning the setting off is honoured by the very next push on the same
    /// running model — no restart. MSGR-4.24-IOS: that next push still posts its ONE banner, generic.
    func testARemoteAlertDrainPostsThePreviewTextWhenShowMessageTextIsOn() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let first = try await fixture.sealedText("First private text")
        let second = try await fixture.sealedText("Second private text")
        try fixture.serve([first])
        try fixture.serve([second])
        let notifier = RecordingNotifier()
        let setting = PreviewSwitch(true)
        let (delivery, _) = makeDelivery(fixture, notifier: notifier, previews: { setting.value })

        let received = try await delivery.handlePush(presentedRemotely: RemoteMessageAlert.isPresent(in: payload))

        XCTAssertTrue(received)
        XCTAssertEqual(notifier.messageIDs.count, 1, "an allowed preview must post its banner during an alert drain")
        XCTAssertEqual(notifier.previews, ["First private text"], "the banner body must be the message's text")
        XCTAssertEqual(notifier.silents, [false], "the extension completed silently: the banner plays the push's sound")

        setting.value = false
        let receivedAgain = try await delivery.handlePush(
            presentedRemotely: RemoteMessageAlert.isPresent(in: payload)
        )

        XCTAssertTrue(receivedAgain)
        XCTAssertEqual(
            notifier.previews, ["First private text", nil],
            "with previews off the next alert push's banner must carry no text"
        )
        XCTAssertEqual(notifier.silents, [false, false], "each alert push's first banner plays that push's sound")
    }

    /// MSGR-4.24-IOS (updated from MSGR-4.20-IOS, where an unpreviewed message was left to the relay's generic alert):
    /// a message without an allowed preview gets its own generic banner, and the push wake's coalescer keeps it
    /// to one banner per conversation, so a later message of the same conversation in the same drain adds none.
    func testAnUnpreviewedMessageInAnAlertDrainPostsOneGenericBannerForItsConversation() async throws {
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

        let received = try await delivery.handlePush(presentedRemotely: RemoteMessageAlert.isPresent(in: payload))

        XCTAssertTrue(received)
        XCTAssertEqual(notifier.previews, [nil], "one generic banner for the conversation, no text")
        XCTAssertEqual(notifier.silents, [false], "the wake's first banner plays the push's sound")
    }

    /// MSGR-4.24-IOS (updated from MSGR-4.20-IOS's "leave the generic alert"): MSGR-4.10-IOS's lock gate still holds —
    /// with App lock on, the alert drain's ONE banner carries no text even while "Show message text" is on.
    func testARemoteAlertDrainWithTheAppLockOnPostsOneGenericBannerEvenWithPreviewsOn() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let envelope = try await fixture.sealedText("Locked private text")
        try fixture.serve([envelope])
        let notifier = RecordingNotifier()
        let (delivery, _) = makeDelivery(fixture, notifier: notifier, previews: { true }, appLock: true)

        let received = try await delivery.handlePush(presentedRemotely: RemoteMessageAlert.isPresent(in: payload))

        XCTAssertTrue(received)
        XCTAssertEqual(notifier.messageIDs.count, 1, "exactly one banner for the stored text")
        XCTAssertEqual(notifier.previews, [nil], "a locked app's banner must not carry the text")
        XCTAssertEqual(notifier.silents, [false])
        XCTAssertFalse(notifier.titles.contains("Locked private text"), "the text appears nowhere")
    }

    /// MSGR-4.24-IOS: with the old preview guard gone, `wasExtensionNotified` is what keeps an alert drain from posting
    /// a duplicate banner for a message the extension already announced. The extension marks the first of two texts of
    /// the same conversation; the drain posts no banner for it, so the conversation's one banner is the second text's.
    /// Red without the guard: the first text would take the conversation's banner and the coalescer would drop the
    /// second.
    func testAnAlertDrainPostsNoBannerForAMessageTheExtensionAlreadyAnnounced() async throws {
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

        let received = try await delivery.handlePush(presentedRemotely: RemoteMessageAlert.isPresent(in: payload))

        XCTAssertTrue(received)
        let stored = race.storedIDs
        XCTAssertEqual(stored.count, 2, "the alert drain stored both texts")
        let announced = try XCTUnwrap(stored.first)
        XCTAssertTrue(try messages.wasExtensionNotified(messageID: announced))
        XCTAssertFalse(notifier.messageIDs.contains(announced), "the extension's message gets no app banner")
        XCTAssertEqual(notifier.messageIDs, [stored[1]], "the conversation's one banner is the unannounced text's")
        XCTAssertEqual(notifier.previews, ["Only the app announces this"])
        XCTAssertEqual(notifier.silents, [false], "the wake's first banner plays the push's sound")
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
