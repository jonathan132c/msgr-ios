import Foundation
@testable import MsgrAppShell
@testable import MsgrStorage
import XCTest

/// MSGR-20.8-IOS: the in-app incoming cue never holds the coordinator's ack. `DeliveryCoordinator.process` awaits
/// `onNewText` (`DeliveryModel.newText`) before it acks the envelope, so `newText` must return without waiting on the
/// cue's off-main database read. Red against the pre-fix `newText`, which awaited the cue decision while active.
@MainActor
final class DeliveryModelSoundAckTests: XCTestCase {
    private static let mara = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

    private var fixture: ShellFixture?

    override func tearDown() async throws {
        fixture?.remove()
        fixture = nil
    }

    /// The cue's read is held closed (the stored App lock lookup blocks on `gate`), and `newText` still returns; the
    /// cue then plays once the read is let through.
    func testNewTextReturnsWhileTheCueLookupIsStillPending() async throws {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let outcome = try MessageStore(database: fixture.database).apply(
            .text(timestamp: 1, body: "See you at 6", quote: nil, profileKey: nil),
            guid: UUID().uuidString,
            sourceAci: Self.mara,
            sourceDeviceId: 1,
            receivedAt: 1
        )
        guard case let .storedText(messageID, _) = outcome else { return XCTFail("the text was not stored") }
        let sounds = RecordingMessageSounds()
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let parts = fixture.deliveryParts(profiles: nil)
        let delivery = DeliveryModel(
            client: fixture.server.client,
            makeParts: { _ in parts },
            notifier: nil,
            messagePreviews: { true },
            storedAppLock: {
                gate.wait()
                return false
            },
            sounds: sounds,
            applicationIsActive: { true }
        )
        delivery.foreground()
        let returned = expectation(description: "newText returned while the cue lookup was still pending")
        let played = sounds.incomingPlayed("the cue played once its lookup was let through")

        let posting = Task {
            await delivery.newText(messageID: messageID)
            returned.fulfill()
        }
        await fulfillment(of: [returned], timeout: 5)
        XCTAssertEqual(sounds.incomingCount, 0, "the cue cannot play before its lookup finished")

        gate.signal()
        await fulfillment(of: [played], timeout: 5)
        await posting.value
        await delivery.incomingSoundSettled()
        XCTAssertEqual(sounds.incomingCount, 1)
    }
}
