import Foundation
import MsgrAPI
@testable import MsgrProtocol
import XCTest

final class DeliveryCoordinatorBackgroundTests: XCTestCase {
    func testGraceCompletionMeansTheRealSocketHasStopped() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let bob = try MessagingFixture.party("bob", in: root)
        let connection = BackgroundSocketConnection()
        let socket = try MessageSocket(
            request: bob.server.client.webSocketRequest(), connector: BackgroundSocketConnector(connection),
            pingInterval: nil
        )
        let coordinator = DeliveryCoordinator(
            processor: bob.processor, messages: bob.messages, client: bob.server.client,
            makeSocket: { _ in socket }
        )
        await coordinator.connect()
        await fulfillment(of: [connection.receiving], timeout: 5)
        let clock = BackgroundGraceClock()
        let finished = expectation(description: "grace returned after socket.stop")
        let elapsed = Locked(false)
        let task = Task {
            let result = await coordinator.enterBackground(sleep: clock.sleep)
            elapsed.mutate { $0 = result }
            finished.fulfill()
        }
        await fulfillment(of: [clock.armed], timeout: 5)
        let running = await socket.state
        XCTAssertNotEqual(running, .stopped)
        clock.advance()
        await fulfillment(of: [finished], timeout: 5)
        await task.value
        let stopped = await socket.state
        XCTAssertTrue(elapsed.value)
        XCTAssertEqual(stopped, .stopped)
        XCTAssertTrue(connection.cancelled)
        await coordinator.disconnect()
    }

    func testCancelledGraceCannotCloseANewerForegroundSocket() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let bob = try MessagingFixture.party("bob", in: root)
        let connection = BackgroundSocketConnection()
        let socket = try MessageSocket(
            request: bob.server.client.webSocketRequest(), connector: BackgroundSocketConnector(connection),
            pingInterval: nil
        )
        let coordinator = DeliveryCoordinator(
            processor: bob.processor, messages: bob.messages, client: bob.server.client, makeSocket: { _ in socket }
        )
        await coordinator.connect()
        await fulfillment(of: [connection.receiving], timeout: 5)
        let clock = BackgroundGraceClock()
        let finished = expectation(description: "cancelled grace returned false")
        let task = Task {
            let elapsed = await coordinator.enterBackground(sleep: clock.sleep)
            XCTAssertFalse(elapsed)
            finished.fulfill()
        }
        await fulfillment(of: [clock.armed], timeout: 5)
        await coordinator.enterForeground()
        clock.advance()
        await fulfillment(of: [finished], timeout: 5)
        await task.value
        XCTAssertFalse(connection.cancelled)
        let state = await socket.state
        XCTAssertNotEqual(state, .stopped)
        await coordinator.disconnect()
    }

    func testCancellingTheOwnersGraceCannotStopTheSocket() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let bob = try MessagingFixture.party("bob", in: root)
        let connection = BackgroundSocketConnection()
        let socket = try MessageSocket(
            request: bob.server.client.webSocketRequest(), connector: BackgroundSocketConnector(connection),
            pingInterval: nil
        )
        let coordinator = DeliveryCoordinator(
            processor: bob.processor, messages: bob.messages, client: bob.server.client, makeSocket: { _ in socket }
        )
        await coordinator.connect()
        await fulfillment(of: [connection.receiving], timeout: 5)
        let clock = BackgroundGraceClock()
        let finished = expectation(description: "the owner's cancelled grace reached its terminal completion")
        let elapsed = Locked(true)
        let task = Task {
            let result = await coordinator.enterBackground(sleep: clock.sleep)
            elapsed.mutate { $0 = result }
            finished.fulfill()
        }
        await fulfillment(of: [clock.armed], timeout: 5)
        // Scene activation cancels its owned task before the coordinator's foreground callback can run.
        task.cancel()
        clock.advance()
        await fulfillment(of: [finished], timeout: 5)
        await task.value
        XCTAssertFalse(elapsed.value)
        XCTAssertFalse(connection.cancelled)
        let state = await socket.state
        XCTAssertNotEqual(state, .stopped)
        await coordinator.disconnect()
    }

    func testExpiredEmptyResponseSkipsPostDrainDatabaseWork() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let bob = try MessagingFixture.party("bob", in: root)
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([], more: false))
        let parked = expectation(description: "the expiring drain reached its held empty GET /messages")
        bob.server.hold(DeliveryFixture.getMessages) { parked.fulfill() }
        defer { bob.server.release(DeliveryFixture.getMessages) }
        let postDrainCalls = Locked(0)
        let coordinator = try DeliveryFixture.coordinator(bob, afterDrain: {
            postDrainCalls.mutate { $0 += 1 }
        })
        let finished = expectation(description: "the expired empty drain reached its terminal result")
        let outcome = Locked<DrainResult?>(nil)
        let task = Task {
            let result = try? await coordinator.drain(budget: .seconds(20))
            outcome.mutate { $0 = result }
            finished.fulfill()
        }
        await fulfillment(of: [parked], timeout: 5)
        await coordinator.stopDrain()
        bob.server.release(DeliveryFixture.getMessages)
        await fulfillment(of: [finished], timeout: 5)
        await task.value
        XCTAssertEqual(outcome.value, DrainResult(newTexts: [], completed: false, storedUnannounced: false))
        XCTAssertEqual(postDrainCalls.value, 0)
        await coordinator.disconnect()
    }
}

private final class BackgroundGraceClock: @unchecked Sendable {
    let armed = XCTestExpectation(description: "the single ten-second grace timer is armed")
    private let lock = NSLock()
    private var pending: CheckedContinuation<Void, Never>?

    func sleep(_ duration: Duration) async throws {
        XCTAssertEqual(duration, .seconds(10))
        await withCheckedContinuation { continuation in
            lock.withLock { pending = continuation }
            armed.fulfill()
        }
    }

    func advance() {
        let continuation = lock.withLock {
            defer { pending = nil }
            return pending
        }
        continuation?.resume()
    }
}

private struct BackgroundSocketConnector: WebSocketConnecting {
    let connection: BackgroundSocketConnection
    init(_ connection: BackgroundSocketConnection) {
        self.connection = connection
    }

    func connect(_: URLRequest) async throws -> any WebSocketConnection {
        connection
    }
}

private final class BackgroundSocketConnection: WebSocketConnection, @unchecked Sendable {
    let receiving = XCTestExpectation(description: "real socket entered its connected receive loop")
    private let lock = NSLock()
    private var closed = false
    private var pending: CheckedContinuation<WebSocketFrame, Never>?
    var cancelled: Bool {
        lock.withLock { closed }
    }

    func receive() async -> WebSocketFrame {
        await withCheckedContinuation { continuation in
            let ended = lock.withLock {
                if closed {
                    return true
                }
                pending = continuation
                return false
            }
            receiving.fulfill()
            if ended {
                continuation.resume(returning: .closed(code: 1000))
            }
        }
    }

    func send(text _: String) async throws {}
    func sendPing() async throws {}
    func cancel(code: Int) {
        let continuation = lock.withLock {
            closed = true
            defer { pending = nil }
            return pending
        }
        continuation?.resume(returning: .closed(code: code))
    }
}
