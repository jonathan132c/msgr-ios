import Foundation
@testable import MsgrAppShell
import MsgrNotificationService
import MsgrStorage
import XCTest

/// MSGR-4.27-IOS: the notification lock is separate from message storage. A file error must not let a successful
/// drain ack its envelope after silently abandoning the only banner (silent pushes and legacy-token fallback).
@MainActor
final class NotificationAnnouncementFileFailureTests: XCTestCase {
    func testASilentWakeKeepsItsOnlyBannerWhenTheNotificationLockFileCannotOpen() async throws {
        for previews in [true, false] {
            try await assertSoleBannerAfterFileFailure(previews: previews, legacy: false)
        }
    }

    func testALegacyWakeKeepsItsOnlyBannerWhenTheNotificationLockFileCannotOpen() async throws {
        for previews in [true, false] {
            try await assertSoleBannerAfterFileFailure(previews: previews, legacy: true)
        }
    }

    private func assertSoleBannerAfterFileFailure(previews: Bool, legacy: Bool) async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: previews, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        let envelope = try await fixture.sealedText("The sole notification")
        try fixture.serve([envelope])
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: previews, appLock: false)
        if legacy {
            let route = "PUT /v1/accounts/push"
            fixture.bob.server.on(route, RouteResponse(status: 400), RouteResponse(status: 204, body: Data()))
            let registered = await app.uploadPushToken(Data([0x01]))
            XCTAssertTrue(registered)
            let request = try XCTUnwrap(fixture.bob.server.requests(route).last)
            XCTAssertEqual(
                request.httpBody.flatMap { String(data: $0, encoding: .utf8) },
                #"{"platform":"apns","token":"01"}"#,
                "the older relay registered a silent-only token"
            )
        }
        // A directory at the actual lock path makes open(O_RDWR) fail even with writable database files.
        let lock = fixture.messages.makeNotificationLock()
        try FileManager.default.createDirectory(at: lock.url, withIntermediateDirectories: false)
        let acquired = await lock.acquireForNotification()
        XCTAssertFalse(acquired, "the fixture must exercise a file error, not contention")
        XCTAssertFalse(lock.isHeld)

        let received = try await app.handlePush(presentedRemotely: false)

        XCTAssertTrue(received, "message storage still succeeded")
        let stored = try fixture.messages.snapshot(conversationID: conversation).messages
        let messageID = try XCTUnwrap(stored.last?.id)
        XCTAssertEqual(stored.compactMap(\.body), ["The sole notification"])
        XCTAssertEqual(notifier.messageIDs, [messageID], "the successful drain dropped its only notification")
        XCTAssertEqual(notifier.titles, ["Mara"])
        XCTAssertEqual(notifier.previews, [previews ? "The sole notification" : nil])
        XCTAssertEqual(notifier.silents, [false])
        XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: messageID))
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1)
    }
}
