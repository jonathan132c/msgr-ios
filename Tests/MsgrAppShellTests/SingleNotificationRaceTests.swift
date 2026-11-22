import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrNotificationService
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-4.24-IOS AC1 / AC2, revised by MSGR-4.27-IOS: the relay's alert push carries `mutable-content` AND
/// `content-available`, so ONE push starts the Notification Service Extension and wakes the app, and both drain the
/// same mailbox. Whichever stores the envelope first, exactly ONE notification is shown for the message, and it is
/// ALWAYS the extension's toggle-honoring rewrite: the app's alert drain stores and acks but posts no banner (an empty
/// extension content is not suppressed on a device without the Notification Filtering entitlement, so the app's
/// banner beside it was the duplicate MSGR-4.27-IOS removes), and the extension announces the message the app stored.
/// Both halves run their production entry points over the same store and relay stub.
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

    /// The extension's rewrite announcing `messageID` under "Mara" with `body`, marked as announced in the store.
    private func assertRewrite(
        _ shown: Shown,
        body: String,
        fixture: VoIPPushFixture,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let content = try XCTUnwrap(shown.extensionContent, "the extension handed back nothing", file: file, line: line)
        XCTAssertEqual(content.title, "Mara", "the rewrite names the conversation", file: file, line: line)
        XCTAssertEqual(content.body, body, file: file, line: line)
        XCTAssertEqual(
            content.userInfo[NotificationPayload.localMessageIDKey] as? String, shown.storedID,
            "the rewrite routes to the message the app stored", file: file, line: line
        )
        XCTAssertNil(
            content.userInfo[NotificationPayload.remoteAlertMarker], "not the original", file: file, line: line
        )
        XCTAssertNotNil(content.sound, "the message's one notification sounds", file: file, line: line)
        XCTAssertTrue(
            try fixture.messages.wasExtensionNotified(messageID: shown.storedID),
            "the announced message is marked, so no later run names it again", file: file, line: line
        )
    }

    func testTheRelayPushStartsTheExtensionAndWakesTheApp() {
        XCTAssertTrue(presentedRemotely, "the app treats the relay's push as an alert drain")
        XCTAssertTrue(NotificationPayload.isRemoteAlert(NotificationServiceHarness.relayPayload))
    }

    /// MSGR-4.27-IOS AC, toggle ON, the app stores first: the ONE notification is the extension's rewrite with the
    /// text; the app posts no banner. Red before MSGR-4.27-IOS: an app banner beside an empty extension content.
    func testAppFirstWithPreviewsOnShowsExactlyOneTextNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }

        let shown = try await appStoresFirst(fixture, text: "See you at eight", previews: true, appLock: false)

        XCTAssertTrue(shown.notifier.messageIDs.isEmpty, "the app posted a second notification")
        try assertRewrite(shown, body: "See you at eight", fixture: fixture)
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

    /// "No message is ever left without a notification", the app stores an Undecryptable row first: the extension's
    /// generic rewrite for that row ("New message" under the conversation's title) is its one notification.
    func testAppFirstUndecryptableShowsExactlyOneGenericNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }

        let shown = try await appStoresUndecryptableFirst(fixture, mailboxEmptied: false)

        XCTAssertTrue(shown.notifier.messageIDs.isEmpty, "the app posted a second notification")
        try assertRewrite(shown, body: NotificationPayload.genericBody, fixture: fixture)
    }

    /// The same with the app's DELETE already landed (the stalled-socket / earlier-drain ordering): still one.
    func testAppFirstUndecryptableWithAnEmptiedMailboxShowsExactlyOneNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }

        let shown = try await appStoresUndecryptableFirst(fixture, mailboxEmptied: true)

        XCTAssertTrue(shown.notifier.messageIDs.isEmpty, "the app posted a second notification")
        try assertRewrite(shown, body: NotificationPayload.genericBody, fixture: fixture)
    }

    /// The app stores first and its DELETE already emptied the mailbox: the same single text notification.
    func testAppFirstWithAnEmptiedMailboxShowsExactlyOneTextNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }

        let shown = try await appStoresFirst(
            fixture, text: "Already gone", previews: true, appLock: false, mailboxEmptied: true
        )

        XCTAssertTrue(shown.notifier.messageIDs.isEmpty, "the app posted a second notification")
        try assertRewrite(shown, body: "Already gone", fixture: fixture)
    }

    /// MSGR-4.27-IOS: one app wake can store several messages before their alert pushes run. Each push must announce
    /// a different unannounced row, rather than repeating the newest one or losing the older message's notification.
    func testAppFirstBurstAnnouncesEachMessageOnceAcrossItsAlertPushesInBothToggleStates() async throws {
        for previews in [true, false] {
            let fixture = try await VoIPPushFixture()
            defer { fixture.bob.remove() }
            let harness = try NotificationServiceHarness(fixture: fixture)
            try harness.storeSettings(previews: previews, appLock: false)
            let conversation = try harness.titleConversation("Mara")
            let first = try await fixture.sealedText("Earlier in the burst")
            let second = try await fixture.sealedText("Newest in the burst")
            try fixture.serve([first, second])
            try fixture.serve([])
            try fixture.serve([])
            let notifier = RecordingNotifier()
            let app = harness.appDelivery(notifier: notifier, previews: previews, appLock: false)

            let received = try await app.handlePush(presentedRemotely: presentedRemotely)
            let stored = try fixture.messages.snapshot(conversationID: conversation).messages
            let earlierID = try XCTUnwrap(stored.first { $0.body == "Earlier in the burst" }?.id)
            let newestID = try XCTUnwrap(stored.first { $0.body == "Newest in the burst" }?.id)
            let newestContent = try await harness.deliverContent(push)

            XCTAssertTrue(received)
            XCTAssertTrue(notifier.messageIDs.isEmpty, "the app wake must not add a banner to either alert")
            try assertRewrite(
                Shown(notifier: notifier, extensionContent: newestContent, storedID: newestID),
                body: previews ? "Newest in the burst" : NotificationPayload.genericBody, fixture: fixture
            )
            XCTAssertFalse(
                try fixture.messages.wasExtensionNotified(messageID: earlierID),
                "the first push must leave the older message available for its own notification"
            )

            let earlierContent = try await harness.deliverContent(push)

            try assertRewrite(
                Shown(notifier: notifier, extensionContent: earlierContent, storedID: earlierID),
                body: previews ? "Earlier in the burst" : NotificationPayload.genericBody, fixture: fixture
            )
            XCTAssertEqual(newestContent.userInfo.count, 1)
            XCTAssertEqual(earlierContent.userInfo.count, 1)
            XCTAssertNil(try fixture.messages.newestUnannouncedIncomingMessageID(processedSince: 0))
            XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(first.guid)").count, 1)
            XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(second.guid)").count, 1)
        }
    }

    /// MSGR-4.27-IOS AC, toggle OFF, the app stores first: one notification, "New message" under the title, the text
    /// nowhere.
    func testAppFirstWithPreviewsOffShowsExactlyOneGenericNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }

        let shown = try await appStoresFirst(fixture, text: "Hidden words", previews: false, appLock: false)

        XCTAssertTrue(shown.notifier.messageIDs.isEmpty, "the app posted a second notification")
        try assertRewrite(shown, body: NotificationPayload.genericBody, fixture: fixture)
        let content = try XCTUnwrap(shown.extensionContent)
        XCTAssertFalse(visibleStrings(of: content).contains { $0.contains("Hidden words") }, "the text appears nowhere")
    }

    /// App lock on, the app stores first: one generic notification even with previews on.
    func testAppFirstWithTheAppLockOnShowsExactlyOneGenericNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }

        let shown = try await appStoresFirst(fixture, text: "Locked words", previews: true, appLock: true)

        XCTAssertTrue(shown.notifier.messageIDs.isEmpty, "the app posted a second notification")
        try assertRewrite(shown, body: NotificationPayload.genericBody, fixture: fixture)
        let content = try XCTUnwrap(shown.extensionContent)
        XCTAssertFalse(visibleStrings(of: content).contains { $0.contains("Locked words") }, "the text appears nowhere")
    }

    /// MSGR-4.27-IOS, nothing dropped and nothing repeated: a message the app's silent (legacy) wake bannered is marked
    /// as announced, so a later alert push for it — finding it stored — never ANNOUNCES it a second time; and since an
    /// empty content is not reliably suppressed without the Notification Filtering entitlement, the push does not
    /// stand beside the banner either: it removes the app's banner and shows the same message in its place, without a
    /// second sound. Exactly one notification stays on screen. Red before this round: the push completed with an
    /// empty content beside the app's banner.
    func testAMessageTheAppAlreadyBanneredIsReplacedNotRepeatedByTheExtension() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        var harness = try NotificationServiceHarness(fixture: fixture)
        let screen = ScreenAppBanners()
        harness.appBanners = screen
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText("Bannered by the app")])
        try fixture.serve([])
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: true, appLock: false)

        _ = try await app.handlePush()
        screen.post(notifier.messageIDs)
        let content = try await harness.deliverContent(push)

        let storedID = try XCTUnwrap(fixture.messages.snapshot(conversationID: conversation).messages.last?.id)
        XCTAssertEqual(notifier.messageIDs, [storedID], "the silent wake bannered the message")
        XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: storedID), "the app marked its banner")
        XCTAssertEqual(screen.removed, [storedID], "the push removed the app's banner for the same message")
        XCTAssertTrue(screen.onScreen.isEmpty, "no app banner is left beside the push's notification")
        XCTAssertEqual(content.title, "Mara")
        XCTAssertEqual(content.body, "Bannered by the app", "the replacement honors the toggle (on)")
        XCTAssertEqual(content.userInfo[NotificationPayload.localMessageIDKey] as? String, storedID)
        XCTAssertNil(content.userInfo[NotificationPayload.remoteAlertMarker], "never the generic original")
        XCTAssertNil(content.sound, "the app's banner already sounded: the replacement is silent")
    }

    /// Both messages already have app banners when their alerts start. Replacing B must retire B's registration so
    /// the next empty drain can replace A, rather than returning empty content beside A's remaining banner.
    func testSuccessiveAlertsReplaceTwoExistingAppBannersInBothToggleStates() async throws {
        for previews in [true, false] {
            let fixture = try await VoIPPushFixture()
            defer { fixture.bob.remove() }
            var harness = try NotificationServiceHarness(fixture: fixture)
            let screen = ScreenAppBanners()
            harness.appBanners = screen
            try harness.storeSettings(previews: previews, appLock: false)
            let conversation = try harness.titleConversation("Mara")
            let earlierText = "Earlier app banner A"
            let newestText = "Newest app banner B"
            try await fixture.serve([fixture.sealedText(earlierText)])
            try await fixture.serve([fixture.sealedText(newestText)])
            try fixture.serve([])
            try fixture.serve([])
            let notifier = RecordingNotifier()
            let app = harness.appDelivery(notifier: notifier, previews: previews, appLock: false)

            _ = try await app.handlePush()
            _ = try await app.handlePush()
            let stored = try fixture.messages.snapshot(conversationID: conversation).messages
            let earlierID = try XCTUnwrap(stored.first { $0.body == earlierText }?.id)
            let newestID = try XCTUnwrap(stored.first { $0.body == newestText }?.id)
            XCTAssertEqual(notifier.messageIDs, [earlierID, newestID], "each wake must have posted its sole banner")
            XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: earlierID))
            XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: newestID))
            XCTAssertNil(try fixture.messages.newestUnannouncedIncomingMessageID(processedSince: 0))
            screen.post(notifier.messageIDs)

            let newestContent = try await harness.deliverContent(push)

            XCTAssertEqual(screen.onScreen, [earlierID], "B's alert must preserve A's sole notification")
            XCTAssertEqual(screen.removed, [newestID])
            XCTAssertNil(
                fixture.messages.notificationBannerHandoff().registeredMessageID(recentWithin: .seconds(600)),
                "B's registration must not pin the next alert to a banner that was already removed"
            )

            let earlierContent = try await harness.deliverContent(push)

            XCTAssertEqual(screen.removed, [newestID, earlierID], "both alerts must replace different banners")
            XCTAssertTrue(screen.onScreen.isEmpty, "empty-content suppression cannot hide a duplicate beside A")
            for (content, messageID, text) in [
                (newestContent, newestID, newestText), (earlierContent, earlierID, earlierText),
            ] {
                XCTAssertEqual(content.title, "Mara")
                XCTAssertEqual(content.body, previews ? text : NotificationPayload.genericBody)
                XCTAssertEqual(content.userInfo[NotificationPayload.localMessageIDKey] as? String, messageID)
                XCTAssertEqual(
                    content.userInfo.count, 1, "each alert must be a routed rewrite, never empty or original"
                )
                XCTAssertNil(content.sound, "each app banner already sounded")
            }
        }
    }
}

/// The opposite race order: the extension stores first.
extension SingleNotificationRaceTests {
    /// The extension stores first: its rewrite is the one notification; the app's drain then finds a duplicate (the
    /// extension's DELETE had not landed) and posts no banner.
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

    /// The extension stores first with "Show message text" off: one notification, body New message, the text in none
    /// of its strings; the app posts nothing.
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
