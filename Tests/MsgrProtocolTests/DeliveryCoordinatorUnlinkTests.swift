import Foundation
import MsgrAPI
@testable import MsgrProtocol
import XCTest

/// MSGR-32.8-IOS: the socket's 4403 close (this device was unlinked) reaches the coordinator's `onUnlinked` exactly
/// once and is terminal — the coordinator stays disconnected and `connect` refuses — while the 4409 close keeps its own
/// callback and never reads as an unlink.
final class DeliveryCoordinatorUnlinkTests: XCTestCase {
    /// A connector whose every connection ends at once with `code`.
    private final class ClosingConnector: WebSocketConnecting, @unchecked Sendable {
        private let connects = Locked(0)
        private let code: Int

        init(code: Int) {
            self.code = code
        }

        var connectCount: Int {
            connects.value
        }

        func connect(_: URLRequest) async throws -> any WebSocketConnection {
            connects.mutate { $0 += 1 }
            return ClosingConnection(code: code)
        }
    }

    private struct ClosingConnection: WebSocketConnection {
        let code: Int

        func receive() async -> WebSocketFrame {
            .closed(code: code)
        }

        func send(text _: String) async throws {}
        func sendPing() async throws {}
        func cancel(code _: Int) {}
    }

    func testClose4403CallsOnUnlinkedOnceAndIsTerminal() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let bob = try MessagingFixture.party("bob", in: root)
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([], more: false))
        let connector = ClosingConnector(code: MessageSocket.unlinkedCloseCode)
        let unlinked = expectation(description: "onUnlinked")
        let drained = expectation(description: "the connect's drain finished")
        drained.assertForOverFulfill = false
        let notices = Locked(0)
        let replaced = Locked(0)
        let coordinator = DeliveryCoordinator(
            processor: bob.processor,
            messages: bob.messages,
            client: bob.server.client,
            makeSocket: { onEvent in
                // The coordinator's own handler is the socket's event sink (the production factory does the same).
                MessageSocket(
                    request: (try? bob.server.client.webSocketRequest()) ?? URLRequest(url: URL(fileURLWithPath: "/")),
                    connector: connector, sleep: { _ in }, jitter: ReconnectBackoff.noJitter,
                    pingInterval: nil, onEvent: onEvent
                )
            },
            afterDrain: { drained.fulfill() },
            onReplaced: { replaced.mutate { $0 += 1 } },
            onUnlinked: {
                notices.mutate { $0 += 1 }
                unlinked.fulfill()
            }
        )

        await coordinator.connect()
        // The socket's `.connected` starts an unstructured drain over bob's store: wait for it to finish, join any
        // tail of it, and stop the socket before `defer` deletes the directory (an orphaned drain crashed xctest).
        await fulfillment(of: [unlinked, drained], timeout: 10)
        _ = try? await coordinator.drain()

        let isUnlinked = await coordinator.isUnlinked
        let isReplaced = await coordinator.isReplaced
        XCTAssertTrue(isUnlinked)
        XCTAssertFalse(isReplaced)
        XCTAssertEqual(notices.value, 1)
        XCTAssertEqual(replaced.value, 0)
        XCTAssertEqual(connector.connectCount, 1, "no reconnect after the notice")

        await coordinator.connect()
        await coordinator.enterForeground()
        XCTAssertEqual(connector.connectCount, 1, "an unlinked coordinator never connects again")
        XCTAssertEqual(notices.value, 1)
        await coordinator.disconnect()
    }

    func testClose4409IsNeverTheUnlinkNotice() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let bob = try MessagingFixture.party("bob", in: root)
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([], more: false))
        let connector = ClosingConnector(code: MessageSocket.replacedCloseCode)
        let replaced = expectation(description: "onReplaced")
        let drained = expectation(description: "the connect's drain finished")
        drained.assertForOverFulfill = false
        let notices = Locked(0)
        let coordinator = DeliveryCoordinator(
            processor: bob.processor,
            messages: bob.messages,
            client: bob.server.client,
            makeSocket: { onEvent in
                MessageSocket(
                    request: (try? bob.server.client.webSocketRequest()) ?? URLRequest(url: URL(fileURLWithPath: "/")),
                    connector: connector, sleep: { _ in }, jitter: ReconnectBackoff.noJitter,
                    pingInterval: nil, onEvent: onEvent
                )
            },
            afterDrain: { drained.fulfill() },
            onReplaced: { replaced.fulfill() },
            onUnlinked: { notices.mutate { $0 += 1 } }
        )

        await coordinator.connect()
        await fulfillment(of: [replaced, drained], timeout: 10)
        _ = try? await coordinator.drain()

        let isUnlinked = await coordinator.isUnlinked
        let isReplaced = await coordinator.isReplaced
        XCTAssertTrue(isReplaced)
        XCTAssertFalse(isUnlinked)
        XCTAssertEqual(notices.value, 0, "4409 (signed in elsewhere) must never erase the device")
        await coordinator.disconnect()
    }
}
