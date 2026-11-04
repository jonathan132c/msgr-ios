import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrNotificationService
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
    private func ready(_ fixture: VoIPPushFixture) throws -> NotificationServiceHarness {
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        _ = try harness.titleConversation("Mara")
        return harness
    }

    /// Expiry, not an explicit stop: the drain is parked inside its `GET /messages` when iOS calls
    /// `serviceExtensionTimeWillExpire`; the original is delivered at once, exactly once.
    func testTimeExpiryDeliversTheOriginalAlert() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try ready(fixture)
        try await fixture.serve([fixture.sealedText("Too late")])
        let parked = expectation(description: "the drain reached GET /messages")
        fixture.bob.server.hold(VoIPPushFixture.getMessages) { parked.fulfill() }
        let core = NotificationServiceCore(environment: harness.environment)
        let delivered = DeliveredContent()
        let handed = expectation(description: "the original was handed back")

        core.didReceive(NotificationServiceHarness.request()) { content in
            delivered.set(content)
            handed.fulfill()
        }
        await fulfillment(of: [parked], timeout: 30)
        core.serviceExtensionTimeWillExpire()
        await fulfillment(of: [handed], timeout: 10)
        fixture.bob.server.release(VoIPPushFixture.getMessages)

        XCTAssertEqual(delivered.contents.count, 1)
        assertIsOriginalAlert(delivered.contents.first)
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
    /// the tag, so the extension still applies and acks it (it is not left for the app to apply late); it has no
    /// text to show, so the original alert stands.
    func testATypingEnvelopeIsAppliedAndAckedAndTheOriginalAlertShows() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try ready(fixture)
        let typing = try await fixture.sealedTyping(.started)
        XCTAssertEqual(typing.type, TypingEnvelope.type)
        try fixture.serve([typing])

        await assertIsOriginalAlert(harness.deliver())
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(typing.guid)").count, 1)
        XCTAssertTrue(try fixture.messages.isProcessed(guid: typing.guid))
    }
}
