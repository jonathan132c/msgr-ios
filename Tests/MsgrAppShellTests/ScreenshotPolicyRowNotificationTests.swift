import Foundation
@testable import MsgrAppShell
@testable import MsgrNotificationService
@testable import MsgrStorage
import XCTest

/// MSGR-33.17-IOS AC4 through the Notification Service Extension's production entry point: a received
/// `screenshotPolicy` that CHANGES the stored requirement stores exactly one system row ("Mara requires screenshot
/// blocking") and still completes SILENTLY — the row is untyped, so no notification lookup selects it, and the policy's
/// outcome stays announce-free. A decrypt-success path: a failed decrypt would be an Undecryptable row and the original
/// alert, which is a different outcome.
@MainActor
final class ScreenshotPolicyRowNotificationTests: XCTestCase {
    override func tearDown() {
        MsgrDatabase.resume()
    }

    func testAChangingPolicyStoresItsRowAndShowsNoNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        let policy = try await fixture.sealedDocument(
            .screenshotPolicy(blockScreenshotters: true, timestamp: fixture.clock.milliseconds)
        )
        try fixture.serve([policy])

        let delivered = await harness.deliver()

        assertIsSilent(delivered)
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(policy.guid)").count, 1, "not acked")
        XCTAssertNil(
            try fixture.messages.newestUnannouncedIncomingMessageID(processedSince: 0),
            "the policy row was offered to a notification"
        )
        let rows = try fixture.messages.snapshot(conversationID: conversation).messages
        XCTAssertEqual(rows.map(\.body), ["Mara requires screenshot blocking"])
        XCTAssertEqual(rows.first?.kind, .system)
        XCTAssertNil(rows.first?.systemType, "a typed row would be announceable")
    }
}
