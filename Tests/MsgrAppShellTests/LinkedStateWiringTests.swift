import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.4-IOS: the signal, not just the handler — live delivery's processor must hand an own device's
/// `snapshotRequest` to a `LinkedStateSnapshotCoordinator`. The handler seam is optional (nil in a UI-test launch), so
/// an uninstalled one would silently record and ack every request with nothing ever sent; this pins the wiring.
final class LinkedStateWiringTests: XCTestCase {
    func testLiveDeliveryHandsLinkedStateRequestsToTheProducer() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let environment = AppEnvironment(
            baseURL: fixture.server.client.baseURL,
            keychain: fixture.keychain,
            database: fixture.launch,
            preferences: PrivacyPreferencesCache(database: fixture.launch),
            profiles: ProfileHub(database: fixture.launch, baseURL: fixture.server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
        let hooks = DeliveryModel.Hooks(afterDrain: {}, onNewText: { _ in }, onReplaced: {}, onAttachmentAcked: {})

        let parts = try environment.makeDeliveryParts(
            hooks: hooks,
            client: fixture.server.client,
            credential: fixture.credential
        )
        let handler = await parts.coordinator.processor.snapshotHandler

        XCTAssertNotNil(handler as? LinkedStateSnapshotCoordinator, "live delivery drops linked-state requests")
    }
}
