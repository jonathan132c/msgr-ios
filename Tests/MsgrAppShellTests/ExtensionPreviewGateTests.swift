import Foundation
@testable import MsgrAppShell
@testable import MsgrNotificationService
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-4.21-IOS AC2 through the production entry point: with "Show message text" off, with the App lock on (an
/// extension has no controller: an enabled lock requires authentication, as at a cold launch), or with settings that
/// cannot be read, the body is the generic "New message" and the text appears NOWHERE in the notification — while the
/// rewrite still routes the tap to the stored message.
@MainActor
final class ExtensionPreviewGateTests: XCTestCase {
    private let secret = "the private words"

    private func deliverWithSettings(
        previews: Bool,
        appLock: Bool,
        breakPreferences: Bool = false,
        appStoresFirst: Bool = false
    ) async throws -> (UNNotificationContent, VoIPPushFixture) {
        let fixture = try await VoIPPushFixture()
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: previews, appLock: appLock)
        _ = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText(secret)])
        if appStoresFirst {
            let notifier = RecordingNotifier()
            let app = harness.appDelivery(notifier: notifier, previews: previews, appLock: appLock)
            let stored = try await app.handlePush(presentedRemotely: true)
            XCTAssertTrue(stored)
            XCTAssertTrue(notifier.messageIDs.isEmpty, "the alert wake leaves presentation to the extension")
            try fixture.serve([])
        }
        if breakPreferences {
            try await fixture.bob.database.queue.write { db in try db.execute(sql: "DROP TABLE preferences") }
        }
        let delivered = try await harness.deliverContent()
        return (delivered, fixture)
    }

    private func assertGenericAndRouted(
        _ content: UNNotificationContent,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(content.body, NotificationPayload.genericBody, file: file, line: line)
        XCTAssertEqual(content.title, "Mara", file: file, line: line)
        XCTAssertFalse(
            visibleStrings(of: content).contains { $0.contains(secret) },
            "the message text must appear nowhere in the notification",
            file: file, line: line
        )
        XCTAssertNotNil(
            content.userInfo[NotificationPayload.localMessageIDKey] as? String,
            "the rewrite routes the tap whether or not the text is shown", file: file, line: line
        )
        XCTAssertEqual(content.userInfo.count, 1, "only the local tap route is carried", file: file, line: line)
    }

    func testShowMessageTextOffKeepsTheGenericBody() async throws {
        let (delivered, fixture) = try await deliverWithSettings(previews: false, appLock: false)
        defer { fixture.bob.remove() }

        assertGenericAndRouted(delivered)
    }

    func testAnEnabledAppLockKeepsTheGenericBodyEvenWithPreviewsOn() async throws {
        let (delivered, fixture) = try await deliverWithSettings(previews: true, appLock: true)
        defer { fixture.bob.remove() }

        assertGenericAndRouted(delivered)
    }

    /// Fail closed: settings that cannot be read are "off" and "locked".
    func testUnreadableSettingsKeepTheGenericBody() async throws {
        let (delivered, fixture) = try await deliverWithSettings(previews: true, appLock: false, breakPreferences: true)
        defer { fixture.bob.remove() }

        assertGenericAndRouted(delivered)
    }

    /// MSGR-4.27-IOS: the app-won, store-backed rewrite uses the same fail-closed gate as a newly decrypted message.
    func testAnAppStoredMessageWithUnreadableSettingsKeepsTheGenericBody() async throws {
        let (delivered, fixture) = try await deliverWithSettings(
            previews: true, appLock: false, breakPreferences: true, appStoresFirst: true
        )
        defer { fixture.bob.remove() }

        assertGenericAndRouted(delivered)
    }

    func testAnAppStoredMessageWithPreviewsOffKeepsTheGenericBody() async throws {
        let (delivered, fixture) = try await deliverWithSettings(
            previews: false, appLock: false, appStoresFirst: true
        )
        defer { fixture.bob.remove() }

        assertGenericAndRouted(delivered)
    }

    func testAnAppStoredMessageWithTheAppLockOnKeepsTheGenericBody() async throws {
        let (delivered, fixture) = try await deliverWithSettings(
            previews: true, appLock: true, appStoresFirst: true
        )
        defer { fixture.bob.remove() }

        assertGenericAndRouted(delivered)
    }

    /// MSGR-4.27-IOS: selection happens before notification ownership is acquired. Text allowed at selection must
    /// not survive a privacy change while another process holds that ownership.
    func testTurningPreviewsOffDuringTheAppStoredRewritesLockWaitHidesText() async throws {
        try await assertPrivacyChangeDuringOwnershipWait(previews: false, appLock: false)
    }

    func testEnablingAppLockDuringTheAppStoredRewritesLockWaitHidesText() async throws {
        try await assertPrivacyChangeDuringOwnershipWait(previews: true, appLock: true)
    }

    func testUnreadableSettingsAfterTheAppStoredRewritesLockWaitHideText() async throws {
        try await assertPrivacyChangeDuringOwnershipWait(previews: true, appLock: false, breakPreferences: true)
    }

    private func assertPrivacyChangeDuringOwnershipWait(
        previews: Bool,
        appLock: Bool,
        breakPreferences: Bool = false
    ) async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText(secret)])
        try fixture.serve([])
        let notifier = RecordingNotifier()
        let app = harness.appDelivery(notifier: notifier, previews: true, appLock: false)
        _ = try await app.handlePush(presentedRemotely: true)
        let messageID = try XCTUnwrap(fixture.messages.snapshot(conversationID: conversation).messages.last?.id)
        let owner = fixture.messages.makeNotificationLock()
        defer { owner.release() }
        let acquired = await owner.acquire(timeout: .zero)
        XCTAssertTrue(acquired)
        let selected = expectation(description: "the extension selected the app-stored message before ownership")
        let handed = expectation(description: "the extension delivered after ownership and privacy changed")
        var environment = harness.environment
        environment.announcementSelected = { id in
            XCTAssertEqual(id, messageID)
            selected.fulfill()
        }
        let core = NotificationServiceCore(environment: environment)
        let contents = DeliveredContent()
        core.didReceive(NotificationServiceHarness.request(userInfo: NotificationServiceHarness.relayPayload)) {
            contents.set($0)
            handed.fulfill()
        }
        await fulfillment(of: [selected], timeout: 5)

        do {
            if breakPreferences {
                try await fixture.bob.database.queue.write { db in try db.execute(sql: "DROP TABLE preferences") }
            } else {
                try harness.storeSettings(previews: previews, appLock: appLock)
            }
        } catch {
            owner.release()
            await fulfillment(of: [handed], timeout: 5)
            throw error
        }
        owner.release()
        await fulfillment(of: [handed], timeout: 5)
        let content = try XCTUnwrap(contents.contents.first)

        XCTAssertEqual(contents.contents.count, 1)
        XCTAssertTrue(notifier.messageIDs.isEmpty)
        assertGenericAndRouted(content)
        XCTAssertEqual(content.userInfo[NotificationPayload.localMessageIDKey] as? String, messageID)
        XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: messageID))
    }

    /// With the text hidden (App lock on), the newest stored message names the notification and its tap route — never
    /// an older message picked only because it has text the notification will not show.
    func testWithTheTextHiddenTheNewestMessageDecidesTitleAndRoute() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: true)
        let mara = try harness.titleConversation("Mara")
        let conversations = ConversationStore(database: fixture.bob.database)
        let jonas = try conversations.openOrCreateDirectConversation(aci: "5d6c7b8a-9e0f-4a1b-8c2d-3e4f5a6b7c8d")
        try await fixture.bob.database.queue.write { db in
            try db.execute(sql: "UPDATE conversations SET title = ? WHERE id = ?", arguments: ["Jonas", jonas])
        }
        let olderText = UUID().uuidString.lowercased()
        let newestWithoutText = UUID().uuidString.lowercased()
        try conversations.insertMessage(NewMessage(
            id: olderText, conversationID: mara, timestamp: 1000, body: secret, direction: .incoming
        ))
        try conversations.insertMessage(NewMessage(
            id: newestWithoutText, conversationID: jonas, timestamp: 2000, body: nil, direction: .incoming
        ))

        let rewrite = try XCTUnwrap(ExtensionDelivery.rewrite(
            for: [olderText, newestWithoutText],
            messages: fixture.messages,
            preferences: PreferencesStore(database: fixture.bob.database)
        ))

        XCTAssertEqual(rewrite.messageID, newestWithoutText)
        XCTAssertEqual(rewrite.title, "Jonas")
        XCTAssertNil(rewrite.preview)
    }

    /// The shared gate itself: every input must be known-good for text to show.
    func testTheGateOpensOnlyWhenEveryInputIsKnownGood() {
        XCTAssertTrue(NotificationPreviewGate.allows(previewsOn: true, text: "t", requiresAuthentication: false))
        XCTAssertFalse(NotificationPreviewGate.allows(previewsOn: false, text: "t", requiresAuthentication: false))
        XCTAssertFalse(NotificationPreviewGate.allows(previewsOn: nil, text: "t", requiresAuthentication: false))
        XCTAssertFalse(NotificationPreviewGate.allows(previewsOn: true, text: nil, requiresAuthentication: false))
        XCTAssertFalse(NotificationPreviewGate.allows(previewsOn: true, text: "t", requiresAuthentication: true))
        XCTAssertFalse(NotificationPreviewGate.allows(previewsOn: true, text: "t", requiresAuthentication: nil))
    }
}
