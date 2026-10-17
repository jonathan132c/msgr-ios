import Foundation
@testable import MsgrAppShell
import MsgrSecurity
import MsgrStorage
import XCTest

/// Always lets the owner in.
private struct AcceptingAuthenticator: DeviceOwnerAuthenticating {
    func canAuthenticate() -> Bool {
        true
    }

    func authenticate(reason _: String) async -> Bool {
        true
    }
}

/// A monotonic instant the test moves by hand.
@MainActor
private final class HandClock {
    var now: ContinuousClock.Instant = ContinuousClock.now

    func advance(_ seconds: TimeInterval) {
        now = now.advanced(by: .seconds(seconds))
    }
}

/// MSGR-4.10-IOS: preview selection on the PRODUCTION notification path — `DeliveryModel.newText`, the coordinator's
/// `onNewText` — over a real encrypted temp database, with the gate's inputs read through the real
/// `PrivacyPreferencesCache` exactly as `AppEnvironment.makeDelivery` wires them. The body is the decrypted text only
/// while "Show message text" is on and the app lock does not require authentication; otherwise (and for a message
/// without displayable text, or an unreadable store) it is the generic body, and the text appears nowhere.
@MainActor
final class DeliveryModelPreviewTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let text = "See you at 6"

    private var fixture: ShellFixture?

    override func tearDown() async throws {
        fixture?.remove()
        fixture = nil
    }

    /// An incoming text stored the way a drain stores it; returns its message id.
    private func storeText(_ fixture: ShellFixture, body: String) throws -> String {
        let outcome = try MessageStore(database: fixture.database).apply(
            .text(timestamp: 1, body: body, quote: nil, profileKey: nil),
            guid: UUID().uuidString,
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 1
        )
        guard case let .storedText(messageID, _) = outcome else { throw CancellationError() }
        return messageID
    }

    /// A backgrounded delivery model whose preview gate reads `cache` like the live one.
    private func makeDelivery(
        _ fixture: ShellFixture,
        cache: PrivacyPreferencesCache,
        notifier: RecordingNotifier,
        appLock: AppLockController? = nil
    ) -> DeliveryModel {
        let parts = fixture.deliveryParts(profiles: nil)
        let delivery = DeliveryModel(
            client: fixture.server.client,
            makeParts: { _ in parts },
            notifier: notifier,
            sleep: { _ in },
            messagePreviews: { cache.storedMessagePreviews() },
            storedAppLock: { cache.stored()?.appLock }
        )
        delivery.appLock = appLock
        delivery.foreground()
        delivery.background()
        return delivery
    }

    private func setUpFixture() throws -> (ShellFixture, PrivacyPreferencesCache) {
        let fixture = try ShellFixture()
        self.fixture = fixture
        return (fixture, PrivacyPreferencesCache(database: fixture.launch))
    }

    func testWithPreviewsOnTheBodyIsTheDecryptedText() async throws {
        let (fixture, cache) = try setUpFixture()
        let messageID = try storeText(fixture, body: "  \(Self.text)\n")
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, cache: cache, notifier: notifier)

        await delivery.newText(messageID: messageID)

        XCTAssertEqual(notifier.previews, [Self.text], "a fresh store's default is ON; the text is trimmed")
        XCTAssertEqual(notifier.titles, ["Unknown"], "the title is the same lookup as before")
        XCTAssertEqual(notifier.messageIDs, [messageID], "the tap still routes to the stored message")
    }

    func testWithPreviewsOffTheBodyIsGenericAndTheTextIsNowhere() async throws {
        let (fixture, cache) = try setUpFixture()
        try cache.saveMessagePreviews(false)
        let messageID = try storeText(fixture, body: Self.text)
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, cache: cache, notifier: notifier)

        await delivery.newText(messageID: messageID)

        XCTAssertEqual(notifier.previews, [nil])
        XCTAssertEqual(notifier.messageIDs, [messageID])
        XCTAssertFalse(notifier.titles.contains { $0.contains("See you") }, "the text reached the title")
    }

    func testDisablingPreviewsDuringAnInflightLookupHidesTheStaleText() async throws {
        let (fixture, cache) = try setUpFixture()
        let messageID = try storeText(fixture, body: Self.text)
        let notifier = RecordingNotifier()
        let entered = expectation(description: "the preview setting was captured")
        let release = DispatchSemaphore(value: 0)
        let parts = fixture.deliveryParts(profiles: nil)
        let delivery = DeliveryModel(
            client: fixture.server.client,
            makeParts: { _ in parts },
            notifier: notifier,
            sleep: { _ in },
            messagePreviews: {
                let isOn = cache.storedMessagePreviews()
                entered.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
                return isOn
            },
            storedAppLock: { cache.stored()?.appLock }
        )
        delivery.foreground()
        delivery.background()
        let pending = Task { await delivery.newText(messageID: messageID) }
        await fulfillment(of: [entered], timeout: 2)
        delivery.foreground()
        try cache.saveMessagePreviews(false)
        delivery.background()
        release.signal()
        await pending.value
        XCTAssertEqual(notifier.previews, [nil], "the old ON snapshot leaked after the user saved OFF")
        XCTAssertEqual(notifier.messageIDs, [messageID])
    }

    func testWhileTheAppLockIsLockedThePreviewIsHiddenEvenWhenOn() async throws {
        let (fixture, cache) = try setUpFixture()
        let messageID = try storeText(fixture, body: Self.text)
        let notifier = RecordingNotifier()
        let lock = AppLockController(enabled: true, authenticator: AcceptingAuthenticator())
        let delivery = makeDelivery(fixture, cache: cache, notifier: notifier, appLock: lock)

        await delivery.newText(messageID: messageID)
        XCTAssertEqual(notifier.previews, [nil], "a locked app showed the text")
        XCTAssertEqual(notifier.messageIDs, [messageID])
    }

    func testALongBackgroundStayHidesThePreviewBeforeTheLockScreenIsUp() async throws {
        let (fixture, cache) = try setUpFixture()
        let first = try storeText(fixture, body: Self.text)
        let notifier = RecordingNotifier()
        let clock = HandClock()
        let lock = AppLockController(enabled: true, authenticator: AcceptingAuthenticator(), now: { clock.now })
        await lock.unlock()
        lock.didEnterBackground()
        let delivery = makeDelivery(fixture, cache: cache, notifier: notifier, appLock: lock)

        clock.advance(5)
        await delivery.newText(messageID: first)
        XCTAssertEqual(notifier.previews, [Self.text], "inside the grace the app opens without authentication")

        clock.advance(AppLockController.grace)
        let second = try storeText(fixture, body: "Running late")
        await delivery.newText(messageID: second)
        XCTAssertEqual(notifier.previews, [Self.text, nil], "past the grace opening needs authentication")
    }

    func testABackgroundLaunchWithoutAControllerObeysTheStoredAppLock() async throws {
        let (fixture, cache) = try setUpFixture()
        var preferences = try cache.load()
        preferences.appLock = true
        try cache.save(preferences)
        let messageID = try storeText(fixture, body: Self.text)
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, cache: cache, notifier: notifier)

        await delivery.newText(messageID: messageID)

        XCTAssertEqual(notifier.previews, [nil], "a cold launch with App lock on starts locked")
    }

    func testAnUnreadableStoreFailsClosed() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let messageID = try storeText(fixture, body: Self.text)
        let unreadable = PrivacyPreferencesCache(
            database: LaunchDatabase { () throws(MsgrStorageError) -> MsgrDatabase in
                throw MsgrStorageError.keychainUnavailable
            }
        )
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, cache: unreadable, notifier: notifier)

        await delivery.newText(messageID: messageID)

        XCTAssertEqual(notifier.previews, [nil], "an unreadable setting must hide the text, never default it on")
        XCTAssertEqual(notifier.messageIDs, [messageID])
    }

    func testAMessageWithoutDisplayableTextGetsTheGenericBody() async throws {
        let (fixture, cache) = try setUpFixture()
        let messageID = try storeText(fixture, body: " \n ")
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, cache: cache, notifier: notifier)

        await delivery.newText(messageID: messageID)

        XCTAssertEqual(notifier.previews, [nil], "a blank text must not become an empty body")
    }

    func testAModelBuiltWithoutTheGateInputsNeverShowsAPreview() async throws {
        let (fixture, _) = try setUpFixture()
        let messageID = try storeText(fixture, body: Self.text)
        let notifier = RecordingNotifier()
        let parts = fixture.deliveryParts(profiles: nil)
        let delivery = DeliveryModel(
            client: fixture.server.client,
            makeParts: { _ in parts },
            notifier: notifier
        )
        delivery.foreground()
        delivery.background()

        await delivery.newText(messageID: messageID)

        XCTAssertEqual(notifier.previews, [nil])
    }
}
