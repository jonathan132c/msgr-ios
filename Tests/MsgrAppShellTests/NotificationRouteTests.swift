import Foundation
@testable import MsgrAppShell
import MsgrStorage
import XCTest

@MainActor
final class NotificationRouteTests: XCTestCase {
    func testTapResolvesExistingConversationWithoutDuplicatingMessage() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let messages = MessageStore(database: fixture.database)
        let peer = UUID().uuidString.lowercased()
        let guid = UUID().uuidString
        guard case let .storedText(message, conversation) = try messages.apply(
            .text(timestamp: 1, body: "private message", quote: nil),
            guid: guid, sourceAci: peer, sourceDeviceId: 1, receivedAt: 1
        ) else { return XCTFail("message was not stored") }
        let route = NotificationRoute()
        route.receive(messageID: message)
        let resolved = await route.resolve { try messages.notificationConversation(messageID: $0) }
        XCTAssertEqual(resolved, conversation)
        XCTAssertNil(route.pendingMessageID)
        XCTAssertEqual(try messages.snapshot(conversationID: conversation).messages.count, 1)
        XCTAssertEqual(try messages.apply(
            .text(timestamp: 1, body: "private message", quote: nil),
            guid: guid, sourceAci: peer, sourceDeviceId: 1, receivedAt: 1
        ), .duplicate)
    }

    func testUnknownMessageCannotCreateConversationAndInvalidMetadataIsIgnored() async {
        let route = NotificationRoute()
        route.receive(messageID: "not a local message UUID")
        XCTAssertNil(route.pendingMessageID)
        route.receive(messageID: UUID().uuidString)
        let result = await route.resolve { _ in nil }
        XCTAssertNil(result)
        XCTAssertNil(route.pendingMessageID)
    }

    func testUnavailableDatabaseKeepsTapForUnlock() async {
        let route = NotificationRoute()
        let message = UUID().uuidString.lowercased()
        route.receive(messageID: message)
        let unavailable = await route.resolve { _ in throw MsgrStorageError.keychainUnavailable }
        XCTAssertNil(unavailable)
        XCTAssertEqual(route.pendingMessageID, message)
        let unlocked = await route.resolve { _ in "existing-conversation" }
        XCTAssertEqual(unlocked, "existing-conversation")
        XCTAssertNil(route.pendingMessageID)
    }

    func testCancelledResolutionCannotNavigateThroughAppLock() async {
        let route = NotificationRoute()
        let message = UUID().uuidString.lowercased()
        route.receive(messageID: message)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await route.resolve { _ in "existing-conversation" }
        }
        let resolved = await task.value
        XCTAssertNil(resolved)
        XCTAssertEqual(route.pendingMessageID, message)
        route.clear()
        XCTAssertNil(route.pendingMessageID)
    }
}
