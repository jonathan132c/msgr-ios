import Foundation
import MsgrAPI
import MsgrNotificationService
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-4.21-IOS: the App Group's delivery lock covers only the duplicate check, decrypt and commit — never the
/// delivery receipt's network send — so the other process is not kept waiting for an HTTP round trip (and a suspended
/// app is not left holding a shared-container lock across one).
@MainActor
final class ExtensionDeliveryLockTests: XCTestCase {
    /// The extension's delivery receipt is parked at the relay: the app's side of the lock is free meanwhile, and the
    /// rewrite still arrives once the receipt completes.
    func testTheDeliveryLockIsFreeWhileTheDeliveryReceiptIsInFlight() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        _ = try harness.titleConversation("Mara")
        let envelope = try await fixture.sealedText("Receipt outside the lock")
        try fixture.serve([envelope])
        let receiptRoute = "PUT /v1/messages/\(fixture.aliceAci)"
        let parked = expectation(description: "the delivery receipt reached the relay")
        fixture.bob.server.hold(receiptRoute) { parked.fulfill() }
        let core = NotificationServiceCore(environment: harness.environment)
        let delivered = DeliveredContent()
        let handed = expectation(description: "the extension handed back its content")

        core.didReceive(NotificationServiceHarness.request()) { content in
            delivered.set(content)
            handed.fulfill()
        }
        await fulfillment(of: [parked], timeout: 30)
        let appLock = harness.appSideLock
        let acquired = await appLock.acquire(timeout: .milliseconds(500))
        appLock.release()
        fixture.bob.server.release(receiptRoute)
        await fulfillment(of: [handed], timeout: 30)

        XCTAssertTrue(acquired, "the delivery lock must be released before the receipt goes over the network")
        XCTAssertEqual(delivered.contents.count, 1)
        XCTAssertEqual(delivered.contents.first?.body, "Receipt outside the lock")
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1)
    }
}
