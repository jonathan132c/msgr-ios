import Foundation
@testable import MsgrAppShell
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-20.5-IOS AC3: In-app sounds governs only the in-app cues. With it stored OFF and the app in the background, a
/// message still reaches `LocalMessageNotifier` as a SOUNDING banner, and that banner's `content.sound` is still the
/// named `notification.wav` (MSGR-20.7-IOS) — while no in-app cue plays. `LocalMessageNotifier` itself is
/// unchanged; the silent later-in-wake banner stays pinned by LocalMessageNotifierSoundTests.
@MainActor
final class InAppSoundsNotificationTests: XCTestCase {
    private static let mara = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

    /// The exact sound the ticket names, spelled out here rather than read from production code.
    private let supplied = UNNotificationSound(named: UNNotificationSoundName("notification.wav"))

    private var fixture: ShellFixture?

    override func tearDown() async throws {
        fixture?.remove()
        fixture = nil
    }

    /// The production `DeliveryModel.newText` in the background, behind the production gate over the stored (off)
    /// choice: one non-silent banner is posted for the message and the fake player hears nothing.
    func testWithInAppSoundsOffABackgroundMessageStillPostsASoundingBanner() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let setting = PrivacyPreferencesCache(database: fixture.launch)
        try setting.saveInAppSounds(false)
        let sounds = RecordingMessageSounds()
        let notifier = RecordingNotifier()
        var withAci = fixture.deliveryParts(profiles: nil)
        withAci.localAci = fixture.credential.aci
        let parts = withAci
        let delivery = DeliveryModel(
            client: fixture.server.client,
            makeParts: { _ in parts },
            notifier: notifier,
            sleep: { _ in },
            messagePreviews: { true },
            storedAppLock: { false },
            sounds: InAppSoundGate(inner: sounds, setting: setting),
            applicationIsActive: { false }
        )
        delivery.foreground()
        delivery.background()
        let messageID = try storeText(fixture)

        // `newText` awaits the notifier's post, so the banner is recorded once it returns; the cue decision has its
        // own completion signal.
        await delivery.newText(messageID: messageID)
        await delivery.incomingSoundSettled()

        XCTAssertFalse(
            try PreferencesStore(database: fixture.database).readInAppSounds(),
            "the setting was not stored off"
        )
        XCTAssertEqual(notifier.messageIDs, [messageID], "the background banner was not posted")
        XCTAssertEqual(notifier.silents, [false], "In-app sounds silenced the system notification's sound")
        XCTAssertEqual(sounds.incomingCount, 0, "a backgrounded app played the in-app cue")
    }

    /// The banner such a post builds still names `notification.wav`, with In-app sounds stored off.
    func testABannerBuiltWithInAppSoundsOffStillNamesNotificationWav() throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let setting = PrivacyPreferencesCache(database: fixture.launch)
        try setting.saveInAppSounds(false)
        XCTAssertFalse(try PreferencesStore(database: fixture.database).readInAppSounds())

        let content = LocalMessageNotifier.content(
            title: "Mara", preview: nil, messageID: UUID().uuidString.lowercased(), silent: false
        )

        XCTAssertEqual(content.sound, supplied, "the banner no longer plays notification.wav")
        XCTAssertNotEqual(content.sound, .default)
    }

    /// An incoming text from Mara stored the way a drain stores it; returns its message id.
    private func storeText(_ fixture: ShellFixture) throws -> String {
        let outcome = try MessageStore(database: fixture.database).apply(
            .text(timestamp: 1, body: "See you at 6", quote: nil, profileKey: nil),
            guid: UUID().uuidString,
            sourceAci: Self.mara,
            sourceDeviceId: 1,
            receivedAt: 1
        )
        guard case let .storedText(messageID, _) = outcome else { throw CancellationError() }
        return messageID
    }
}
