import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// Counts the coordinator's `onNewText` signals; `drained` is fulfilled when a drain finishes.
private final class SignalCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var texts = 0
    let drained: XCTestExpectation

    init() {
        drained = XCTestExpectation(description: "the connect drain finished")
        drained.assertForOverFulfill = false
    }

    var newTexts: Int {
        lock.withLock { texts }
    }

    func recordText() {
        lock.withLock { texts += 1 }
    }
}

/// MSGR-20.8-IOS: the in-app incoming cue pinned on the SIGNAL, not just the handler. Mara (the `VoIPPushFixture`'s
/// second device) seals REAL texts to Bob through two LibSignalClient sessions; Bob's relay stub serves them on
/// `GET /messages`; Bob's foregrounded `DeliveryModel` connects (no socket: the connect drain) through the production
/// `DeliveryCoordinator` → `EnvelopeProcessor` → the coordinator's `onNewText` hook → `DeliveryModel.newText` → the
/// fake player. No test calls `newText` itself; every wait is on the drain's own completion hook or the fake's cue.
@MainActor
final class DeliverySoundRelayTests: XCTestCase {
    /// Bob's foregrounded delivery over the fixture's real stores and relay stub, with the fake player, an active
    /// application state, an unlocked app and `clock` pacing the cue's coalescing window. Each stored text advances
    /// the clock by `spacing` (messages arriving that far apart); `counter.drained` is fulfilled when a drain finishes.
    private func makeDelivery(
        _ fixture: VoIPPushFixture,
        sounds: RecordingMessageSounds,
        clock: SoundTestClock,
        spacing: Duration,
        counter: SignalCounter
    ) -> DeliveryModel {
        let drained = counter.drained
        let bob = fixture.bob
        let store = MsgrSignalProtocolStore(database: bob.database, keychain: bob.keychain)
        let messages = MessageStore(database: bob.database)
        let client = bob.server.client
        let credential = bob.credential
        return DeliveryModel(
            client: client,
            makeParts: { hooks in
                let processor = EnvelopeProcessor(
                    store: store, messages: messages,
                    sender: MessageSender(store: store, messages: messages, client: client),
                    localAci: credential.aci, localDeviceId: credential.deviceId
                )
                return DeliveryModel.Parts(
                    coordinator: DeliveryCoordinator(
                        processor: processor, messages: messages, client: client,
                        afterDrain: {
                            await hooks.afterDrain()
                            drained.fulfill()
                        },
                        onNewText: { messageID in
                            counter.recordText()
                            clock.advance(spacing)
                            await hooks.onNewText(messageID)
                        }
                    ),
                    messages: messages,
                    localAci: credential.aci
                )
            },
            notifier: nil,
            sleep: { _ in },
            storedAppLock: { false },
            sounds: sounds,
            applicationIsActive: { true },
            soundClock: { clock.now }
        )
    }

    /// Names Bob's conversation with Mara as the chat list shows it.
    private func titleMara(_ fixture: VoIPPushFixture) throws {
        let conversation = try ConversationStore(database: fixture.bob.database)
            .openOrCreateDirectConversation(aci: fixture.aliceAci)
        try fixture.bob.database.queue.write { db in
            try db.execute(sql: "UPDATE conversations SET title = 'Mara' WHERE id = ?", arguments: [conversation])
        }
    }

    /// AC1: one message from Mara over the fake relay reaches `newText` and plays `message_incoming` exactly once.
    func testAMessageFromMaraOverTheRelayPlaysTheIncomingCueExactlyOnce() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        try titleMara(fixture)
        let envelope = try await fixture.sealedText("See you at 6")
        try fixture.serve([envelope])
        let sounds = RecordingMessageSounds()
        let counter = SignalCounter()
        let delivery = makeDelivery(fixture, sounds: sounds, clock: SoundTestClock(), spacing: .zero, counter: counter)
        let played = sounds.incomingPlayed("Mara's relayed message played the incoming cue")

        delivery.foreground()

        await fulfillment(of: [counter.drained, played], timeout: 30)
        XCTAssertEqual(counter.newTexts, 1, "the relay's text reached the production onNewText signal")
        XCTAssertEqual(sounds.incomingCount, 1, "exactly one incoming cue")
        XCTAssertEqual(sounds.outgoingCount, 0)
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1, "acked")
    }

    /// AC3: five messages from Mara arriving within one second in one drain produce exactly one fake-player
    /// invocation.
    func testFiveRelayedMessagesWithinOneSecondPlayExactlyOneCue() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        try titleMara(fixture)
        var envelopes: [IncomingEnvelope] = []
        for index in 0 ..< 5 {
            try await envelopes.append(fixture.sealedText("Message \(index)"))
        }
        try fixture.serve(envelopes)
        let sounds = RecordingMessageSounds()
        let counter = SignalCounter()
        // 150 ms apart: all five land inside 750 ms of the first.
        let delivery = makeDelivery(
            fixture, sounds: sounds, clock: SoundTestClock(), spacing: .milliseconds(150), counter: counter
        )
        let played = sounds.incomingPlayed("the drain played the incoming cue")

        delivery.foreground()

        await fulfillment(of: [counter.drained, played], timeout: 30)
        await delivery.incomingSoundSettled()
        XCTAssertEqual(counter.newTexts, 5, "all five texts reached the production onNewText signal")
        XCTAssertEqual(sounds.incomingCount, 1, "five messages within one second must sound exactly once")
    }
}
