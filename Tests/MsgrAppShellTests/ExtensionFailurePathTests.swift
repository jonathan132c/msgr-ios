import Foundation
import GRDB
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrNotificationService
import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-4.21-IOS AC4 through the production entry point: the extension's time running out and every failure hand back
/// the ORIGINAL generic alert unchanged — each kept apart, because their side effects differ (a download failure stores
/// and acks nothing; a decrypt failure stores an Undecryptable row and acks it, per MSGR-4.7-IOS, yet shows no text).
@MainActor
final class ExtensionFailurePathTests: XCTestCase {
    override func tearDown() {
        MsgrDatabase.resume()
    }

    private func ready(_ fixture: VoIPPushFixture) throws -> NotificationServiceHarness {
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        _ = try harness.titleConversation("Mara")
        return harness
    }

    /// Expiry, not an explicit stop: the drain is parked inside its `GET /messages` when iOS calls
    /// `serviceExtensionTimeWillExpire`; the drain stops, storage suspends, then the original is delivered exactly once
    /// and the drain's late completion (released afterwards) neither replaces it nor stores or acks anything.
    func testExpiryStopsDrainThenSuspendsThenDeliversOriginalExactlyOnce() async throws {
        try await exerciseExpiry(repetitions: 1)
    }

    func testRepeatedExpiryDoesNotDeliverTwice() async throws {
        try await exerciseExpiry(repetitions: 3)
    }

    private func exerciseExpiry(repetitions: Int) async throws {
        let fixture = try await VoIPPushFixture()
        defer {
            MsgrDatabase.resume()
            fixture.bob.server.release(VoIPPushFixture.getMessages)
            fixture.bob.remove()
        }
        let harness = try ready(fixture)
        let envelope = try await fixture.sealedText("Too late")
        try fixture.serve([envelope])
        let parked = expectation(description: "the drain reached GET /messages")
        fixture.bob.server.hold(VoIPPushFixture.getMessages) { parked.fulfill() }
        let trace = ExtensionLifecycleTrace()
        var environment = harness.environment
        environment.suspendDatabase = {
            trace.record("suspend")
            MsgrDatabase.suspend()
        }
        environment.drainStopped = { trace.record("drainStopped") }
        let core = NotificationServiceCore(environment: environment)
        let delivered = DeliveredContent()
        let handed = expectation(description: "the original was handed back")
        let mutable = NotificationServiceHarness.request().content.mutableCopy()
        let original = try XCTUnwrap(mutable as? UNMutableNotificationContent)
        original.badge = 7
        original.subtitle = "Preserved subtitle"
        original.userInfo["untouched"] = "preserved metadata"
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: original, trigger: nil)

        core.didReceive(request) { content in
            trace.record("original")
            delivered.set(content)
            handed.fulfill()
        }
        await fulfillment(of: [parked], timeout: 30)
        for _ in 0 ..< repetitions {
            core.serviceExtensionTimeWillExpire()
        }
        await fulfillment(of: [handed], timeout: 10)
        XCTAssertEqual(trace.events, ["drainStopped", "suspend", "original"])
        // Let writes work again BEFORE releasing the page: absence of storage/ack proves stop, not just suspension.
        MsgrDatabase.resume()
        fixture.bob.server.release(VoIPPushFixture.getMessages)
        let finished = expectation(description: "expired extension drain reached its terminal completion")
        Task {
            await core.waitForDelivery()
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 10)

        XCTAssertEqual(delivered.contents.count, 1)
        try assertOriginalContent(delivered.contents.first, matches: request.content)
        XCTAssertFalse(try fixture.messages.isProcessed(guid: envelope.guid))
        XCTAssertTrue(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").isEmpty)
    }

    private func assertOriginalContent(
        _ content: UNNotificationContent?,
        matches original: UNNotificationContent
    ) throws {
        assertIsOriginalAlert(content)
        let content = try XCTUnwrap(content)
        XCTAssertEqual(content.title, original.title)
        XCTAssertEqual(content.body, original.body)
        XCTAssertEqual(content.subtitle, original.subtitle)
        XCTAssertEqual(content.sound, original.sound)
        XCTAssertEqual(content.badge, original.badge)
        XCTAssertEqual(content.userInfo as NSDictionary, original.userInfo as NSDictionary)
    }

    func testAMissingDatabaseKeyDeliversTheOriginalAlert() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try ready(fixture)
        try await fixture.serve([fixture.sealedText("No key")])
        try fixture.bob.keychain.delete(.dbKey)

        await assertIsOriginalAlert(harness.deliver())
        XCTAssertTrue(fixture.bob.server.requests(VoIPPushFixture.getMessages).isEmpty)
    }

    func testNoRegistrationDeliversTheOriginalAlert() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try ready(fixture)
        try fixture.bob.keychain.delete(.deviceCredential)

        await assertIsOriginalAlert(harness.deliver())
    }

    func testNoAppGroupContainerDeliversTheOriginalAlert() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        var harness = try ready(fixture)
        harness.containerAvailable = false

        await assertIsOriginalAlert(harness.deliver())
    }

    /// The app holds the delivery lock (it is processing an envelope) past the extension's wait: the database is
    /// busy for it, nothing is stored or acked, and the original shows.
    func testABusyDatabaseDeliversTheOriginalAlertAndAcksNothing() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        var harness = try ready(fixture)
        harness.lockTimeout = .milliseconds(100)
        let envelope = try await fixture.sealedText("Busy")
        try fixture.serve([envelope])
        let appLock = harness.appSideLock
        let held = await appLock.acquire(timeout: .seconds(1))
        XCTAssertTrue(held)
        defer { appLock.release() }

        await assertIsOriginalAlert(harness.deliver())
        XCTAssertTrue(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").isEmpty)
    }

    /// A download failure: nothing stored, nothing acked.
    func testANetworkErrorDeliversTheOriginalAlertAndStoresNothing() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try ready(fixture)
        fixture.bob.server.on(VoIPPushFixture.getMessages, .transportFailure)

        await assertIsOriginalAlert(harness.deliver())
        XCTAssertEqual(fixture.bob.server.requests(VoIPPushFixture.getMessages).count, 1)
        XCTAssertEqual(try fixture.undecryptableRows(), 0)
        XCTAssertEqual(try storedCount(fixture, table: "messages"), 0)
        XCTAssertEqual(try storedCount(fixture, table: "processed_envelopes"), 0)
        XCTAssertFalse(fixture.bob.server.requests.contains { $0.httpMethod == "DELETE" })
    }

    /// A decrypt failure: the Undecryptable row is stored and acked (poison-proof, MSGR-4.7-IOS), but there is no
    /// text to show, so the original alert stands.
    func testAnUndecryptableEnvelopeIsStoredAndAckedButDeliversTheOriginalAlert() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try ready(fixture)
        let poison = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(),
            type: "ciphertext",
            sourceAci: fixture.aliceAci,
            sourceDeviceId: 1,
            timestamp: fixture.clock.milliseconds,
            content: Data(repeating: 0x42, count: 64)
        )
        try fixture.serve([poison])

        await assertIsOriginalAlert(harness.deliver())
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(poison.guid)").count, 1)
        XCTAssertEqual(try fixture.undecryptableRows(), 1)
        XCTAssertEqual(try storedCount(fixture, table: "messages"), 1)
        XCTAssertEqual(try storedCount(fixture, table: "processed_envelopes"), 1)
    }

    /// A call offer must ring through CallKit, which only the app can do: the extension skips it, unacked.
    func testACallEnvelopeIsLeftToTheAppAndTheOriginalAlertShows() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try ready(fixture)
        let offer = try await fixture.sealedOffer(age: 0)
        try fixture.serve([offer.envelope])

        await assertIsOriginalAlert(harness.deliver())
        XCTAssertTrue(fixture.bob.server.requests("DELETE /v1/messages/\(offer.envelope.guid)").isEmpty)
    }

    /// MSGR-4.22-IOS: a `typing` envelope carries the same typing document a `prekey` / `ciphertext` one did before
    /// the tag, so the extension still applies and acks it (it is not left for the app to apply late). MSGR-4.24-IOS
    /// (updated: this case used to expect the original alert, the very conflation of "nothing new" with "failed" the
    /// ticket removes): the push carried no text, the drain completed, so the extension completes SILENTLY.
    func testATypingEnvelopeIsAppliedAndAckedAndThePushCompletesSilently() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try ready(fixture)
        let typing = try await fixture.sealedTyping(.started)
        XCTAssertEqual(typing.type, TypingEnvelope.type)
        try fixture.serve([typing])

        await assertIsSilent(harness.deliver())
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(typing.guid)").count, 1)
        XCTAssertTrue(try fixture.messages.isProcessed(guid: typing.guid))
    }

    /// MSGR-4.24-IOS, an explicit stop (not the timer): a run stopped while its drain is parked answers `.failed` —
    /// never `.nothingNew` — even though the page that then arrives is empty, so expiry can never turn into silence.
    /// A guard: green before and after the fix, by design.
    func testARunStoppedMidDrainAnswersFailedNeverNothingNew() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try ready(fixture)
        try fixture.serve([])
        let parked = expectation(description: "the drain reached GET /messages")
        fixture.bob.server.hold(VoIPPushFixture.getMessages) { parked.fulfill() }
        let run = ExtensionDelivery(environment: harness.environment)

        let outcome = Task { await run.run() }
        await fulfillment(of: [parked], timeout: 30)
        await run.stop()
        fixture.bob.server.release(VoIPPushFixture.getMessages)

        let answered = await outcome.value
        XCTAssertEqual(answered, .failed)
    }

    /// MSGR-4.24-IOS, the boundary between silent and original: a completed drain that stored an Undecryptable row
    /// beside nothing else is NOT "nothing new" — the original alert stands for the message that could not be read.
    func testAnUndecryptableEnvelopeIsNeverCompletedSilently() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try ready(fixture)
        let poison = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(),
            type: "ciphertext",
            sourceAci: fixture.aliceAci,
            sourceDeviceId: 1,
            timestamp: fixture.clock.milliseconds,
            content: Data(repeating: 0x24, count: 64)
        )
        try fixture.serve([poison])

        let delivered = await harness.deliver()

        assertIsNotSilent(delivered)
        assertIsOriginalAlert(delivered)
    }

    private func storedCount(_ fixture: VoIPPushFixture, table: String) throws -> Int {
        try fixture.bob.database.queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)") ?? 0 }
    }
}

final class ExtensionLifecycleTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var events: [String] {
        lock.withLock { recorded }
    }

    func record(_ event: String) {
        lock.withLock { recorded.append(event) }
    }
}
