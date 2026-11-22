import Foundation
@testable import MsgrAppShell
import MsgrNotificationService
import MsgrStorage
import UserNotifications
import XCTest

/// Notification Center rejects the first request; subsequent requests use the ordinary recording notifier.
private final class RejectingFirstBannerNotifier: NewMessageNotifying, @unchecked Sendable {
    private let lock = NSLock()
    private var attempts: [String] = []
    let accepted = RecordingNotifier()

    var attemptedMessageIDs: [String] {
        lock.withLock { attempts }
    }

    func notify(title: String, preview: String?, messageID: String, silent: Bool) async -> Bool {
        let reject = lock.withLock {
            attempts.append(messageID)
            return attempts.count == 1
        }
        guard !reject else { return false }
        return await accepted.notify(title: title, preview: preview, messageID: messageID, silent: silent)
    }

    func withdraw(messageID: String) {
        accepted.withdraw(messageID: messageID)
    }
}

/// MSGR-4.27-IOS: an unsuccessful app post is not a notification. The shared mark and wake coalescing must allow
/// another announcement instead of silencing the message after Notification Center refused its sole banner.
@MainActor
final class NotificationPostingFailureTests: XCTestCase {
    func testARejectedAppBannerRemainsEligibleForTheExtensionsToggleHonoringRewrite() async throws {
        for previews in [true, false] {
            let fixture = try await VoIPPushFixture()
            defer { fixture.bob.remove() }
            let harness = try NotificationServiceHarness(fixture: fixture)
            try harness.storeSettings(previews: previews, appLock: false)
            let conversation = try harness.titleConversation("Mara")
            let envelope = try await fixture.sealedText("Not yet announced")
            try fixture.serve([envelope])
            try fixture.serve([])
            let notifier = RejectingFirstBannerNotifier()
            let app = harness.appDelivery(notifier: notifier, previews: previews, appLock: false)

            let received = try await app.handlePush()
            let messageID = try XCTUnwrap(fixture.messages.snapshot(conversationID: conversation).messages.last?.id)

            XCTAssertTrue(received)
            XCTAssertEqual(notifier.attemptedMessageIDs, [messageID])
            XCTAssertTrue(notifier.accepted.messageIDs.isEmpty)
            XCTAssertFalse(try fixture.messages.wasExtensionNotified(messageID: messageID), "no banner was accepted")
            XCTAssertEqual(try fixture.messages.newestUnannouncedIncomingMessageID(processedSince: 0), messageID)

            let content = try await harness.deliverContent(NotificationServiceHarness.request(
                userInfo: NotificationServiceHarness.relayPayload
            ))

            XCTAssertEqual(content.title, "Mara")
            XCTAssertEqual(content.body, previews ? "Not yet announced" : NotificationPayload.genericBody)
            XCTAssertEqual(content.userInfo[NotificationPayload.localMessageIDKey] as? String, messageID)
            XCTAssertEqual(content.userInfo.count, 1)
            XCTAssertNotNil(content.sound, "the rejected app request never sounded")
            XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: messageID))
            XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1)
        }
    }

    func testARejectedPostDoesNotConsumeTheConversationsOnlyBannerInASilentWake() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        let first = try await fixture.sealedText("Rejected request")
        let second = try await fixture.sealedText("Accepted request")
        try fixture.serve([first, second])
        let notifier = RejectingFirstBannerNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: true, appLock: false)

        let received = try await app.handlePush()
        let stored = try fixture.messages.snapshot(conversationID: conversation).messages
        let firstID = try XCTUnwrap(stored.first { $0.body == "Rejected request" }?.id)
        let secondID = try XCTUnwrap(stored.first { $0.body == "Accepted request" }?.id)

        XCTAssertTrue(received)
        XCTAssertEqual(notifier.attemptedMessageIDs, [firstID, secondID])
        XCTAssertEqual(notifier.accepted.messageIDs, [secondID], "the failed post consumed the wake's banner slot")
        XCTAssertEqual(notifier.accepted.previews, ["Accepted request"])
        XCTAssertEqual(notifier.accepted.silents, [false])
        XCTAssertFalse(try fixture.messages.wasExtensionNotified(messageID: firstID))
        XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: secondID))
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(first.guid)").count, 1)
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(second.guid)").count, 1)
    }
}
