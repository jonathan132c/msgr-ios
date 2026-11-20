import Foundation
@testable import MsgrAppShell
import MsgrSettingsFeature
@testable import MsgrStorage
import XCTest

/// A stored In-app sounds choice the test flips by hand; nil reads as unreadable (the load throws). Counts reads, so a
/// test can see the gate asked at every cue.
private final class ScriptedInAppSounds: InAppSoundsStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var choice: Bool?
    private var count = 0

    init(_ choice: Bool?) {
        self.choice = choice
    }

    var reads: Int {
        lock.withLock { count }
    }

    func set(_ choice: Bool?) {
        lock.withLock { self.choice = choice }
    }

    func loadInAppSounds() throws -> Bool {
        try lock.withLock {
            count += 1
            guard let choice else { throw CocoaError(.fileReadUnknown) }
            return choice
        }
    }

    func saveInAppSounds(_ isOn: Bool) throws {
        lock.withLock { choice = isOn }
    }
}

/// A remembering setting whose store read is counted (and must not happen while a choice is remembered).
private final class RememberedInAppSounds: InAppSoundsRemembering, @unchecked Sendable {
    private let lock = NSLock()
    private var choice: Bool
    private var count = 0

    init(remembered: Bool) {
        choice = remembered
    }

    var reads: Int {
        lock.withLock { count }
    }

    func set(_ choice: Bool) {
        lock.withLock { self.choice = choice }
    }

    func rememberedInAppSounds() -> Bool? {
        lock.withLock { choice }
    }

    func loadInAppSounds() throws -> Bool {
        lock.withLock {
            count += 1
            return choice
        }
    }

    func saveInAppSounds(_ isOn: Bool) throws {
        set(isOn)
    }
}

/// Hands out ONE `PrivacyPreferencesCache`, built on first use over the rig's database, as the shell shares one.
private final class SharedCache: @unchecked Sendable {
    private let lock = NSLock()
    private var built: PrivacyPreferencesCache?

    func cache(_ database: LaunchDatabase) -> PrivacyPreferencesCache {
        lock.withLock {
            if let built {
                return built
            }
            let cache = PrivacyPreferencesCache(database: database)
            built = cache
            return cache
        }
    }
}

/// MSGR-20.5-IOS AC2: with In-app sounds off, an eligible message arriving while the app is active and an accepted
/// send both stay silent; turned back on, the next message plays `message_incoming` exactly once — one process,
/// one delivery model, one player, no relaunch. The incoming cue goes through the PRODUCTION `DeliveryModel.newText`
/// and the outgoing one through the production `LiveConversationMessaging.sendText` (a real encrypted send to a
/// second device's prekeys, accepted by the relay stub), both behind the production `InAppSoundGate` over the real
/// `PrivacyPreferencesCache` on the encrypted temp database. Every step waits on the cue decision's own completion
/// (`incomingSoundSettled`, the send's return) or the fake player's expectation, never on a sleep.
@MainActor
final class InAppSoundsToggleTests: XCTestCase {
    private static let mara = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

    private var rig: OutgoingSoundRig?

    override func tearDown() async throws {
        rig?.remove()
        rig = nil
    }

    // MARK: - AC2 through the production handlers

    func testOffSilencesBothCuesAndBackOnPlaysTheIncomingCueOnceWithoutARelaunch() async throws {
        // The shell shares ONE cache between the Privacy screen and the gate, which remembers the choice per save.
        let shared = SharedCache()
        let rig = try await OutgoingSoundRig.make(wrapSounds: { me, sounds in
            InAppSoundGate(inner: sounds, setting: shared.cache(me.launch))
        })
        self.rig = rig
        let setting = shared.cache(rig.me.launch)
        XCTAssertTrue(try setting.loadInAppSounds(), "a fresh store starts with In-app sounds on")
        let clock = SoundTestClock()
        let delivery = makeDelivery(rig.me, player: rig.player, clock: clock)

        // Off: an eligible message arriving while the app is active plays nothing …
        try setting.saveInAppSounds(false)
        let whileOff = try storeText(rig.me, body: "While off")
        await delivery.newText(messageID: whileOff)
        await delivery.incomingSoundSettled()
        XCTAssertEqual(rig.sounds.incomingCount, 0, "message_incoming played while In-app sounds was off")

        // … and neither does an accepted send.
        try await send(rig, "Sent while off")
        _ = try rig.outgoing("Sent while off", in: rig.directID)
        XCTAssertEqual(rig.sounds.outgoingCount, 0, "message_outgoing played while In-app sounds was off")

        // Back on: same model, same player, no relaunch. The clock moves past the 1 s coalescing window first, so the
        // silenced cue's slot cannot be what decides the next one — only the switch does.
        try setting.saveInAppSounds(true)
        clock.advance(.seconds(2))
        let played = rig.sounds.incomingPlayed("message_incoming played once In-app sounds was back on")
        let backOn = try storeText(rig.me, body: "Back on")
        await delivery.newText(messageID: backOn)
        await fulfillment(of: [played], timeout: 5)
        await delivery.incomingSoundSettled()
        XCTAssertEqual(rig.sounds.incomingCount, 1, "message_incoming plays exactly once")

        // The outgoing cue follows the switch too (so the silent send above was the gate, not a dead player).
        let sent = rig.sounds.outgoingPlayed("message_outgoing played once In-app sounds was back on")
        try await send(rig, "Sent while on")
        await fulfillment(of: [sent], timeout: 5)
        XCTAssertEqual(rig.sounds.outgoingCount, 1)
        XCTAssertEqual(rig.sounds.incomingCount, 1)
    }

    // MARK: - The gate

    /// An unreadable setting is OFF: neither cue reaches the player, and each cue asked.
    func testAnUnreadableSettingIsSilent() async {
        let sounds = RecordingMessageSounds()
        let setting = ScriptedInAppSounds(nil)
        let gate = InAppSoundGate(inner: sounds, setting: setting)

        await gate.playIncoming()
        await gate.playOutgoing()

        XCTAssertEqual(sounds.incomingCount, 0)
        XCTAssertEqual(sounds.outgoingCount, 0)
        XCTAssertEqual(setting.reads, 2)
    }

    /// A setting that remembers nothing is read at every cue, so a change applies to the very next cue.
    func testTheGateReadsTheSettingAtEveryCue() async {
        let sounds = RecordingMessageSounds()
        let setting = ScriptedInAppSounds(true)
        let gate = InAppSoundGate(inner: sounds, setting: setting)

        await gate.playIncoming()
        setting.set(false)
        await gate.playIncoming()
        await gate.playOutgoing()
        setting.set(true)
        await gate.playOutgoing()

        XCTAssertEqual(sounds.incomingCount, 1)
        XCTAssertEqual(sounds.outgoingCount, 1)
        XCTAssertEqual(setting.reads, 4)
    }

    /// A remembered choice is answered from memory: the cue never reaches the store (the review nit: an accepted send
    /// and an admitted incoming cue must not wait on the shared serial database queue).
    func testARememberedChoiceIsAnsweredWithoutReadingTheStore() async {
        let sounds = RecordingMessageSounds()
        let setting = RememberedInAppSounds(remembered: false)
        let gate = InAppSoundGate(inner: sounds, setting: setting)

        await gate.playIncoming()
        await gate.playOutgoing()
        setting.set(true)
        await gate.playOutgoing()

        XCTAssertEqual(sounds.incomingCount, 0)
        XCTAssertEqual(sounds.outgoingCount, 1)
        XCTAssertEqual(setting.reads, 0, "a remembered choice was read from the store")
    }

    // MARK: - Helpers

    /// A foregrounded, unlocked, active delivery model over the fixture's real stores, playing through `player`.
    private func makeDelivery(
        _ fixture: ShellFixture,
        player: any MessageSounding,
        clock: SoundTestClock
    ) -> DeliveryModel {
        var withAci = fixture.deliveryParts(profiles: nil)
        withAci.localAci = fixture.credential.aci
        let parts = withAci
        let delivery = DeliveryModel(
            client: fixture.server.client,
            makeParts: { _ in parts },
            notifier: nil,
            sleep: { _ in },
            messagePreviews: { true },
            storedAppLock: { false },
            sounds: player,
            applicationIsActive: { true },
            soundClock: { clock.now }
        )
        delivery.foreground()
        return delivery
    }

    /// An incoming text from Mara stored the way a drain stores it; returns its message id.
    private func storeText(_ fixture: ShellFixture, body: String) throws -> String {
        let outcome = try MessageStore(database: fixture.database).apply(
            .text(timestamp: 1, body: body, quote: nil, profileKey: nil),
            guid: UUID().uuidString,
            sourceAci: Self.mara,
            sourceDeviceId: 1,
            receivedAt: 1
        )
        guard case let .storedText(messageID, _) = outcome else { throw CancellationError() }
        return messageID
    }

    /// An accepted composer send in the rig's direct conversation, through the production live messaging.
    private func send(_ rig: OutgoingSoundRig, _ body: String) async throws {
        try await rig.live.sendText(
            conversationID: rig.directID,
            body: body,
            quoteMessageID: nil,
            linkPreview: nil,
            messageID: nil
        )
    }
}
