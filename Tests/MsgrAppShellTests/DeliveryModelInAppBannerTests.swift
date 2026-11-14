import Foundation
@testable import MsgrAppShell
import MsgrSecurity
import MsgrStorage
import XCTest

@MainActor
final class DeliveryModelInAppBannerTests: XCTestCase {
    private var fixture: ShellFixture?
    private let peer = "00000000-0000-4000-8000-000000000002"

    override func tearDown() async throws {
        fixture?.remove()
        fixture = nil
    }

    private func stored(_ fixture: ShellFixture, text: String = "Coffee?") throws -> String {
        let outcome = try MessageStore(database: fixture.database).apply(
            .text(timestamp: 1, body: text, quote: nil, profileKey: nil),
            guid: UUID().uuidString, sourceAci: peer, sourceDeviceId: 1, receivedAt: 1
        )
        guard case let .storedText(id, _) = outcome else { throw CancellationError() }
        return id
    }

    private func delivery(
        _ fixture: ShellFixture, notifier: RecordingNotifier?, previews: @escaping @Sendable () -> Bool? = { true }
    ) -> DeliveryModel {
        let parts = fixture.deliveryParts(profiles: nil)
        return DeliveryModel(
            client: fixture.server.client, makeParts: { _ in parts }, notifier: notifier,
            messagePreviews: previews, storedAppLock: { false }
        )
        // Retained by the test while delivery itself follows production's weak reference.
    }

    private func unlocked(_ model: DeliveryModel, lock: AppLockController) {
        model.appLock = lock
        model.foreground()
        var context = model.inAppBanner.context
        context.tabsVisible = true
        model.inAppBanner.updateContext(context)
    }

    func testForegroundUsesBannerWithoutAnyLocalNotifier() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let lock = AppLockController(enabled: false, authenticator: BannerAuthenticator())
        let model = delivery(fixture, notifier: nil)
        unlocked(model, lock: lock)
        let id = try stored(fixture)
        await model.newText(messageID: id)
        await model.inAppBanner.settled()
        XCTAssertEqual(model.inAppBanner.current?.messageID, id)
        XCTAssertEqual(model.inAppBanner.current?.body, "Coffee?")
    }

    func testForegroundNeverRequestsLocalNotificationAndInactivePathStillDoes() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let lock = AppLockController(enabled: false, authenticator: BannerAuthenticator())
        let sink = RecordingNotifier()
        let model = delivery(fixture, notifier: sink)
        unlocked(model, lock: lock)
        try await model.newText(messageID: stored(fixture))
        await model.inAppBanner.settled()
        XCTAssertNotNil(model.inAppBanner.current)
        XCTAssertTrue(sink.messageIDs.isEmpty)
        model.background()
        XCTAssertNil(model.inAppBanner.current)
        let inactive = try stored(fixture, text: "Background")
        await model.newText(messageID: inactive)
        XCTAssertEqual(sink.messageIDs, [inactive])
        XCTAssertEqual(sink.previews, ["Background"])
    }

    func testLockedForegroundAndExtensionNotifiedMessagesAreSuppressed() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let lock = AppLockController(enabled: true, authenticator: BannerAuthenticator())
        let sink = RecordingNotifier()
        let model = delivery(fixture, notifier: sink)
        unlocked(model, lock: lock)
        try await model.newText(messageID: stored(fixture))
        await model.inAppBanner.settled()
        XCTAssertNil(model.inAppBanner.current)
        XCTAssertTrue(sink.messageIDs.isEmpty)
        await lock.unlock()
        let id = try stored(fixture)
        try MessageStore(database: fixture.database).markExtensionNotified(messageIDs: [id])
        await model.newText(messageID: id)
        await model.inAppBanner.settled()
        XCTAssertNil(model.inAppBanner.current)
    }

    func testMissingMetadataAndUnreadablePreferenceFailClosed() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let lock = AppLockController(enabled: false, authenticator: BannerAuthenticator())
        let model = delivery(fixture, notifier: nil, previews: { nil })
        unlocked(model, lock: lock)
        await model.newText(messageID: "missing")
        await model.inAppBanner.settled()
        XCTAssertNil(model.inAppBanner.current)
        try await model.newText(messageID: stored(fixture, text: "secret"))
        await model.inAppBanner.settled()
        XCTAssertEqual(model.inAppBanner.current?.body, "New message")
        XCTAssertFalse(model.inAppBanner.current?.announcement.contains("secret") ?? true)
    }

    func testCommittedAttachmentDoesNotWaitForObjectDownloadOrExposeItsCaption() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let lock = AppLockController(enabled: false, authenticator: BannerAuthenticator())
        let model = delivery(fixture, notifier: nil)
        unlocked(model, lock: lock)
        let messages = MessageStore(database: fixture.database)
        let outcome = try messages.apply(
            .attachment(timestamp: 1, body: "secret caption", attachments: [NewAttachment(
                remoteID: UUID().uuidString, contentType: "image/jpeg", size: 12, digest: Data(count: 32),
                transportKey: Data(count: 32), transportNonce: Data(count: 12), state: .pending
            )], expireTimerSeconds: nil),
            guid: UUID().uuidString, sourceAci: peer, sourceDeviceId: 1, receivedAt: 1
        )
        guard case let .storedAttachment(id, _) = outcome else { return XCTFail("attachment was not committed") }
        await model.newText(messageID: id)
        await model.inAppBanner.settled()
        XCTAssertEqual(model.inAppBanner.current?.body, "New message")
        XCTAssertEqual(try messages.attachments(messageID: id).first?.state, .pending)
        try messages.markFailed(messageID: id, position: 0)
        model.inAppBanner.dismiss()
        let candidate = try messages.inAppBannerMessage(
            messageID: id, localAci: fixture.credential.aci, previewsOn: true
        )
        XCTAssertNil(candidate?.preview, "a failed object must not cause its caption to become a text preview")
    }

    func testPreferenceChangedDuringLookupDoesNotExposeStaleText() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let cache = PrivacyPreferencesCache(database: fixture.launch)
        let captured = expectation(description: "preview setting captured before metadata read")
        let release = DispatchSemaphore(value: 0)
        let gate = BannerPreferenceGate()
        let lock = AppLockController(enabled: false, authenticator: BannerAuthenticator())
        let model = delivery(fixture, notifier: nil, previews: {
            let on = cache.storedMessagePreviews()
            if gate.claimFirst() {
                captured.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
            }
            return on
        })
        unlocked(model, lock: lock)
        let id = try stored(fixture, text: "secret")
        // The coordinator awaits newText before it acks: it must return while the banner lookup is still blocked.
        await model.newText(messageID: id)
        await fulfillment(of: [captured], timeout: 2)
        try cache.saveMessagePreviews(false)
        release.signal()
        await model.inAppBanner.settled()
        XCTAssertEqual(model.inAppBanner.current?.body, "New message")
    }

    func testPermittedAndHiddenDeliveriesDoNotLogMessageContent() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let secret = "banner-log-fixture-\(UUID().uuidString)"
        let lock = AppLockController(enabled: false, authenticator: BannerAuthenticator())
        let capture = try ProcessLogCapture()
        for previews in [true, false] {
            let model = delivery(fixture, notifier: nil, previews: { previews })
            unlocked(model, lock: lock)
            let id = try stored(fixture, text: secret)
            await model.newText(messageID: id)
            await model.inAppBanner.settled()
            XCTAssertEqual(model.inAppBanner.current?.body, previews ? secret : "New message")
            model.background()
        }
        let logs = try await capture.finish()
        XCTAssertFalse(logs.all.contains(secret), "a process log exposed the fixture message content")
    }
}

private struct BannerAuthenticator: DeviceOwnerAuthenticating {
    func canAuthenticate() -> Bool {
        true
    }

    func authenticate(reason _: String) async -> Bool {
        true
    }
}

private final class BannerPreferenceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var first = true
    func claimFirst() -> Bool {
        lock.withLock {
            defer { first = false }
            return first
        }
    }
}
