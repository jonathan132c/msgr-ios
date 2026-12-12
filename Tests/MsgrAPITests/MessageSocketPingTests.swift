import Foundation
@testable import MsgrAPI
import XCTest

/// MSGR-11.16-IOS: the client ping's pong timeout. A half-open connection (a ping whose pong never comes) is cancelled
/// after `pongTimeout`, so the pending receive returns `.closed` and the loop reconnects; answered pings keep it up.
/// Every wait is on the effect's own signal (an event or a ping), bounded by an expectation timeout.
final class MessageSocketPingTests: XCTestCase {
    /// Every event the socket emitted, in order.
    private actor EventRecorder {
        private(set) var events: [MessageSocketEvent] = []

        func record(_ event: MessageSocketEvent) {
            events.append(event)
        }
    }

    func testAnUnansweredPingEndsTheConnectionAndReconnects() async throws {
        let silent = SilentConnection(answersPings: false)
        let connector = SequenceConnector([
            silent,
            ClosedConnection(code: MessageSocket.replacedCloseCode),
        ])
        let events = EventRecorder()
        let disconnected = expectation(description: "the half-open connection was ended")
        let replaced = expectation(description: "the loop reconnected")
        let socket = try MessageSocket(
            request: URLRequest(url: XCTUnwrap(URL(string: "wss://example.test/v1/websocket"))),
            connector: connector,
            sleep: { _ in },
            jitter: ReconnectBackoff.noJitter,
            pingInterval: .milliseconds(10),
            pongTimeout: .milliseconds(50),
            onEvent: { event in
                await events.record(event)
                switch event {
                case .disconnected: disconnected.fulfill()
                case .replaced: replaced.fulfill()
                case .connected, .unlinked: break
                }
            }
        )

        await socket.start { _ in .ack }
        await fulfillment(of: [disconnected, replaced], timeout: 5, enforceOrder: true)

        XCTAssertTrue(silent.cancelled, "the late pong cancelled the connection")
        XCTAssertEqual(silent.cancelCodes.first, 1000)
        let recorded = await events.events
        XCTAssertEqual(recorded, [.connected, .disconnected, .connected, .replaced])
        await socket.stop()
    }

    func testAnsweredPingsKeepTheConnection() async throws {
        let pings = expectation(description: "three answered pings")
        pings.expectedFulfillmentCount = 3
        pings.assertForOverFulfill = false
        let answering = SilentConnection(answersPings: true) { pings.fulfill() }
        let socket = try MessageSocket(
            request: URLRequest(url: XCTUnwrap(URL(string: "wss://example.test/v1/websocket"))),
            connector: SequenceConnector([answering]),
            sleep: { _ in },
            jitter: ReconnectBackoff.noJitter,
            pingInterval: .milliseconds(10),
            pongTimeout: .milliseconds(200)
        )

        await socket.start { _ in .ack }
        await fulfillment(of: [pings], timeout: 5)

        XCTAssertFalse(answering.cancelled, "an answered ping never ends the connection")
        let state = await socket.state
        XCTAssertEqual(state, .connected)
        await socket.stop()
        XCTAssertTrue(answering.cancelled)
    }
}

/// A connection that never delivers a frame: `receive()` waits until `cancel`, then reports `.closed`. With
/// `answersPings` false, `sendPing()` waits for a pong that never comes (it ends only once the connection is cancelled,
/// like the live URLSession ping); with true, it returns at once after calling `onPing`.
private final class SilentConnection: WebSocketConnection, @unchecked Sendable {
    private let lock = NSLock()
    private let answersPings: Bool
    private let onPing: @Sendable () -> Void
    private var codes: [Int] = []
    private var receivers: [CheckedContinuation<WebSocketFrame, Never>] = []
    private var pingers: [CheckedContinuation<Void, any Error>] = []

    init(answersPings: Bool, onPing: @escaping @Sendable () -> Void = {}) {
        self.answersPings = answersPings
        self.onPing = onPing
    }

    var cancelled: Bool {
        lock.withLock { !codes.isEmpty }
    }

    var cancelCodes: [Int] {
        lock.withLock { codes }
    }

    func receive() async -> WebSocketFrame {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock {
                guard codes.isEmpty else { return true }
                receivers.append(continuation)
                return false
            }
            if resumeNow {
                continuation.resume(returning: .closed(code: nil))
            }
        }
    }

    func send(text _: String) async throws {}

    func sendPing() async throws {
        onPing()
        guard !answersPings else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let failNow = lock.withLock {
                guard codes.isEmpty else { return true }
                pingers.append(continuation)
                return false
            }
            if failNow {
                continuation.resume(throwing: URLError(.cancelled))
            }
        }
    }

    func cancel(code: Int) {
        let (waitingReceivers, waitingPingers) = lock.withLock {
            codes.append(code)
            defer {
                receivers = []
                pingers = []
            }
            return (receivers, pingers)
        }
        waitingReceivers.forEach { $0.resume(returning: .closed(code: nil)) }
        waitingPingers.forEach { $0.resume(throwing: URLError(.cancelled)) }
    }
}

/// Hands out any connections in order; past the end, connecting fails.
private final class SequenceConnector: WebSocketConnecting, @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: [any WebSocketConnection]

    init(_ connections: [any WebSocketConnection]) {
        remaining = connections
    }

    func connect(_: URLRequest) async throws -> any WebSocketConnection {
        let next: (any WebSocketConnection)? = lock.withLock { remaining.isEmpty ? nil : remaining.removeFirst() }
        guard let next else { throw URLError(.cannotConnectToHost) }
        return next
    }
}

/// A connection whose peer has already closed with `code`.
private struct ClosedConnection: WebSocketConnection {
    let code: Int

    func receive() async -> WebSocketFrame {
        .closed(code: code)
    }

    func send(text _: String) async throws {}

    func sendPing() async throws {}

    func cancel(code _: Int) {}
}
