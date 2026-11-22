import Foundation
@testable import MsgrAppShell
import MsgrNotificationService
@testable import MsgrStorage
import UserNotifications
import XCTest

/// Holds the notification-center lookup until the test has stopped the run or made its store unreadable.
struct PausedAppBanners: AppBannerReplacing {
    let screen: ScreenAppBanners
    let queryStarted: XCTestExpectation
    let releaseQuery: XCTestExpectation

    func deliveredAppBannerMessageIDs() async -> [String] {
        queryStarted.fulfill()
        let result = await XCTWaiter().fulfillment(of: [releaseQuery], timeout: 20)
        XCTAssertEqual(result, .completed, "the notification-center lookup was never released")
        return await screen.deliveredAppBannerMessageIDs()
    }

    func removeAppBanners(messageID: String) async {
        await screen.removeAppBanners(messageID: messageID)
    }

    func discardAppBanner(messageID: String) {
        screen.discardAppBanner(messageID: messageID)
    }
}

/// Holds completion of banner removal so privacy changes happen after selection, before the replacement is built.
private struct PausedBannerRemoval: AppBannerReplacing {
    let screen: ScreenAppBanners
    let removalStarted: XCTestExpectation
    let releaseRemoval: XCTestExpectation

    func deliveredAppBannerMessageIDs() async -> [String] {
        await screen.deliveredAppBannerMessageIDs()
    }

    func removeAppBanners(messageID: String) async {
        await screen.removeAppBanners(messageID: messageID)
        removalStarted.fulfill()
        let result = await XCTWaiter().fulfillment(of: [releaseRemoval], timeout: 20)
        XCTAssertEqual(result, .completed, "the notification-center removal was never released")
    }

    func discardAppBanner(messageID: String) {
        screen.discardAppBanner(messageID: messageID)
    }
}

/// MSGR-4.27-IOS: an alert push for a message the APP already bannered (a silent wake or a backgrounded socket) never
/// completes with an empty content beside that banner — which a device without the Notification Filtering entitlement
/// may still display as the relay's generic, toggle-ignoring alert, the duplicate. The extension removes the app's
/// banner and shows the same message in its place, through the same preview gate, silently; only with no app banner on
/// screen (a dismissed notification, a receipts / typing push) is the content empty.
@MainActor
final class AppBannerReplacementTests: XCTestCase {
    private var push: UNNotificationRequest {
        NotificationServiceHarness.request(userInfo: NotificationServiceHarness.relayPayload)
    }

    private struct Run {
        let content: UNNotificationContent
        let screen: ScreenAppBanners
        let storedID: String
    }

    /// The app's silent wake stores and banners `text`; `bannerOnScreen` decides whether that banner is still shown
    /// when the relay's alert push for the same message reaches the extension (whose drain then finds nothing new).
    private func appBannersFirst(
        _ fixture: VoIPPushFixture,
        text: String,
        previews: Bool,
        bannerOnScreen: Bool = true,
        readBeforePush: Bool = false
    ) async throws -> Run {
        var harness = try NotificationServiceHarness(fixture: fixture)
        let screen = ScreenAppBanners()
        harness.appBanners = screen
        try harness.storeSettings(previews: previews, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText(text)])
        try fixture.serve([])
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: previews, appLock: false)

        _ = try await app.handlePush()
        let storedID = try XCTUnwrap(fixture.messages.snapshot(conversationID: conversation).messages.last?.id)
        XCTAssertEqual(notifier.messageIDs, [storedID], "the app's wake bannered the message")
        if bannerOnScreen {
            screen.post(notifier.messageIDs)
        }
        if readBeforePush {
            try fixture.messages.markRead(conversationID: conversation, messageIDs: [storedID])
        }
        let content = try await harness.deliverContent(push)
        return Run(content: content, screen: screen, storedID: storedID)
    }

    /// Toggle OFF: the replacement is "New message" under the title, the text in none of its strings, and the app's
    /// banner is gone — one notification.
    func testAReplacedBannerWithPreviewsOffIsOneGenericNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }

        let run = try await appBannersFirst(fixture, text: "Hidden words", previews: false)

        XCTAssertEqual(run.screen.removed, [run.storedID])
        XCTAssertTrue(run.screen.onScreen.isEmpty, "no app banner is left beside the push's notification")
        XCTAssertEqual(run.content.title, "Mara")
        XCTAssertEqual(run.content.body, NotificationPayload.genericBody)
        XCTAssertFalse(
            visibleStrings(of: run.content).contains { $0.contains("Hidden words") }, "the text appears nowhere"
        )
        XCTAssertEqual(run.content.userInfo[NotificationPayload.localMessageIDKey] as? String, run.storedID)
        XCTAssertNil(run.content.sound, "the replacement never sounds a second time")
    }

    /// The app's banner was already dismissed: nothing is on screen to duplicate, so the push completes empty (the one
    /// remaining `nothingNew` case) and nothing is removed.
    func testWithNoAppBannerOnScreenThePushStaysEmpty() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }

        let run = try await appBannersFirst(fixture, text: "Dismissed", previews: true, bannerOnScreen: false)

        XCTAssertTrue(run.screen.removed.isEmpty)
        assertIsSilent(run.content)
    }

    /// Read state does not remove a delivered banner. Returning empty content beside it still displays two
    /// notifications on an unentitled device, so replace it through the gate in both toggle states.
    func testABannerForAReadMessageIsReplacedWithExactlyOneToggleHonoringNotification() async throws {
        for previews in [true, false] {
            let fixture = try await VoIPPushFixture()
            defer { fixture.bob.remove() }

            let run = try await appBannersFirst(
                fixture, text: "Already read", previews: previews, readBeforePush: true
            )

            XCTAssertEqual(run.screen.removed, [run.storedID])
            // Count even an empty push content as a presentation: suppression is not granted to this app.
            XCTAssertEqual(run.screen.onScreen.count + 1, 1, "an app banner remains beside the push")
            XCTAssertEqual(run.content.title, "Mara")
            XCTAssertEqual(run.content.body, previews ? "Already read" : NotificationPayload.genericBody)
            XCTAssertEqual(run.content.userInfo[NotificationPayload.localMessageIDKey] as? String, run.storedID)
            XCTAssertNil(run.content.sound, "the read message's banner already sounded")
        }
    }

    /// MSGR-4.27-IOS: the notification-center operation suspends. A replacement must use settings read after that
    /// operation, rather than the preview that was allowed before it. The route remains the removed banner's message.
    func testTurningPreviewsOffDuringRemovalHidesTextInTheReplacement() async throws {
        try await assertPrivacyChangeDuringRemoval(previews: false, appLock: false)
    }

    func testEnablingAppLockDuringRemovalHidesTextInTheReplacement() async throws {
        try await assertPrivacyChangeDuringRemoval(previews: true, appLock: true)
    }

    func testUnreadableSettingsAfterRemovalHideTextInTheReplacement() async throws {
        try await assertPrivacyChangeDuringRemoval(previews: true, appLock: false, breakPreferences: true)
    }

    private func assertPrivacyChangeDuringRemoval(
        previews: Bool,
        appLock: Bool,
        breakPreferences: Bool = false
    ) async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        var harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        _ = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText("Previously allowed words")])
        try fixture.serve([])
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: true, appLock: false)
        _ = try await app.handlePush()
        let messageID = try XCTUnwrap(notifier.messageIDs.first)
        let screen = ScreenAppBanners()
        screen.post([messageID])
        let removalStarted = expectation(description: "the extension selected and removed the app banner")
        let releaseRemoval = expectation(description: "the notification center may finish removing the banner")
        let finished = expectation(description: "the extension delivered its replacement after the privacy change")
        harness.appBanners = PausedBannerRemoval(
            screen: screen, removalStarted: removalStarted, releaseRemoval: releaseRemoval
        )
        // UNNotificationContent is not Sendable: the task hands it back through the lock-guarded box instead.
        let delivered = DeliveredContent()
        let delivery = Task { [harness] in
            defer { finished.fulfill() }
            if let content = await harness.deliver(push) {
                delivered.set(content)
            }
        }
        await fulfillment(of: [removalStarted], timeout: 5)

        do {
            if breakPreferences {
                try await fixture.bob.database.queue.write { db in try db.execute(sql: "DROP TABLE preferences") }
            } else {
                try harness.storeSettings(previews: previews, appLock: appLock)
            }
        } catch {
            releaseRemoval.fulfill()
            await delivery.value
            throw error
        }
        releaseRemoval.fulfill()
        await fulfillment(of: [finished], timeout: 5)
        await delivery.value
        let content = try XCTUnwrap(delivered.contents.first, "the extension handed back nothing")

        XCTAssertEqual(screen.removed, [messageID])
        XCTAssertTrue(screen.onScreen.isEmpty, "no app banner remains beside the replacement")
        XCTAssertEqual(content.title, "Mara")
        XCTAssertEqual(content.body, NotificationPayload.genericBody)
        XCTAssertFalse(visibleStrings(of: content).contains { $0.contains("Previously allowed words") })
        XCTAssertEqual(content.userInfo[NotificationPayload.localMessageIDKey] as? String, messageID)
        XCTAssertEqual(content.userInfo.count, 1, "privacy changes must preserve only the local tap route")
        XCTAssertNil(content.sound, "the removed app banner already sounded")
    }

    /// The production extension reads the real notification center — never the test-only `NoAppBanners`, which would
    /// quietly bring the empty content back.
    func testTheProductionEnvironmentReadsTheNotificationCenter() {
        XCTAssertTrue(NotificationServiceEnvironment.production().appBanners is NotificationCenterAppBanners)
    }

    /// A random request id cannot be removed while add's callback is held: expiry must name the actual app request.
    func testTheActualAppRequestUsesTheSameStableLocalIdentifierAsExpiryWithdrawal() {
        let messageID = UUID().uuidString
        let request = LocalMessageNotifier.request(
            title: "Mara", preview: nil, messageID: messageID, silent: false
        )

        XCTAssertEqual(request.identifier, "msgr.message.\(messageID.lowercased())")
        XCTAssertEqual(request.identifier, DeliveredBanner.appRequestIdentifier(messageID: messageID.lowercased()))
        XCTAssertNil(request.trigger, "only an app-created local notification may use the withdrawal identifier")
        XCTAssertEqual(request.content.userInfo[NotificationPayload.localMessageIDKey] as? String, messageID)
    }

    /// Only the app's LOCAL banners are named or removed, newest first, each once; the relay's alerts and the
    /// extension's own rewrites (push-triggered) and unrouted notifications never are.
    func testOnlyLocalRoutedBannersAreNamedNewestFirst() {
        let delivered = [
            DeliveredBanner(identifier: "a", date: Date(timeIntervalSince1970: 10), fromPush: false, messageID: "m1"),
            DeliveredBanner(identifier: "b", date: Date(timeIntervalSince1970: 30), fromPush: true, messageID: "m2"),
            DeliveredBanner(identifier: "c", date: Date(timeIntervalSince1970: 20), fromPush: false, messageID: "m3"),
            DeliveredBanner(identifier: "d", date: Date(timeIntervalSince1970: 40), fromPush: false, messageID: nil),
            DeliveredBanner(identifier: "e", date: Date(timeIntervalSince1970: 5), fromPush: false, messageID: "M1"),
        ]

        XCTAssertEqual(DeliveredBanner.appBannerMessageIDs(in: delivered), ["m3", "m1"])
        XCTAssertEqual(DeliveredBanner.appBannerIdentifiers(in: delivered, messageID: "m1"), ["a", "e"])
        XCTAssertEqual(
            DeliveredBanner.appBannerIdentifiers(in: delivered, messageID: "m2"), [],
            "a push-triggered notification is never removed"
        )
    }
}
