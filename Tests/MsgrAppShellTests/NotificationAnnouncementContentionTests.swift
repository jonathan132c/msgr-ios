import Foundation
@testable import MsgrAppShell
import MsgrNotificationService
import MsgrStorage
import UserNotifications
import XCTest

/// The notification center finishes posting only when released; its screen is shared with the real extension run.
private struct PendingBannerNotifier: NewMessageNotifying {
    let started: XCTestExpectation
    let release: XCTestExpectation
    let recorded: RecordingNotifier
    let screen: ScreenAppBanners

    func notify(title: String, preview: String?, messageID: String, silent: Bool) async -> Bool {
        started.fulfill()
        let result = await XCTWaiter().fulfillment(of: [release], timeout: 20)
        XCTAssertEqual(result, .completed, "the pending banner was never released")
        await recorded.notify(title: title, preview: preview, messageID: messageID, silent: silent)
        screen.post([messageID])
        return true
    }

    func withdraw(messageID: String) {
        recorded.withdraw(messageID: messageID)
        screen.discardAppBanner(messageID: messageID)
    }
}

/// MSGR-4.27-IOS: notification ownership cannot use the envelope lock's timeout. Drive both processes past an
/// injected envelope wait, then count presentations without assuming empty push content is hidden.
@MainActor
final class NotificationAnnouncementContentionTests: XCTestCase {
    /// The extension's envelope wait for these runs: production's three seconds would only add real-time waiting.
    /// Ownership has no deadline of its own, so outlasting the configured envelope wait proves the same boundary.
    private static let envelopeLockTimeout: Duration = .milliseconds(500)

    private struct PendingPost {
        let core: NotificationServiceCore
        let contents: DeliveredContent
        let screen: ScreenAppBanners
        let recorded: RecordingNotifier
        let delivered: XCTestExpectation
        let release: XCTestExpectation
        let finished: XCTestExpectation
        let drain: Task<Bool, Error>
    }

    private var push: UNNotificationRequest {
        NotificationServiceHarness.request(userInfo: NotificationServiceHarness.relayPayload)
    }

    func testAnAppPostPastTheExtensionLockTimeoutStillLeavesOneToggleHonoringNotification() async throws {
        for previews in [true, false] {
            try await assertPendingAppPost(previews: previews)
        }
    }

    func testExpiryWhileAnAppPostOwnsTheLockRevokesItsLateBannerInBothToggleStates() async throws {
        for previews in [true, false] {
            try await assertPendingAppPost(previews: previews, expires: true)
        }
    }

    func testExpiryBeforeBannerRegistrationCoversTheSuspendedFinalLookupInBothToggleStates() async throws {
        for previews in [true, false] {
            try await assertExpiryBeforeRegistration(previews: previews)
        }
    }

    private func assertExpiryBeforeRegistration(previews: Bool) async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: previews, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        let envelope = try await fixture.sealedText("Not registered yet")
        try fixture.serve([envelope])
        try fixture.serve([])
        let lookupStarted = expectation(description: "the app owns notification lock inside its final notified lookup")
        let releaseLookup = expectation(description: "the final notified lookup may return")
        let selected = expectation(description: "the extension selected the app-stored message before its lock wait")
        let delivered = expectation(description: "expiry delivered while the final app lookup was held")
        let finished = expectation(description: "the app consumed expiry's handoff before acknowledging")
        let recorded = RecordingNotifier()
        let app = harness.appDelivery(notifier: recorded, previews: previews, appLock: false)
        pauseFinalLookup(app, started: lookupStarted, release: releaseLookup)
        let drain = Task {
            defer { finished.fulfill() }
            return try await app.handlePush()
        }
        await fulfillment(of: [lookupStarted], timeout: 5)
        let handoff = fixture.messages.notificationBannerHandoff()
        XCTAssertNil(
            handoff.registeredMessageID(recentWithin: .seconds(600)), "the test must pause BEFORE registration"
        )
        var environment = harness.environment
        environment.announcementSelected = { _ in selected.fulfill() }
        let core = NotificationServiceCore(environment: environment)
        let contents = DeliveredContent()
        core.didReceive(push) { content in
            contents.set(content)
            delivered.fulfill()
        }
        await fulfillment(of: [selected], timeout: 5)

        core.serviceExtensionTimeWillExpire()
        let result = await XCTWaiter().fulfillment(of: [delivered], timeout: 1)
        XCTAssertEqual(result, .completed, "expiry waited for the app's held lookup")
        releaseLookup.fulfill()
        await fulfillment(of: [finished], timeout: 10)
        let received = try await drain.value
        let messageID = try XCTUnwrap(fixture.messages.snapshot(conversationID: conversation).messages.last?.id)

        XCTAssertTrue(received)
        XCTAssertTrue(recorded.messageIDs.isEmpty, "a post registered after expiry duplicated the original alert")
        XCTAssertEqual(contents.contents.count, 1)
        assertIsOriginalAlert(contents.contents.first)
        XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: messageID))
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1)
    }

    private func pauseFinalLookup(
        _ app: DeliveryModel, started: XCTestExpectation, release: XCTestExpectation
    ) {
        app.finalNotificationLookup = { id, messages in
            started.fulfill()
            let result = await XCTWaiter().fulfillment(of: [release], timeout: 20)
            XCTAssertEqual(result, .completed, "the final notified lookup was never released")
            return await DeliveryModel.extensionNotified(
                messageID: id, lookup: { try? messages.wasExtensionNotified(messageID: $0) }
            )
        }
    }

    func testExpiryOfAnotherAlertPreservesThePendingSilentBannerInBothToggleStates() async throws {
        for previews in [true, false] {
            try await assertUnrelatedPendingBanner(previews: previews)
        }
    }

    private func assertUnrelatedPendingBanner(previews: Bool) async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let selected = expectation(description: "the extension selected unrelated alert B before waiting on A's lock")
        let post = try await startPendingAppPost(
            fixture, previews: previews, extensionText: "Unrelated alert B",
            announcementSelected: { _ in selected.fulfill() }
        )
        await fulfillment(of: [selected], timeout: 5)
        post.core.serviceExtensionTimeWillExpire()
        let result = await XCTWaiter().fulfillment(of: [post.delivered], timeout: 1)
        XCTAssertEqual(result, .completed, "B's expiry waited for A's notification-center callback")
        post.release.fulfill()
        await fulfillment(of: [post.finished], timeout: 10)
        let received = try await post.drain.value
        let appMessageID = try XCTUnwrap(post.recorded.messageIDs.first)
        let conversation = try ConversationStore(database: fixture.bob.database)
            .openOrCreateDirectConversation(aci: fixture.aliceAci)
        let stored = try fixture.messages.snapshot(conversationID: conversation).messages
        let alertMessageID = try XCTUnwrap(stored.first { $0.body == "Unrelated alert B" }?.id)

        XCTAssertTrue(received)
        XCTAssertEqual(stored.count, 2)
        XCTAssertTrue(fixture.messages.notificationBannerHandoff().isRevoked(messageID: alertMessageID))
        XCTAssertEqual(post.recorded.messageIDs.count, 1, "the silent wake must keep its only banner")
        XCTAssertTrue(post.recorded.withdrawnMessageIDs.isEmpty, "B's original alert supplies no notification for A")
        XCTAssertEqual(post.screen.onScreen, [appMessageID])
        XCTAssertFalse(fixture.messages.notificationBannerHandoff().isRevoked(messageID: appMessageID))
        XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: appMessageID))
        XCTAssertEqual(post.contents.contents.count, 1)
        assertIsOriginalAlert(post.contents.contents.first)
        XCTAssertEqual(
            post.screen.onScreen.count + post.contents.contents.count, 2, "both incoming messages need notice"
        )
    }

    private func assertPendingAppPost(previews: Bool, expires: Bool = false) async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let post = try await startPendingAppPost(fixture, previews: previews)
        // A real lock wait supplies the boundary signal; no sleep followed by an asynchronous-effect assertion.
        let probe = fixture.messages.makeNotificationLock()
        let enteredBeforePost = await probe.acquire(timeout: Self.envelopeLockTimeout + .milliseconds(500))
        probe.release()
        XCTAssertFalse(enteredBeforePost, "the app must own the decision throughout the pending post")
        if expires {
            post.core.serviceExtensionTimeWillExpire()
            // The center's add callback is STILL held: expiry cannot depend on its completion or on the app lock.
            let result = await XCTWaiter().fulfillment(of: [post.delivered], timeout: 1)
            XCTAssertEqual(result, .completed, "expiry waited for the app's notification-center callback")
            XCTAssertTrue(post.screen.onScreen.isEmpty)
        }
        post.release.fulfill()
        await fulfillment(of: [post.finished], timeout: 10)
        let received = try await post.drain.value
        XCTAssertTrue(received)
        let messageID = try XCTUnwrap(post.recorded.messageIDs.first)
        if expires {
            XCTAssertEqual(post.contents.contents.count, 1)
            assertIsOriginalAlert(post.contents.contents.first)
            XCTAssertEqual(post.recorded.withdrawnMessageIDs, [messageID], "the late post ignored expiry's handoff")
            XCTAssertEqual(
                post.screen.onScreen.count + post.contents.contents.count, 1, "the late app banner duplicates expiry"
            )
            XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: messageID))
        } else {
            await fulfillment(of: [post.delivered], timeout: 10)
            try assertOneReplacement(
                contents: post.contents.contents, messageID: messageID, screen: post.screen,
                previews: previews, messages: fixture.messages
            )
        }
    }

    private func startPendingAppPost(
        _ fixture: VoIPPushFixture,
        previews: Bool,
        extensionText: String? = nil,
        announcementSelected: @escaping @Sendable (String?) -> Void = { _ in }
    ) async throws -> PendingPost {
        var harness = try NotificationServiceHarness(fixture: fixture)
        harness.lockTimeout = Self.envelopeLockTimeout
        let screen = ScreenAppBanners()
        harness.appBanners = screen
        try harness.storeSettings(previews: previews, appLock: false)
        _ = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText("Pending app banner")])
        if let extensionText {
            try await fixture.serve([fixture.sealedText(extensionText)])
        } else {
            try fixture.serve([])
        }
        let posting = expectation(description: "the app's notification-center post is pending")
        let releasePost = expectation(description: "the notification center may finish posting")
        let drainFinished = expectation(description: "the app finished posting, marking and acknowledging")
        let fetched = expectation(description: "the competing extension fetched its mailbox")
        let delivered = expectation(description: "the extension handed back its one presentation")
        let recorded = RecordingNotifier()
        let notifier = PendingBannerNotifier(
            started: posting, release: releasePost, recorded: recorded, screen: screen
        )
        let app = harness.appDelivery(notifier: notifier, previews: previews, appLock: false)
        let drain = Task {
            defer { drainFinished.fulfill() }
            return try await app.handlePush()
        }
        await fulfillment(of: [posting], timeout: 5)

        fixture.bob.server.hold(VoIPPushFixture.getMessages) { fetched.fulfill() }
        var environment = harness.environment
        environment.announcementSelected = announcementSelected
        let core = NotificationServiceCore(environment: environment)
        let contents = DeliveredContent()
        core.didReceive(push) { content in
            contents.set(content)
            delivered.fulfill()
        }
        await fulfillment(of: [fetched], timeout: 5)
        fixture.bob.server.release(VoIPPushFixture.getMessages)
        return PendingPost(
            core: core, contents: contents, screen: screen, recorded: recorded, delivered: delivered,
            release: releasePost, finished: drainFinished, drain: drain
        )
    }

    private func assertOneReplacement(
        contents: [UNNotificationContent],
        messageID: String,
        screen: ScreenAppBanners,
        previews: Bool,
        messages: MessageStore
    ) throws {
        let content = try XCTUnwrap(contents.first)
        XCTAssertEqual(contents.count, 1)
        XCTAssertEqual(screen.removed, [messageID])
        XCTAssertEqual(screen.onScreen.count + contents.count, 1, "an app banner remains beside the push")
        XCTAssertEqual(content.title, "Mara")
        XCTAssertEqual(content.body, previews ? "Pending app banner" : NotificationPayload.genericBody)
        XCTAssertEqual(content.userInfo[NotificationPayload.localMessageIDKey] as? String, messageID)
        XCTAssertNil(content.sound, "replacement must not sound twice")
        XCTAssertTrue(try messages.wasExtensionNotified(messageID: messageID))
    }
}

/// The opposite direction: the extension owns the notification lock while the app's silent wake waits.
extension NotificationAnnouncementContentionTests {
    func testASilentWakeKeepsItsOnlyBannerWhileTheExtensionOwnsTheLock() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        var harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        _ = try harness.titleConversation("Mara")
        try fixture.serve([])
        let envelope = try await fixture.sealedText("Silent wake's only notification")
        try fixture.serve([envelope])
        let queryStarted = expectation(description: "the extension owns the lock during its notification lookup")
        let releaseQuery = expectation(description: "the notification center may finish its lookup")
        let extensionFinished = expectation(description: "the extension finished its lookup and released ownership")
        let stored = expectation(description: "the silent wake committed its incoming message")
        let appFinished = expectation(description: "the silent wake finished its deferred announcement and ack")
        harness.appBanners = PausedAppBanners(
            screen: ScreenAppBanners(), queryStarted: queryStarted, releaseQuery: releaseQuery
        )
        let extensionRun = ExtensionDelivery(environment: harness.environment)
        let extensionTask = Task {
            defer { extensionFinished.fulfill() }
            return await extensionRun.run()
        }
        await fulfillment(of: [queryStarted], timeout: 5)

        let notifier = RecordingNotifier()
        let app = harness.appDelivery(
            notifier: notifier, previews: true, appLock: false, onStored: { stored.fulfill() }
        )
        let appTask = Task {
            defer { appFinished.fulfill() }
            return try await app.handlePush()
        }
        await fulfillment(of: [stored], timeout: 5)
        let probe = fixture.messages.makeNotificationLock()
        // The app's ownership wait has no deadline (`acquireForNotification`); a bounded probe confirms the
        // extension's lookup still owns the actual lock while the stored message waits for its announcement.
        let enteredDuringLookup = await probe.acquire(timeout: .seconds(1))
        probe.release()
        XCTAssertFalse(enteredDuringLookup)
        releaseQuery.fulfill()
        await fulfillment(of: [extensionFinished, appFinished], timeout: 10)
        _ = await extensionTask.value
        let received = try await appTask.value

        XCTAssertTrue(received)
        XCTAssertEqual(notifier.messageIDs.count, 1, "a silent / legacy wake lost its sole notification")
        XCTAssertEqual(notifier.previews, ["Silent wake's only notification"])
        XCTAssertEqual(notifier.silents, [false])
        let messageID = try XCTUnwrap(notifier.messageIDs.first)
        XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: messageID))
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1)
    }
}
