import Foundation
@testable import MsgrAppShell
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// Lets the owner in (the app lock, once unlocked, requires no authentication).
private struct OwnerAuthenticator: DeviceOwnerAuthenticating {
    func canAuthenticate() -> Bool {
        true
    }

    func authenticate(reason _: String) async -> Bool {
        true
    }
}

/// The stored App lock flag's reader, counting its calls from whichever task makes them.
private final class StoredLockReads: @unchecked Sendable {
    private let lock = NSLock()
    private let value: Bool?
    private var calls = 0

    init(value: Bool?) {
        self.value = value
    }

    var count: Int {
        lock.withLock { calls }
    }

    var read: @Sendable () -> Bool? {
        { [self] in
            lock.withLock { calls += 1 }
            return value
        }
    }
}

/// MSGR-11.147-IOS: the in-app incoming cue reads nothing it does not need. The lock state the main actor already
/// knows is decided there: a live controller requiring authentication drops the message before any task is chained
/// or any read runs, and the stored App lock flag is read only when no controller is attached. Driven on the
/// production signal handler `DeliveryModel.newText` over a real encrypted temp database. The first two tests are
/// red against the pre-fix code (which always chained the decision and always read the stored flag); the third
/// pins the skip from over-reaching.
@MainActor
final class DeliveryModelSoundLockReadTests: XCTestCase {
    private static let mara = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

    private var fixture: ShellFixture?

    override func tearDown() async throws {
        fixture?.remove()
        fixture = nil
    }

    /// An attached controller that requires authentication is checked on the main actor BEFORE the read: `newText`
    /// chains no decision task and neither the sound context nor the stored App lock flag is read.
    func testALockedControllerStartsNoReadAtAll() async throws {
        let (fixture, messageID) = try storedMessage()
        let sounds = RecordingMessageSounds()
        let reads = StoredLockReads(value: false)
        let lock = AppLockController(enabled: true, authenticator: OwnerAuthenticator())
        let delivery = makeDelivery(fixture, sounds: sounds, appLock: lock, storedAppLock: reads.read)

        await delivery.newText(messageID: messageID)
        await delivery.incomingSoundSettled()

        XCTAssertTrue(lock.requiresAuthentication)
        XCTAssertEqual(sounds.incomingCount, 0, "a locked app played the cue")
        XCTAssertEqual(reads.count, 0, "a locked controller still read the stored App lock flag")
        XCTAssertNil(delivery.soundCue.pending, "a locked controller still chained a cue decision task")
    }

    /// An attached, unlocked controller decides the lock: the cue plays and the stored flag — which the controller's
    /// answer would discard anyway — is never read.
    func testAnAttachedUnlockedControllerSkipsTheStoredLockRead() async throws {
        let (fixture, messageID) = try storedMessage()
        let sounds = RecordingMessageSounds()
        let reads = StoredLockReads(value: false)
        let lock = AppLockController(enabled: false, authenticator: OwnerAuthenticator())
        let delivery = makeDelivery(fixture, sounds: sounds, appLock: lock, storedAppLock: reads.read)
        let played = sounds.incomingPlayed("the unlocked controller's app played the incoming cue")

        await delivery.newText(messageID: messageID)

        await fulfillment(of: [played], timeout: 5)
        await delivery.incomingSoundSettled()
        XCTAssertEqual(sounds.incomingCount, 1)
        XCTAssertEqual(reads.count, 0, "the stored App lock flag was read although the controller decides")
    }

    /// The other side of the skip: with no controller (a background push launch) the stored flag still decides, read
    /// exactly once per decision.
    func testWithoutAControllerTheStoredLockIsReadOnce() async throws {
        let (fixture, messageID) = try storedMessage()
        let sounds = RecordingMessageSounds()
        let reads = StoredLockReads(value: false)
        let delivery = makeDelivery(fixture, sounds: sounds, storedAppLock: reads.read)
        let played = sounds.incomingPlayed("the controller-less app played the incoming cue")

        await delivery.newText(messageID: messageID)

        await fulfillment(of: [played], timeout: 5)
        await delivery.incomingSoundSettled()
        XCTAssertEqual(sounds.incomingCount, 1)
        XCTAssertEqual(reads.count, 1, "without a controller the stored App lock flag must be read")
    }

    // MARK: - Helpers

    /// A fresh fixture holding one incoming text from Mara, stored the way a drain stores it.
    private func storedMessage() throws -> (ShellFixture, String) {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let outcome = try MessageStore(database: fixture.database).apply(
            .text(timestamp: 1, body: "See you at 6", quote: nil, profileKey: nil),
            guid: UUID().uuidString,
            sourceAci: Self.mara,
            sourceDeviceId: 1,
            receivedAt: 1
        )
        guard case let .storedText(messageID, _) = outcome else { throw CancellationError() }
        return (fixture, messageID)
    }

    /// A foregrounded, active delivery model over the fixture's real stores with the fake player and the lock inputs.
    private func makeDelivery(
        _ fixture: ShellFixture,
        sounds: RecordingMessageSounds,
        appLock: AppLockController? = nil,
        storedAppLock: @escaping @Sendable () -> Bool?
    ) -> DeliveryModel {
        var withAci = fixture.deliveryParts(profiles: nil)
        withAci.localAci = fixture.credential.aci
        let parts = withAci
        let clock = SoundTestClock()
        let delivery = DeliveryModel(
            client: fixture.server.client,
            makeParts: { _ in parts },
            notifier: nil,
            sleep: { _ in },
            messagePreviews: { true },
            storedAppLock: storedAppLock,
            sounds: sounds,
            applicationIsActive: { true },
            soundClock: { clock.now }
        )
        delivery.appLock = appLock
        delivery.foreground()
        return delivery
    }
}
