import Foundation
@testable import MsgrAppShell
import MsgrNotificationService
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-4.27-IOS accepted AC1 exception (docs/notification-extension.md, "Accepted AC1 exception, tracked by
/// MSGR-473"): pins the one case AC1 puts out of scope until a push-correlation contract exists. The app bannered
/// message A, then A's own alert push finds its mailbox request failing or expiring. With the relay's id-less payload
/// the extension cannot tell A from an unfetched B (`AppBannerInterruptionTests` keeps A's banner for B), so A shows
/// twice. When MSGR-473's correlation id lands, the payload fixture gains its key,
/// `testTheRelayAlertCarriesNoCorrelationIdentifier` goes red, and these cases must flip to exactly one presentation.
@MainActor
final class SameMessageAlertGapTests: XCTestCase {
    private var push: UNNotificationRequest {
        NotificationServiceHarness.request(userInfo: NotificationServiceHarness.relayPayload)
    }

    func testTheRelayAlertCarriesNoCorrelationIdentifier() {
        let keys = Set(NotificationServiceHarness.relayPayload.keys.compactMap { $0 as? String })
        XCTAssertEqual(
            keys, ["aps", NotificationPayload.remoteAlertMarker],
            "a correlation key arrived: close the MSGR-473 exception and flip SameMessageAlertGapTests"
        )
    }

    func testKnownGapAFailedFetchOfTheSameMessageLeavesItsBannerBesideTheOriginalInBothToggleStates() async throws {
        for previews in [true, false] {
            try await assertSameMessageGap(previews: previews, expires: false)
        }
    }

    func testKnownGapExpiryOfTheSameMessageLeavesItsBannerBesideTheOriginalInBothToggleStates() async throws {
        for previews in [true, false] {
            try await assertSameMessageGap(previews: previews, expires: true)
        }
    }

    private func assertSameMessageGap(previews: Bool, expires: Bool) async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        var harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: previews, appLock: false)
        _ = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText("Message A")])
        // Queued behind A's page: A's own alert push then finds an empty mailbox (expiry) or a failing one.
        if expires {
            try fixture.serve([])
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
        let fetched = expectation(description: "A's alert reached its mailbox request")
        let handed = expectation(description: "A's alert handed back its presentation")
        fixture.bob.server.hold(VoIPPushFixture.getMessages) { fetched.fulfill() }
        defer { fixture.bob.server.release(VoIPPushFixture.getMessages) }
        let core = NotificationServiceCore(environment: harness.environment)
        let contents = DeliveredContent()
        core.didReceive(push) { content in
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

        XCTAssertEqual(contents.contents.count, 1)
        assertIsOriginalAlert(contents.contents.first)
        XCTAssertEqual(screen.onScreen, [messageID])
        XCTAssertTrue(screen.removed.isEmpty)
        XCTAssertFalse(fixture.messages.notificationBannerHandoff().isRevoked(messageID: messageID))
        XCTAssertEqual(
            screen.onScreen.count + contents.contents.count, 2,
            "the MSGR-473 same-message duplicate changed: if a correlation id closed it, flip this to 1"
        )
    }
}
