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

/// The application's active state as `UIApplication.applicationState` would report it, flipped by the test.
@MainActor
private final class ApplicationState {
    var isActive = true
}

/// MSGR-20.8-IOS: the in-app incoming cue on the PRODUCTION signal handler — `DeliveryModel.newText`, the coordinator's
/// `onNewText` — over a real encrypted temp database and a fake player. The positive cases are the pre-fix red proof
/// (before MSGR-20.8-IOS `newText` returned at once while the app was active, so nothing could sound); every
/// no-sound case pins only TOGETHER with them, since a model that never plays would pass it trivially.
@MainActor
final class DeliveryModelSoundTests: XCTestCase {
    private static let mara = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

    private var fixture: ShellFixture?

    override func tearDown() async throws {
        fixture?.remove()
        fixture = nil
    }

    private func setUpFixture() throws -> ShellFixture {
        let fixture = try ShellFixture()
        self.fixture = fixture
        return fixture
    }

    /// Mara's direct conversation, titled as the chat list shows it.
    private func maraConversation(_ fixture: ShellFixture) throws -> String {
        let conversation = try ConversationStore(database: fixture.database)
            .openOrCreateDirectConversation(aci: Self.mara)
        try fixture.database.queue.write { db in
            try db.execute(sql: "UPDATE conversations SET title = 'Mara' WHERE id = ?", arguments: [conversation])
        }
        return conversation
    }

    /// An incoming text from Mara stored the way a drain stores it; returns its message id.
    private func storeText(_ fixture: ShellFixture, body: String = "See you at 6") throws -> String {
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

    /// A foregrounded delivery model over the fixture's real stores, with the fake player and the given lock state.
    private func makeDelivery(
        _ fixture: ShellFixture,
        sounds: RecordingMessageSounds,
        notifier: RecordingNotifier? = nil,
        application: ApplicationState = ApplicationState(),
        clock: SoundTestClock = SoundTestClock(),
        appLock: AppLockController? = nil,
        storedAppLock: @escaping @Sendable () -> Bool? = { false }
    ) -> DeliveryModel {
        var withAci = fixture.deliveryParts(profiles: nil)
        withAci.localAci = fixture.credential.aci
        let parts = withAci
        let delivery = DeliveryModel(
            client: fixture.server.client,
            makeParts: { _ in parts },
            notifier: notifier,
            sleep: { _ in },
            messagePreviews: { true },
            storedAppLock: storedAppLock,
            sounds: sounds,
            applicationIsActive: { application.isActive },
            soundClock: { clock.now }
        )
        delivery.appLock = appLock
        delivery.foreground()
        return delivery
    }

    // MARK: - AC1: active, unlocked, eligible

    /// The chat list is showing (no conversation open): Mara's message plays `message_incoming` exactly once.
    func testAnActiveUnlockedAppPlaysTheIncomingCueOnceWithTheChatListShowing() async throws {
        let fixture = try setUpFixture()
        _ = try maraConversation(fixture)
        let messageID = try storeText(fixture)
        let sounds = RecordingMessageSounds()
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, sounds: sounds, notifier: notifier)
        let played = sounds.incomingPlayed("Mara's message played the incoming cue")

        await delivery.newText(messageID: messageID)

        await fulfillment(of: [played], timeout: 5)
        XCTAssertEqual(sounds.incomingCount, 1, "exactly one incoming cue")
        XCTAssertEqual(sounds.outgoingCount, 0, "the outgoing cue has no caller in this piece")
        XCTAssertTrue(notifier.messageIDs.isEmpty, "an active app posts no banner: the cue sounds without one")
    }

    /// Mara's conversation is open and has been read (as the open screen marks it): the open conversation is never a
    /// suppression input — `DeliveryModel` has no open-conversation state at all — so her next message still sounds.
    func testMarasOpenConversationStillPlaysTheIncomingCue() async throws {
        let fixture = try setUpFixture()
        let conversation = try maraConversation(fixture)
        let earlier = try storeText(fixture, body: "Earlier")
        let messages = MessageStore(database: fixture.database)
        try messages.markRead(conversationID: conversation, messageIDs: [earlier], readAt: 2)
        let messageID = try storeText(fixture, body: "Are you there?")
        let sounds = RecordingMessageSounds()
        // The shell holds its lock controller; the model only references it weakly.
        let lock = AppLockController(enabled: false, authenticator: OwnerAuthenticator())
        let delivery = makeDelivery(fixture, sounds: sounds, appLock: lock)
        let played = sounds.incomingPlayed("the open conversation's message played the incoming cue")

        await delivery.newText(messageID: messageID)

        await fulfillment(of: [played], timeout: 5)
        XCTAssertEqual(sounds.incomingCount, 1)
        XCTAssertFalse(lock.requiresAuthentication)
    }

    /// A message the Notification Service Extension already announced gets no banner from the app — the cue still
    /// plays: sound and banner are independent.
    func testAnExtensionAnnouncedMessageStillPlaysTheIncomingCue() async throws {
        let fixture = try setUpFixture()
        let messageID = try storeText(fixture)
        try MessageStore(database: fixture.database).markExtensionNotified(messageIDs: [messageID])
        let sounds = RecordingMessageSounds()
        let delivery = makeDelivery(fixture, sounds: sounds)
        let played = sounds.incomingPlayed("the announced message played the incoming cue")

        await delivery.newText(messageID: messageID)

        await fulfillment(of: [played], timeout: 5)
        XCTAssertEqual(sounds.incomingCount, 1)
    }

    /// A model without a notifier (macOS) or without "Show message text" still plays the cue.
    func testTheCueDoesNotDependOnTheNotifierOrThePreviewSetting() async throws {
        let fixture = try setUpFixture()
        let messageID = try storeText(fixture)
        let sounds = RecordingMessageSounds()
        let parts = fixture.deliveryParts(profiles: nil)
        let delivery = DeliveryModel(
            client: fixture.server.client,
            makeParts: { _ in parts },
            notifier: nil,
            messagePreviews: { false },
            storedAppLock: { false },
            sounds: sounds,
            applicationIsActive: { true }
        )
        delivery.foreground()
        let played = sounds.incomingPlayed("the cue played without a notifier")

        await delivery.newText(messageID: messageID)

        await fulfillment(of: [played], timeout: 5)
        XCTAssertEqual(sounds.incomingCount, 1)
    }

    // MARK: - AC2: mute, mention, lock, background

    func testAMutedDirectConversationIsSilent() async throws {
        let fixture = try setUpFixture()
        let conversation = try maraConversation(fixture)
        try MessageStore(database: fixture.database).setMuted(true, conversationID: conversation)
        let messageID = try storeText(fixture)
        let sounds = RecordingMessageSounds()
        let delivery = makeDelivery(fixture, sounds: sounds)

        await delivery.newText(messageID: messageID)
        await delivery.incomingSoundSettled()

        XCTAssertEqual(sounds.incomingCount, 0, "a muted direct conversation sounded")
    }

    func testAMutedGroupWithoutAMentionIsSilentAndWithAMentionSounds() async throws {
        let fixture = try setUpFixture()
        let groupID = "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00"
        let conversation = try GroupStore(database: fixture.database).save(GroupRecord(
            id: groupID, key: nil, revision: 1, name: "Tenants",
            members: [
                GroupMember(aci: fixture.credential.aci, role: .member, displayName: "Jonas"),
                GroupMember(aci: Self.mara, role: .member, displayName: "Mara"),
            ]
        ))
        let messages = MessageStore(database: fixture.database)
        try messages.setMuted(true, conversationID: conversation)
        let plain = try insertGroupMessage(fixture, conversation: conversation, body: "Rent is due")
        let mention = try insertGroupMessage(fixture, conversation: conversation, body: "Rent is due, @jonas")
        let sounds = RecordingMessageSounds()
        let clock = SoundTestClock()
        let delivery = makeDelivery(fixture, sounds: sounds, clock: clock)

        await delivery.newText(messageID: plain)
        await delivery.incomingSoundSettled()
        XCTAssertEqual(sounds.incomingCount, 0, "a muted group without a mention sounded")

        clock.advance(.seconds(2))
        let played = sounds.incomingPlayed("the mention played the incoming cue")
        await delivery.newText(messageID: mention)
        await fulfillment(of: [played], timeout: 5)
        XCTAssertEqual(sounds.incomingCount, 1, "a muted group mentioning the current user stays eligible")
    }

    func testABackgroundedAppIsSilent() async throws {
        let fixture = try setUpFixture()
        let messageID = try storeText(fixture)
        let sounds = RecordingMessageSounds()
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, sounds: sounds, notifier: notifier)
        delivery.background()

        await delivery.newText(messageID: messageID)
        await delivery.incomingSoundSettled()

        XCTAssertEqual(sounds.incomingCount, 0, "a backgrounded app played the in-app cue")
        XCTAssertEqual(notifier.messageIDs, [messageID], "the background banner (with its system sound) is unchanged")
    }

    func testAnInactiveApplicationStateIsSilent() async throws {
        let fixture = try setUpFixture()
        let messageID = try storeText(fixture)
        let sounds = RecordingMessageSounds()
        let application = ApplicationState()
        application.isActive = false
        let delivery = makeDelivery(fixture, sounds: sounds, application: application)

        await delivery.newText(messageID: messageID)
        await delivery.incomingSoundSettled()

        XCTAssertEqual(sounds.incomingCount, 0, "UIApplication was not .active, yet the cue played")
    }

    func testAnAppLockRequiringAuthenticationIsSilent() async throws {
        let fixture = try setUpFixture()
        let messageID = try storeText(fixture)
        let sounds = RecordingMessageSounds()
        let lock = AppLockController(enabled: true, authenticator: OwnerAuthenticator())
        let delivery = makeDelivery(fixture, sounds: sounds, appLock: lock)

        await delivery.newText(messageID: messageID)
        await delivery.incomingSoundSettled()
        XCTAssertEqual(sounds.incomingCount, 0, "a locked app played the cue")

        await lock.unlock()
        let next = try storeText(fixture, body: "Unlocked now")
        let played = sounds.incomingPlayed("the unlocked app played the incoming cue")
        await delivery.newText(messageID: next)
        await fulfillment(of: [played], timeout: 5)
        XCTAssertEqual(sounds.incomingCount, 1, "once unlocked the same model sounds")
    }

    func testWithoutAControllerTheStoredAppLockDecidesAndAnUnreadableFlagIsSilent() async throws {
        let fixture = try setUpFixture()
        let messageID = try storeText(fixture)
        let lockedSounds = RecordingMessageSounds()
        let locked = makeDelivery(fixture, sounds: lockedSounds, storedAppLock: { true })
        await locked.newText(messageID: messageID)
        await locked.incomingSoundSettled()
        XCTAssertEqual(lockedSounds.incomingCount, 0, "the stored App lock flag was ignored")

        let unreadableSounds = RecordingMessageSounds()
        let unreadable = makeDelivery(fixture, sounds: unreadableSounds, storedAppLock: { nil })
        await unreadable.newText(messageID: messageID)
        await unreadable.incomingSoundSettled()
        XCTAssertEqual(unreadableSounds.incomingCount, 0, "an unreadable lock flag must fail closed (silent)")
    }

    // MARK: - AC3: coalescing

    func testMessagesWithinOneSecondPlayOneCueAndALaterOnePlaysAgain() async throws {
        let fixture = try setUpFixture()
        let sounds = RecordingMessageSounds()
        let clock = SoundTestClock()
        let delivery = makeDelivery(fixture, sounds: sounds, clock: clock)

        for index in 0 ..< 3 {
            let messageID = try storeText(fixture, body: "Message \(index)")
            await delivery.newText(messageID: messageID)
            await delivery.incomingSoundSettled()
            clock.advance(.milliseconds(300))
        }
        XCTAssertEqual(sounds.incomingCount, 1, "a drain inside one second sounds once")

        clock.advance(.seconds(1))
        let later = try storeText(fixture, body: "Later")
        await delivery.newText(messageID: later)
        await delivery.incomingSoundSettled()
        XCTAssertEqual(sounds.incomingCount, 2, "a message after the window sounds again")
    }

    // MARK: - Helpers

    private func insertGroupMessage(_ fixture: ShellFixture, conversation: String, body: String) throws -> String {
        let id = UUID().uuidString
        try fixture.database.queue.write { db in
            try db.execute(
                sql: """
                INSERT INTO messages (id, conversation_id, sender_aci, timestamp, body, kind, direction)
                VALUES (?, ?, ?, 1, ?, 'text', 'incoming')
                """,
                arguments: [id, conversation, Self.mara, body]
            )
        }
        return id
    }
}
