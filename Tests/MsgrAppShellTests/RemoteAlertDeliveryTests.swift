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
        appLock: Bool = false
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
                    afterDrain: hooks.afterDrain, onNewText: hooks.onNewText
                ), messages: messages)
            },
            notifier: notifier,
            sleep: { _ in },
            messagePreviews: previews,
            storedAppLock: { appLock }
        )
        return (delivery, messages)
    }

    func testRemoteAlertDrainsAndAcknowledgesEncryptedTextWithoutPostingADuplicateLocalBanner() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let first = try await fixture.sealedText("First private text")
        let second = try await fixture.sealedText("Second private text")
        try fixture.serve([first])
        try fixture.serve([second])
        let notifier = RecordingNotifier()
        // "Show message text" OFF: the relay's generic alert is the whole notification (MSGR-4.20-IOS keeps this).
        let (delivery, messages) = makeDelivery(fixture, notifier: notifier, previews: { false })

        let received = try await delivery.handlePush(presentedRemotely: RemoteMessageAlert.isPresent(in: payload))

        XCTAssertTrue(received)
        XCTAssertTrue(notifier.messageIDs.isEmpty, "iOS already displays the remote alert")
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(first.guid)").count, 1)
        let conversation = try ConversationStore(database: fixture.bob.database)
            .openOrCreateDirectConversation(aci: fixture.aliceAci)
        XCTAssertEqual(
            try messages.snapshot(conversationID: conversation).messages.compactMap(\.body),
            ["First private text"]
        )

        // A later legacy silent wake still owns its local banner; suppression cannot latch after an alert drain.
        let receivedAgain = try await delivery.handlePush()
        XCTAssertTrue(receivedAgain)
        XCTAssertEqual(notifier.messageIDs.count, 1)
        XCTAssertEqual(notifier.previews, [nil], "previews off: the silent wake's banner carries no message content")
        XCTAssertEqual(notifier.silents, [false], "a silent wake's banner is the only notification, so it sounds")
    }

    /// MSGR-4.20-IOS: with "Show message text" on, an alert push's drain posts the decrypted text as the banner body
    /// (silently, beside the relay's generic alert), and turning the setting off is honoured by the very next push on the
    /// same running model — no restart.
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
        XCTAssertEqual(notifier.silents, [true], "the relay's alert already sounded for this push")

        setting.value = false
        let receivedAgain = try await delivery.handlePush(
            presentedRemotely: RemoteMessageAlert.isPresent(in: payload)
        )

        XCTAssertTrue(receivedAgain)
        XCTAssertEqual(
            notifier.previews, ["First private text"],
            "with previews off the next alert push posted a banner; the generic alert must stand alone"
        )
    }

    /// MSGR-4.20-IOS: the relay's generic alert stands for EVERY message of the drain and is never removed, so a
    /// message without an allowed preview is still announced by it, and a later allowed preview adds its own banner.
    func testAnUnpreviewedMessageLeavesTheGenericAlertAndALaterPreviewStillPostsItsText() async throws {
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
        XCTAssertEqual(notifier.previews, ["Previewed text"], "the allowed preview still posts its banner")
        XCTAssertEqual(notifier.silents, [true], "the banner beside the relay's alert played a second sound")
    }

    /// MSGR-4.20-IOS keeps MSGR-4.10-IOS's lock gate: with App lock on, an alert drain posts no text and leaves the
    /// generic alert in place even while "Show message text" is on.
    func testARemoteAlertDrainWithTheAppLockOnKeepsTheGenericAlertEvenWithPreviewsOn() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let envelope = try await fixture.sealedText("Locked private text")
        try fixture.serve([envelope])
        let notifier = RecordingNotifier()
        let (delivery, _) = makeDelivery(fixture, notifier: notifier, previews: { true }, appLock: true)

        let received = try await delivery.handlePush(presentedRemotely: RemoteMessageAlert.isPresent(in: payload))

        XCTAssertTrue(received)
        XCTAssertTrue(notifier.messageIDs.isEmpty, "a locked app posted a banner over the generic alert")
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
