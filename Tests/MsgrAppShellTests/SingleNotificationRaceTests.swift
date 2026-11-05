import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrNotificationService
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-4.24-IOS AC1 / AC2: the relay's alert push carries `mutable-content` AND `content-available`, so ONE push
/// starts the Notification Service Extension and wakes the app, and both drain the same mailbox. Whichever stores the
/// envelope first, exactly ONE notification is shown for the message: the app's banner, with the push's sound, when
/// the app won (the extension then completes silently), the extension's rewrite when the extension won (the app's
/// drain then finds a duplicate and posts nothing). Both halves run their production entry points over the same store
/// and relay stub.
@MainActor
final class SingleNotificationRaceTests: XCTestCase {
    private var push: UNNotificationRequest {
        NotificationServiceHarness.request(userInfo: NotificationServiceHarness.relayPayload)
    }

    private var presentedRemotely: Bool {
        RemoteMessageAlert.isPresent(in: NotificationServiceHarness.relayPayload)
    }

    /// What both halves showed for one push.
    private struct Shown {
        let notifier: RecordingNotifier
        let extensionContent: UNNotificationContent?
        let storedID: String
    }

    /// The app's wake stores the text first; then the extension drains a mailbox that serves the same envelope again
    /// (the app's DELETE had not landed) or, `mailboxEmptied`, nothing.
    private func appStoresFirst(
        _ fixture: VoIPPushFixture,
        text: String,
        previews: Bool,
        appLock: Bool,
        mailboxEmptied: Bool = false
    ) async throws -> Shown {
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: previews, appLock: appLock)
        let conversation = try harness.titleConversation("Mara")
        let envelope = try await fixture.sealedText(text)
        try fixture.serve([envelope])
        try fixture.serve(mailboxEmptied ? [] : [envelope])
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: previews, appLock: appLock)

        let received = try await app.handlePush(presentedRemotely: presentedRemotely)
        XCTAssertTrue(received, "the app's wake stored the text")
        let content = await harness.deliver(push)

        let storedID = try XCTUnwrap(fixture.messages.snapshot(conversationID: conversation).messages.last?.id)
        return Shown(notifier: notifier, extensionContent: content, storedID: storedID)
    }

    func testTheRelayPushStartsTheExtensionAndWakesTheApp() {
        XCTAssertTrue(presentedRemotely, "the app treats the relay's push as an alert drain")
        XCTAssertTrue(NotificationPayload.isRemoteAlert(NotificationServiceHarness.relayPayload))
    }

    /// AC1, the app stores first: the app's text banner is the one notification; the extension shows nothing.
    func testAppFirstWithPreviewsOnShowsExactlyOneTextNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }

        let shown = try await appStoresFirst(fixture, text: "See you at eight", previews: true, appLock: false)

        XCTAssertEqual(shown.notifier.messageIDs, [shown.storedID], "exactly one app banner, for the stored text")
        XCTAssertEqual(shown.notifier.previews, ["See you at eight"], "its body is the message text")
        XCTAssertEqual(
            shown.notifier.silents, [false],
            "the extension completed silently, so the app's banner carries the push's one sound"
        )
        assertIsSilent(shown.extensionContent)
    }

    /// The app's wake stores an envelope that does not decrypt first (an Undecryptable row, which no text announces);
    /// then the extension drains the same envelope again, or an emptied mailbox.
    private func appStoresUndecryptableFirst(_ fixture: VoIPPushFixture, mailboxEmptied: Bool) async throws -> Shown {
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        let unreadable = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(),
            type: "ciphertext",
            sourceAci: fixture.aliceAci,
            sourceDeviceId: 1,
            timestamp: fixture.clock.milliseconds,
            content: Data(repeating: 0x24, count: 64)
        )
        try fixture.serve([unreadable])
        try fixture.serve(mailboxEmptied ? [] : [unreadable])
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: true, appLock: false)

        _ = try await app.handlePush(presentedRemotely: presentedRemotely)
        let content = await harness.deliver(push)

        let storedID = try XCTUnwrap(fixture.messages.snapshot(conversationID: conversation).messages.last?.id)
        return Shown(notifier: notifier, extensionContent: content, storedID: storedID)
    }

    /// AC3 ("no message is ever left without a notification"), the app stores an Undecryptable row first: the
    /// extension then finds nothing new and completes silently, so the app's generic banner — with the push's sound —
    /// is that message's one notification. Red before this round: no banner at all, and a silent extension.
    func testAppFirstUndecryptableShowsExactlyOneGenericNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }

        let shown = try await appStoresUndecryptableFirst(fixture, mailboxEmptied: false)

        XCTAssertEqual(shown.notifier.messageIDs, [shown.storedID], "exactly one app banner, for the Undecryptable row")
        XCTAssertEqual(shown.notifier.previews, [nil], "its body is New message")
        XCTAssertEqual(shown.notifier.silents, [false], "it is the message's only notification, so it sounds")
        assertIsSilent(shown.extensionContent)
    }

    /// The same with the app's DELETE already landed (the stalled-socket / earlier-drain ordering): still one banner.
    func testAppFirstUndecryptableWithAnEmptiedMailboxShowsExactlyOneNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }

        let shown = try await appStoresUndecryptableFirst(fixture, mailboxEmptied: true)

        XCTAssertEqual(shown.notifier.messageIDs, [shown.storedID], "exactly one app banner, for the Undecryptable row")
        XCTAssertEqual(shown.notifier.previews, [nil])
        assertIsSilent(shown.extensionContent)
    }

    /// AC1, the app stores first and its DELETE already emptied the mailbox: the same single notification.
    func testAppFirstWithAnEmptiedMailboxShowsExactlyOneTextNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }

        let shown = try await appStoresFirst(
            fixture, text: "Already gone", previews: true, appLock: false, mailboxEmptied: true
        )

        XCTAssertEqual(shown.notifier.previews, ["Already gone"])
        assertIsSilent(shown.extensionContent)
    }

    /// AC2, "Show message text" off, the app stores first: one generic notification, the text nowhere.
    func testAppFirstWithPreviewsOffShowsExactlyOneGenericNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }

        let shown = try await appStoresFirst(fixture, text: "Hidden words", previews: false, appLock: false)

        XCTAssertEqual(shown.notifier.messageIDs, [shown.storedID], "exactly one notification")
        XCTAssertEqual(shown.notifier.previews, [nil], "its body is New message")
        XCTAssertEqual(shown.notifier.silents, [false], "the message's only notification sounds")
        XCTAssertFalse(shown.notifier.titles.contains { $0.contains("Hidden words") }, "the text appears nowhere")
        assertIsSilent(shown.extensionContent)
    }

    /// AC2, App lock on, the app stores first: one generic notification even with previews on.
    func testAppFirstWithTheAppLockOnShowsExactlyOneGenericNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }

        let shown = try await appStoresFirst(fixture, text: "Locked words", previews: true, appLock: true)

        XCTAssertEqual(shown.notifier.messageIDs, [shown.storedID], "exactly one notification")
        XCTAssertEqual(shown.notifier.previews, [nil], "its body is New message")
        XCTAssertFalse(shown.notifier.titles.contains { $0.contains("Locked words") }, "the text appears nowhere")
        assertIsSilent(shown.extensionContent)
    }

    /// AC1, the extension stores first: its rewrite is the one notification; the app's drain then finds a duplicate
    /// (the extension's DELETE had not landed) and posts no banner.
    func testExtensionFirstShowsExactlyOneTextNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        _ = try harness.titleConversation("Mara")
        let envelope = try await fixture.sealedText("Rewritten by the extension")
        try fixture.serve([envelope])
        try fixture.serve([envelope])
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: true, appLock: false)

        let content = try await harness.deliverContent(push)
        _ = try await app.handlePush(presentedRemotely: presentedRemotely)

        XCTAssertEqual(content.body, "Rewritten by the extension")
        XCTAssertEqual(content.title, "Mara")
        XCTAssertTrue(notifier.messageIDs.isEmpty, "the app posted a second notification")
    }

    /// AC2, the extension stores first with "Show message text" off: one notification, body New message, the text in
    /// none of its strings; the app posts nothing.
    func testExtensionFirstWithPreviewsOffShowsExactlyOneGenericNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: false, appLock: false)
        _ = try harness.titleConversation("Mara")
        let envelope = try await fixture.sealedText("Kept private")
        try fixture.serve([envelope])
        try fixture.serve([])
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: false, appLock: false)

        let content = try await harness.deliverContent(push)
        _ = try await app.handlePush(presentedRemotely: presentedRemotely)

        XCTAssertEqual(content.body, NotificationPayload.genericBody)
        XCTAssertFalse(visibleStrings(of: content).contains { $0.contains("Kept private") }, "the text appears nowhere")
        XCTAssertTrue(notifier.messageIDs.isEmpty, "the app posted a second notification")
    }
}
