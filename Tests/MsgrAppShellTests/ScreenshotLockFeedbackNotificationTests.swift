import Foundation
@testable import MsgrAppShell
@testable import MsgrNotificationService
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.16-IOS AC2 through the Notification Service Extension's production entry point: a received
/// `screenshotLock` — locked, then unlocked — stores no row and completes SILENTLY (an empty content, each envelope
/// acked once), so the relay's original alert never reaches the person and no lookup announces anything. A
/// decrypt-success path: a failed decrypt would be an Undecryptable row and the original alert, a different outcome.
@MainActor
final class ScreenshotLockFeedbackNotificationTests: XCTestCase {
    override func tearDown() {
        MsgrDatabase.resume()
    }

    func testALockIsAppliedToTheChatAndStillSilent() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        let before = try fixture.messages.snapshot(conversationID: conversation).messages.count
        let report = try await fixture.sealedDocument(
            .screenshotLock(locked: true, timestamp: fixture.clock.milliseconds)
        )
        try fixture.serve([report])

        let delivered = await harness.deliver()

        assertIsSilent(delivered)
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(report.guid)").count, 1, "not acked once")
        XCTAssertNil(
            try fixture.messages.newestUnannouncedIncomingMessageID(processedSince: 0),
            "the report was offered to a notification"
        )
        let snapshot = try fixture.messages.snapshot(conversationID: conversation)
        XCTAssertTrue(snapshot.peerReportsScreenshotLock, "the extension did not apply the report")
        XCTAssertEqual(snapshot.messages.count, before, "a lock report became a row")
    }

    func testTheWithdrawalAfterALockIsSilentToo() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        let before = try fixture.messages.snapshot(conversationID: conversation).messages.count
        let now = fixture.clock.milliseconds
        let locked = try await fixture.sealedDocument(.screenshotLock(locked: true, timestamp: now))
        let unlocked = try await fixture.sealedDocument(.screenshotLock(locked: false, timestamp: now + 1))
        try fixture.serve([locked, unlocked])

        let delivered = await harness.deliver()

        assertIsSilent(delivered)
        for envelope in [locked, unlocked] {
            XCTAssertEqual(
                fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1, "not acked once"
            )
        }
        XCTAssertNil(try fixture.messages.newestUnannouncedIncomingMessageID(processedSince: 0))
        let snapshot = try fixture.messages.snapshot(conversationID: conversation)
        XCTAssertFalse(snapshot.peerReportsScreenshotLock, "the newer withdrawal left the chat flagged")
        XCTAssertEqual(snapshot.messages.count, before, "a lock report became a row")
    }

    /// The classification the extension's silence rests on: an applied lock report owes no notification.
    func testALockReportIsAnnounceFree() {
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(.applied(.screenshotLockApplied)))
    }
}
