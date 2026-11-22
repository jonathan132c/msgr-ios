import Foundation
@testable import MsgrAppShell
import MsgrNotificationService
@testable import MsgrStorage
import UserNotifications
import XCTest

/// Holds the actual removal until expiry has claimed the content handler.
private struct PendingAppBannerRemoval: AppBannerReplacing {
    let screen: ScreenAppBanners
    let started: XCTestExpectation
    let release: XCTestExpectation
    let finished: XCTestExpectation

    func deliveredAppBannerMessageIDs() async -> [String] {
        await screen.deliveredAppBannerMessageIDs()
    }

    func removeAppBanners(messageID: String) async {
        defer { finished.fulfill() }
        started.fulfill()
        let result = await XCTWaiter().fulfillment(of: [release], timeout: 20)
        XCTAssertEqual(result, .completed, "the pending banner removal was never released")
        if screen.onScreen.contains(messageID) {
            await screen.removeAppBanners(messageID: messageID)
        }
    }

    func discardAppBanner(messageID: String) {
        screen.discardAppBanner(messageID: messageID)
    }
}

/// MSGR-4.27-IOS: a failure's original alert is a presentation too. Count it together with the app's delivered
/// banners, including expiry while the notification center is suspended. No empty-content suppression is assumed.
@MainActor
final class AppBannerInterruptionTests: XCTestCase {
    private var push: UNNotificationRequest {
        NotificationServiceHarness.request(userInfo: NotificationServiceHarness.relayPayload)
    }

    /// No incoming row exists when the extension starts. A silent wake then stores, posts and marks the message while
    /// extension's GET is held; expiry must discover it before presenting the original, in either toggle state.
    func testExpiryWithdrawsABannerPostedDuringTheHeldDrainInBothToggleStates() async throws {
        for previews in [true, false] {
            try await assertBannerDuringDrain(previews: previews, expires: true)
        }
    }

    func testAFailedDownloadWithdrawsABannerPostedDuringTheHeldDrainInBothToggleStates() async throws {
        for previews in [true, false] {
            try await assertBannerDuringDrain(previews: previews, expires: false)
        }
    }

    private func assertBannerDuringDrain(previews: Bool, expires: Bool) async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        var harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: previews, appLock: false)
        _ = try harness.titleConversation("Mara")
        if expires {
            try fixture.serve([])
        } else {
            // An HTTP failure can be held by the stub; a transport failure completes before its hold boundary.
            fixture.bob.server.on(VoIPPushFixture.getMessages, RouteResponse(status: 503))
        }
        let envelope = try await fixture.sealedText("Bannered during GET")
        try fixture.serve([envelope])
        let screen = ScreenAppBanners()
        harness.appBanners = screen
        let fetched = XCTestExpectation(description: "the extension reached its mailbox before drain-result selection")
        let handed = expectation(description: "the original alert was delivered after early banner cleanup")
        fixture.bob.server.hold(VoIPPushFixture.getMessages) { fetched.fulfill() }
        defer { fixture.bob.server.release(VoIPPushFixture.getMessages) }
        var environment = harness.environment
        environment.announcementSelected = { _ in
            XCTFail("a failed or expired drain must not reach post-drain announcement selection")
        }
        let core = NotificationServiceCore(environment: environment)
        let contents = DeliveredContent()
        core.didReceive(push) { content in
            XCTAssertTrue(screen.onScreen.isEmpty, "the original alert was presented beside the app's banner")
            contents.set(content)
            handed.fulfill()
        }
        await fulfillment(of: [fetched], timeout: 5)
        XCTAssertTrue(screen.onScreen.isEmpty, "the extension must start before any app banner exists")
        XCTAssertNil(try fixture.messages.newestUnannouncedIncomingMessageID(processedSince: 0))
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: previews, appLock: false)
        _ = try await app.handlePush()
        let messageID = try XCTUnwrap(notifier.messageIDs.first)
        XCTAssertEqual(notifier.previews, [previews ? "Bannered during GET" : nil])
        XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: messageID))
        screen.post([messageID])
        if expires {
            core.serviceExtensionTimeWillExpire()
        } else {
            fixture.bob.server.release(VoIPPushFixture.getMessages)
        }
        // The expiry arm keeps GET held until after delivery: cleanup must not join the mailbox request.
        await fulfillment(of: [handed], timeout: 5)

        try assertBannerWithdrawnForOriginal(fixture: fixture, screen: screen, contents: contents, messageID: messageID)
    }

    /// A recent registration cannot associate its message with this alert: before B is fetched, failure and expiry
    /// must leave A's sole banner intact.
    func testExpiryBeforeFetchingAnotherMessagePreservesTheExistingBannerInBothToggleStates() async throws {
        for previews in [true, false] {
            try await assertUnfetchedAlertPreservesBanner(previews: previews, expires: true)
        }
    }

    func testAFailedDownloadOfAnotherMessagePreservesTheExistingBannerInBothToggleStates() async throws {
        for previews in [true, false] {
            try await assertUnfetchedAlertPreservesBanner(previews: previews, expires: false)
        }
    }

    private func assertUnfetchedAlertPreservesBanner(previews: Bool, expires: Bool) async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        var harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: previews, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText("Silent message A")])
        let unfetched = try await fixture.sealedText("Unfetched alert B")
        if expires {
            try fixture.serve([unfetched])
        } else {
            fixture.bob.server.on(VoIPPushFixture.getMessages, RouteResponse(status: 503))
        }
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: previews, appLock: false)
        _ = try await app.handlePush()
        let messageID = try XCTUnwrap(notifier.messageIDs.first)
        let screen = ScreenAppBanners()
        screen.post([messageID])
        harness.appBanners = screen
        let fetched = expectation(description: "B's download is held before any message is selected")
        let handed = expectation(description: "B's original alert was delivered without withdrawing A")
        fixture.bob.server.hold(VoIPPushFixture.getMessages) { fetched.fulfill() }
        defer { fixture.bob.server.release(VoIPPushFixture.getMessages) }
        var environment = harness.environment
        environment.announcementSelected = { _ in XCTFail("B's drain must not reach successful selection") }
        let core = NotificationServiceCore(environment: environment)
        let contents = DeliveredContent()
        core.didReceive(push) { content in
            XCTAssertEqual(screen.onScreen, [messageID], "B's original alert cannot replace A's sole banner")
            contents.set(content)
            handed.fulfill()
        }
        await fulfillment(of: [fetched], timeout: 5)
        if expires {
            core.serviceExtensionTimeWillExpire()
        } else {
            fixture.bob.server.release(VoIPPushFixture.getMessages)
        }
        await fulfillment(of: [handed], timeout: 5)

        XCTAssertTrue(screen.removed.isEmpty)
        XCTAssertFalse(fixture.messages.notificationBannerHandoff().isRevoked(messageID: messageID))
        XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: messageID))
        XCTAssertEqual(try fixture.messages.snapshot(conversationID: conversation).messages.count, 1)
        XCTAssertTrue(fixture.bob.server.requests("DELETE /v1/messages/\(unfetched.guid)").isEmpty)
        XCTAssertEqual(contents.contents.count, 1)
        assertIsOriginalAlert(contents.contents.first)
        XCTAssertEqual(screen.onScreen.count + contents.contents.count, 2, "each of A and B needs its own notice")
    }

    func testStoppingDuringTheBannerLookupRemovesTheBannerBeforeTheOriginalFallback() async throws {
        for previews in [true, false] {
            let fixture = try await VoIPPushFixture()
            defer { fixture.bob.remove() }
            let setup = try await bannerFirst(fixture, previews: previews)
            var harness = setup.harness
            let screen = setup.screen
            let messageID = setup.messageID
            let queryStarted = expectation(description: "the extension is reading delivered app banners")
            let releaseQuery = expectation(description: "the notification center may return its app banners")
            let finished = expectation(description: "the stopped run completed its banner cleanup")
            harness.appBanners = PausedAppBanners(
                screen: screen, queryStarted: queryStarted, releaseQuery: releaseQuery
            )
            let run = ExtensionDelivery(environment: harness.environment)
            let task = Task {
                defer { finished.fulfill() }
                return await run.run()
            }
            await fulfillment(of: [queryStarted], timeout: 5)
            await run.stop()
            releaseQuery.fulfill()
            await fulfillment(of: [finished], timeout: 5)
            let outcome = await task.value

            XCTAssertEqual(outcome, .failed, "an interrupted lookup keeps the original-alert fallback")
            XCTAssertEqual(screen.removed, [messageID])
            // NotificationServiceCore presents the original for .failed; it must be the only presentation.
            XCTAssertEqual(screen.onScreen.count + 1, 1, "the original fallback duplicates the app banner")
        }
    }

    func testAStorageFailureAfterTheBannerLookupLeavesOnlyTheOriginalAlert() async throws {
        for previews in [true, false] {
            try await assertInterruptedCore(previews: previews, expires: false)
        }
    }

    func testExpiryDuringTheBannerLookupLeavesOnlyTheOriginalAlert() async throws {
        for previews in [true, false] {
            try await assertInterruptedCore(previews: previews, expires: true)
        }
    }

    func testExpiryDoesNotWaitForAHeldBannerRemovalAndReleasesOwnership() async throws {
        for previews in [true, false] {
            let fixture = try await VoIPPushFixture()
            defer { fixture.bob.remove() }
            let setup = try await bannerFirst(fixture, previews: previews)
            var harness = setup.harness
            let screen = setup.screen
            let messageID = setup.messageID
            let started = expectation(description: "the notification center started removing the app banner")
            let release = expectation(description: "the notification center may remove the app banner")
            let finished = expectation(description: "the late removal callback returned")
            let handed = expectation(description: "expiry delivered without the held removal callback")
            harness.appBanners = PendingAppBannerRemoval(
                screen: screen, started: started, release: release, finished: finished
            )
            let core = NotificationServiceCore(environment: harness.environment)
            let contents = DeliveredContent()
            core.didReceive(push) { content in
                XCTAssertTrue(screen.onScreen.isEmpty, "expiry presented before the app banner was removed")
                contents.set(content)
                handed.fulfill()
            }
            await fulfillment(of: [started], timeout: 5)

            core.serviceExtensionTimeWillExpire()
            let result = await XCTWaiter().fulfillment(of: [handed], timeout: 1)
            XCTAssertEqual(result, .completed, "expiry waited for an unbounded notification-center callback")
            let probe = fixture.messages.makeNotificationLock()
            let released = await probe.acquire(timeout: .zero)
            probe.release()
            XCTAssertTrue(released, "expiry kept notification ownership while a callback was held")
            release.fulfill()
            await fulfillment(of: [finished], timeout: 5)

            XCTAssertEqual(screen.removed, [messageID])
            XCTAssertEqual(contents.contents.count, 1)
            XCTAssertEqual(screen.onScreen.count + contents.contents.count, 1)
            assertIsOriginalAlert(contents.contents.first)
        }
    }
}

/// What `bannerFirst` set up: the app already bannered one message, which is on screen.
private struct BannerFirstSetup {
    let harness: NotificationServiceHarness
    let screen: ScreenAppBanners
    let messageID: String
}

extension AppBannerInterruptionTests {
    private func bannerFirst(_ fixture: VoIPPushFixture, previews: Bool) async throws -> BannerFirstSetup {
        var harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: previews, appLock: false)
        _ = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText("Already bannered")])
        try fixture.serve([])
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: previews, appLock: false)
        _ = try await app.handlePush()
        let messageID = try XCTUnwrap(notifier.messageIDs.first)
        let screen = ScreenAppBanners()
        screen.post([messageID])
        harness.appBanners = screen
        return BannerFirstSetup(harness: harness, screen: screen, messageID: messageID)
    }

    /// The banner posted during the held drain was withdrawn and revoked; the original alert is the one presentation.
    private func assertBannerWithdrawnForOriginal(
        fixture: VoIPPushFixture,
        screen: ScreenAppBanners,
        contents: DeliveredContent,
        messageID: String
    ) throws {
        XCTAssertEqual(screen.removed, [messageID])
        XCTAssertEqual(contents.contents.count, 1, "the fallback must call the handler exactly once")
        XCTAssertEqual(screen.onScreen.count + contents.contents.count, 1, "the fallback duplicated the app banner")
        assertIsOriginalAlert(contents.contents.first)
        XCTAssertEqual(fixture.bob.server.requests(VoIPPushFixture.getMessages).count, 2)
        XCTAssertTrue(fixture.messages.notificationBannerHandoff().isRevoked(messageID: messageID))
        XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: messageID))
    }

    private func assertInterruptedCore(previews: Bool, expires: Bool) async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let setup = try await bannerFirst(fixture, previews: previews)
        var harness = setup.harness
        let screen = setup.screen
        let messageID = setup.messageID
        let queryStarted = expectation(description: "the extension is reading delivered app banners")
        let releaseQuery = expectation(description: "the notification center may return its app banners")
        let handed = expectation(description: "the original alert was delivered after banner cleanup")
        harness.appBanners = PausedAppBanners(
            screen: screen, queryStarted: queryStarted, releaseQuery: releaseQuery
        )
        let core = NotificationServiceCore(environment: harness.environment)
        let contents = DeliveredContent()
        core.didReceive(push) { content in
            XCTAssertTrue(screen.onScreen.isEmpty, "the handler presented beside an app banner")
            contents.set(content)
            handed.fulfill()
        }
        await fulfillment(of: [queryStarted], timeout: 5)
        do {
            if expires {
                core.serviceExtensionTimeWillExpire()
            } else {
                // The fallback selection already succeeded; only the subsequent per-banner check must now fail.
                try await fixture.bob.database.queue.write { db in
                    try db.execute(sql: "DROP TABLE processed_envelopes")
                }
            }
        } catch {
            releaseQuery.fulfill()
            await fulfillment(of: [handed], timeout: 5)
            throw error
        }
        if expires {
            // Keep the lookup parked until expiry has returned its fallback. This proves the handler and ownership
            // no longer depend on notification-center callbacks, even one that never answers within our lifetime.
            let result = await XCTWaiter().fulfillment(of: [handed], timeout: 1)
            XCTAssertEqual(result, .completed, "expiry waited for the held notification-center lookup")
            let probe = fixture.messages.makeNotificationLock()
            let released = await probe.acquire(timeout: .zero)
            probe.release()
            XCTAssertTrue(released, "the held lookup retained ownership after expiry")
        }
        releaseQuery.fulfill()
        if !expires {
            await fulfillment(of: [handed], timeout: 5)
        }

        XCTAssertEqual(screen.removed, [messageID])
        XCTAssertEqual(contents.contents.count, 1, "the handler must complete exactly once")
        XCTAssertEqual(screen.onScreen.count + contents.contents.count, 1, "the fallback duplicates the app banner")
        assertIsOriginalAlert(contents.contents.first)
    }
}
