import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrNotificationService
import MsgrProtocol
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-4.21-IOS AC1 with a call (or own-device sync) envelope OLDER than the text at the head of the mailbox: the
/// extension skips it — unprocessed, unacked, left for the app — and still stores, acks and announces the text, so a
/// deferred envelope never turns every later push into the generic alert.
@MainActor
final class ExtensionDeferredEnvelopeTests: XCTestCase {
    func testAnOlderCallEnvelopeIsSkippedAndTheTextBehindItIsShown() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        let offer = try await fixture.sealedOffer(age: 5)
        let text = try await fixture.sealedText("Behind the call")
        XCTAssertLessThan(offer.envelope.timestamp, text.timestamp, "the call envelope is the oldest")
        try fixture.serve([offer.envelope, text])

        let delivered = try await harness.deliverContent()

        XCTAssertEqual(delivered.body, "Behind the call")
        XCTAssertEqual(delivered.title, "Mara")
        let storedID = try XCTUnwrap(fixture.messages.snapshot(conversationID: conversation).messages.last?.id)
        XCTAssertEqual(delivered.userInfo[NotificationPayload.localMessageIDKey] as? String, storedID)
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(text.guid)").count, 1, "the text is acked")
        XCTAssertTrue(
            fixture.bob.server.requests("DELETE /v1/messages/\(offer.envelope.guid)").isEmpty,
            "the call is left, unacked, for the app"
        )
        XCTAssertFalse(try fixture.messages.isProcessed(guid: offer.envelope.guid))
    }
}
