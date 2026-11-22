import Foundation
@testable import MsgrAppShell
import MsgrNotificationService
import UserNotifications
import XCTest

/// MSGR-20.7-IOS AC2 through the PRODUCTION entry point, `NotificationServiceCore.didReceive`: the alert the
/// extension rewrites names the supplied `notification.wav` (resolved by iOS against the MAIN app bundle, where
/// App/Sounds/ puts it — nothing is bundled into the extension), while the two non-rewrite outcomes keep their
/// MSGR-4.21/4.24-IOS contracts: a failure hands back the ORIGINAL alert with the relay's own sound, and a drain with
/// nothing new hands back an empty content with no sound.
@MainActor
final class NotificationServiceSoundTests: XCTestCase {
    private let supplied = UNNotificationSound(named: UNNotificationSoundName("notification.wav"))

    func testARewrittenAlertNamesTheSuppliedNotificationSound() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        _ = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText("See you at eight")])

        let delivered = try await harness.deliverContent()

        XCTAssertEqual(delivered.body, "See you at eight", "this is the rewrite, not the original")
        XCTAssertEqual(delivered.sound, supplied, "the rewrite names notification.wav")
        XCTAssertNotEqual(delivered.sound, .default, "the relay's default sound is replaced on a rewrite")
    }

    func testARewriteWithPreviewsOffStillNamesTheSuppliedNotificationSound() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: false, appLock: false)
        _ = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText("Hidden words")])

        let delivered = try await harness.deliverContent()

        XCTAssertEqual(delivered.body, NotificationPayload.genericBody)
        XCTAssertEqual(delivered.title, "Mara", "this is the rewrite, titled by the conversation")
        XCTAssertEqual(delivered.sound, supplied)
    }

    /// MSGR-4.27-IOS: the app stored first but posted no banner; the store-backed rewrite plays the named sound too.
    func testARewriteOfAnAppStoredMessageNamesTheSuppliedNotificationSound() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        _ = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText("Stored by the app")])
        try fixture.serve([])
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: true, appLock: false)

        _ = try await app.handlePush(presentedRemotely: true)
        let delivered = try await harness.deliverContent()

        XCTAssertTrue(notifier.messageIDs.isEmpty)
        XCTAssertEqual(delivered.title, "Mara")
        XCTAssertEqual(delivered.body, "Stored by the app")
        XCTAssertEqual(delivered.sound, supplied, "the one notification still plays notification.wav")
    }

    /// A failure is not a rewrite: the original alert comes back untouched, with the relay's own sound.
    func testAFailedRunKeepsTheOriginalAlertsSound() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        _ = try harness.titleConversation("Mara")
        fixture.bob.server.on(VoIPPushFixture.getMessages, .transportFailure)

        let delivered = await harness.deliver()

        assertIsOriginalAlert(delivered)
        XCTAssertEqual(delivered?.sound, .default, "a failed run must not acquire the named sound")
    }

    /// Nothing new is not a rewrite either: the empty content stays soundless.
    func testANothingNewRunStaysSoundless() async throws {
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
    }
}
