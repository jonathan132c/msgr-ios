import Foundation
@testable import MsgrAppShell
@testable import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import UserNotifications
import XCTest

/// The device lock as the Keychain sees it: every item is `WhenUnlockedThisDeviceOnly`, so while the phone is locked
/// a read (and a write) fails with `errSecInteractionNotAllowed` (-25308) — the real status, not an app flag. The open
/// encrypted database (`completeUntilFirstUserAuthentication`) and the running process are untouched by the lock.
private final class DeviceLockKeychain: KeychainStoring, @unchecked Sendable {
    static let interactionNotAllowed: Int32 = -25308

    private let backing: InMemoryKeychain
    private let lock = NSLock()
    private var locked = false
    private var deniedReads = 0

    init(backing: InMemoryKeychain) {
        self.backing = backing
    }

    var isLocked: Bool {
        get { lock.withLock { locked } }
        set { lock.withLock { locked = newValue } }
    }

    /// How many reads the lock refused (proves a test's locked phase really reached the Keychain or did not).
    var refusedReads: Int {
        lock.withLock { deniedReads }
    }

    func get(account: String) throws(KeychainError) -> Data? {
        let refused = lock.withLock {
            if locked {
                deniedReads += 1
            }
            return locked
        }
        guard !refused else { throw .unexpectedStatus(Self.interactionNotAllowed) }
        return try backing.get(account: account)
    }

    func set(_ data: Data, account: String) throws(KeychainError) {
        guard !isLocked else { throw .unexpectedStatus(Self.interactionNotAllowed) }
        try backing.set(data, account: account)
    }

    func delete(account: String) throws(KeychainError) {
        guard !isLocked else { throw .unexpectedStatus(Self.interactionNotAllowed) }
        try backing.delete(account: account)
    }
}

/// MSGR-4.20-IOS, the "device is locked" half of AC1: an alert push reaches a RUNNING app on a LOCKED phone. Bob's
/// production drain (`handlePush(presentedRemotely: true)` → `DeliveryCoordinator` → `EnvelopeProcessor` → `newText`)
/// runs over his real encrypted store with the Keychain refusing every read, as `WhenUnlockedThisDeviceOnly` does.
/// A process NOT running when the locked phone gets the push never reaches this code (`DeliveryHub.resolve()` cannot
/// read the credential): only the relay's generic alert shows there (docs/manual-tests.md, MSGR-4.20-IOS).
@MainActor
final class RemoteAlertLockedDeviceTests: XCTestCase {
    private let payload: [AnyHashable: Any] = [
        "aps": ["alert": ["title": "msgr", "body": "New message"], "sound": "default", "content-available": 1],
        RemoteMessageAlert.marker: true,
    ]

    private func makeDelivery(
        _ fixture: VoIPPushFixture,
        keychain: DeviceLockKeychain,
        notifier: RecordingNotifier
    ) -> DeliveryModel {
        let store = MsgrSignalProtocolStore(database: fixture.bob.database, keychain: keychain)
        let messages = MessageStore(database: fixture.bob.database)
        let client = fixture.bob.server.client
        let credential = fixture.bob.credential
        return DeliveryModel(
            client: client,
            makeParts: { hooks in
                let processor = EnvelopeProcessor(
                    store: store, messages: messages,
                    sender: MessageSender(store: store, messages: messages, client: client),
                    localAci: credential.aci, localDeviceId: credential.deviceId
                )
                return DeliveryModel.Parts(coordinator: DeliveryCoordinator(
                    processor: processor, messages: messages, client: client,
                    afterDrain: hooks.afterDrain, onNewText: hooks.onNewText
                ), messages: messages)
            },
            notifier: notifier,
            sleep: { _ in },
            messagePreviews: { true },
            storedAppLock: { false }
        )
    }

    private func pushAlert(_ delivery: DeliveryModel) async throws -> Bool {
        try await delivery.handlePush(presentedRemotely: RemoteMessageAlert.isPresent(in: payload))
    }

    /// AC1, device locked: the app was running when the phone locked and its session with Alice is already set up.
    /// The next message's alert drain decrypts it from the open database and the session alone — the locked Keychain
    /// is never read — and acks it. MSGR-4.27-IOS: the drain posts no banner; the push's extension (whose shared items
    /// are AfterFirstUnlockThisDeviceOnly, readable on a phone locked after its first unlock) then announces the
    /// stored message with its TEXT as that push's one notification.
    func testALockedPhoneWithTheAppRunningShowsTheMessageTextOverAnAlertPush() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let keychain = DeviceLockKeychain(backing: fixture.bob.keychain)
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, keychain: keychain, notifier: notifier)
        // Every page is queued up front: the stub answers each GET /messages from its FIFO in order.
        let first = try await fixture.sealedText("Before the lock")
        let second = try await fixture.sealedText("While the phone is locked")
        try fixture.serve([first])
        try fixture.serve([])
        try fixture.serve([second])
        try fixture.serve([])
        let receivedUnlocked = try await pushAlert(delivery)
        XCTAssertTrue(receivedUnlocked)
        let firstShown = try await harness.deliverContent(alertRequest)
        XCTAssertEqual(firstShown.body, "Before the lock")

        keychain.isLocked = true
        let receivedLocked = try await pushAlert(delivery)
        let secondShown = try await harness.deliverContent(alertRequest)

        XCTAssertTrue(receivedLocked, "a running app on a locked phone could not store the message")
        XCTAssertEqual(secondShown.body, "While the phone is locked", "the push's one notification shows the text")
        XCTAssertTrue(notifier.messageIDs.isEmpty, "the app's drain posted a second notification")
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(second.guid)").count, 1)
        XCTAssertEqual(keychain.refusedReads, 0, "the locked path must not depend on a Keychain read")
    }

    /// The relay's alert push as the extension receives it.
    private var alertRequest: UNNotificationRequest {
        NotificationServiceHarness.request(userInfo: NotificationServiceHarness.relayPayload)
    }

    /// The first message from a peer (no session yet) needs the identity key, which a locked Keychain refuses: the
    /// drain fails CLOSED — nothing acked, no local banner, the generic alert stands — and the next unlocked drain
    /// delivers the text.
    func testALockedPhoneThatMustReadTheIdentityKeyLeavesTheGenericAlertAndAcksNothing() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let keychain = DeviceLockKeychain(backing: fixture.bob.keychain)
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, keychain: keychain, notifier: notifier)
        let envelope = try await fixture.sealedText("First contact while locked")
        try fixture.serve([envelope])

        keychain.isLocked = true
        _ = try? await pushAlert(delivery)

        XCTAssertGreaterThan(keychain.refusedReads, 0, "the locked phase never reached the Keychain")
        XCTAssertTrue(notifier.messageIDs.isEmpty, "a locked Keychain must not produce a banner")
        XCTAssertTrue(
            fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").isEmpty,
            "an envelope that could not be decrypted for lack of the Keychain was acked"
        )
        XCTAssertEqual(try fixture.undecryptableRows(), 0, "a locked Keychain is transient, never Undecryptable")

        keychain.isLocked = false
        try fixture.serve([envelope])
        let receivedUnlocked = try await pushAlert(delivery)

        XCTAssertTrue(receivedUnlocked)
        XCTAssertTrue(notifier.messageIDs.isEmpty, "an alert drain leaves the notification to the push (MSGR-4.27-IOS)")
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1)
        let conversation = try ConversationStore(database: fixture.bob.database)
            .openOrCreateDirectConversation(aci: fixture.aliceAci)
        XCTAssertEqual(
            try fixture.messages.snapshot(conversationID: conversation).messages.compactMap(\.body),
            ["First contact while locked"]
        )
    }
}
