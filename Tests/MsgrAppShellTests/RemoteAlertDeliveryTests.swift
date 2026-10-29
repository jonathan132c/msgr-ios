import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrProtocol
import MsgrStorage
import XCTest

/// The production alert payload drives the real encrypted drain, notification callback and tap parser.
@MainActor
final class RemoteAlertDeliveryTests: XCTestCase {
    private var payload: [AnyHashable: Any] {
        [
            "aps": ["alert": ["title": "msgr", "body": "New message"], "sound": "default", "content-available": 1],
            "msgr.remote-alert": true,
        ]
    }

    func testRemoteAlertDrainsAndAcknowledgesEncryptedTextWithoutPostingADuplicateLocalBanner() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let first = try await fixture.sealedText("First private text")
        let second = try await fixture.sealedText("Second private text")
        try fixture.serve([first])
        try fixture.serve([second])
        let store = MsgrSignalProtocolStore(database: fixture.bob.database, keychain: fixture.bob.keychain)
        let messages = MessageStore(database: fixture.bob.database)
        let client = fixture.bob.server.client
        let credential = fixture.bob.credential
        let notifier = RecordingNotifier()
        let delivery = DeliveryModel(client: client, makeParts: { hooks in
            let processor = EnvelopeProcessor(
                store: store, messages: messages,
                sender: MessageSender(store: store, messages: messages, client: client),
                localAci: credential.aci, localDeviceId: credential.deviceId
            )
            return DeliveryModel.Parts(coordinator: DeliveryCoordinator(
                processor: processor, messages: messages, client: client,
                afterDrain: hooks.afterDrain, onNewText: hooks.onNewText
            ), messages: messages)
        }, notifier: notifier)

        let received = try await delivery.handlePush(presentedRemotely: RemoteMessageAlert.isPresent(in: payload))

        XCTAssertTrue(received)
        XCTAssertTrue(notifier.messageIDs.isEmpty, "iOS already displays the remote alert")
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(first.guid)").count, 1)
        let conversation = try ConversationStore(database: fixture.bob.database)
            .openOrCreateDirectConversation(aci: fixture.aliceAci)
        XCTAssertEqual(
            try messages.snapshot(conversationID: conversation).messages.compactMap(\.body),
            ["First private text"]
        )

        // A later legacy silent wake still owns its local banner; suppression cannot latch after an alert drain.
        let receivedAgain = try await delivery.handlePush()
        XCTAssertTrue(receivedAgain)
        XCTAssertEqual(notifier.messageIDs.count, 1)
    }

    func testGenericAlertTapWaitsForUnlockedTabsThenOpensInboxWithoutProtectedData() throws {
        let tap = try XCTUnwrap(MessageNotificationTap(userInfo: payload))
        let route = NotificationRoute()
        route.receive(messageID: UUID().uuidString)
        route.receive(tap)
        XCTAssertNil(route.pendingMessageID, "a generic alert cannot route into a previously selected conversation")
        XCTAssertNotNil(route.pendingInboxRequest)
        XCTAssertTrue(route.consumeInboxRequest())
        XCTAssertFalse(route.consumeInboxRequest())
        route.receive(tap)
        route.clear()
        XCTAssertNil(route.pendingInboxRequest)
    }

    func testSilentOrUnmarkedPushesCannotSuppressLocalAlertsOrRequestInboxNavigation() {
        for value: [AnyHashable: Any] in [
            ["aps": ["content-available": 1]],
            ["aps": ["content-available": 1], "msgr.remote-alert": true],
            ["aps": ["alert": "New message"]],
        ] {
            XCTAssertFalse(RemoteMessageAlert.isPresent(in: value))
            XCTAssertNil(MessageNotificationTap(userInfo: value))
        }
    }
}
