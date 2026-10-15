import Foundation
@testable import MsgrAPI
import XCTest

/// MSGR-4.7-IOS: the live-delivery websocket over a real `URLSessionWebSocketTask` against the in-process
/// `FakeWebSocketServer`, plus scripted-connection cases for the failure-count reset and `.retryLater`. Reconnect
/// delays go through a recording sleeper that returns at once (`ReconnectBackoff.noJitter`), so no test waits out a
/// backoff.
final class MessageSocketTests: XCTestCase {
    private let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")
    private var server: FakeWebSocketServer?

    override func tearDown() {
        server?.stop()
        server = nil
        super.tearDown()
    }

    // MARK: - Fixtures

    /// Every delay the socket slept, in order; returns at once.
    private actor DelayRecorder {
        private(set) var delays: [Duration] = []

        func record(_ delay: Duration) {
            delays.append(delay)
        }
    }

    /// Every event the socket emitted, in order.
    private actor EventRecorder {
        private(set) var events: [MessageSocketEvent] = []

        func record(_ event: MessageSocketEvent) {
            events.append(event)
        }
    }

    /// Every `afterAck` call: the guid and what the connection had sent by then.
    private actor AfterAckRecorder {
        private(set) var calls: [(guid: String, sent: [String])] = []

        func record(_ guid: String, sent: [String]) {
            calls.append((guid, sent))
        }
    }

    private static func envelope(_ guid: String, timestamp: Int64 = 1) -> IncomingEnvelope {
        IncomingEnvelope(
            guid: guid,
            type: "ciphertext",
            sourceAci: "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f",
            sourceDeviceId: 1,
            timestamp: timestamp,
            content: Data([1, 2, 3])
        )
    }

    private static func frame(_ envelope: IncomingEnvelope) throws -> String {
        try XCTUnwrap(String(data: MsgrWire.makeEncoder().encode(envelope), encoding: .utf8))
    }

    private static func ackedGuid(_ text: String) -> String? {
        try? MsgrWire.makeDecoder().decode(SocketAck.self, from: Data(text.utf8)).ack
    }

    private func startServer(
        onConnect: @escaping @Sendable (FakeWebSocketServer.Connection) -> Void,
        onText: @escaping @Sendable (FakeWebSocketServer.Connection, String) -> Void = { _, _ in }
    ) async throws -> URLRequest {
        let server = try FakeWebSocketServer(onConnect: onConnect, onText: onText)
        self.server = server
        let base = try await server.start()
        return try MsgrClient(baseURL: base, credential: credential).webSocketRequest()
    }

    // MARK: - AC1: acks in order, each only after the handler returned

    func testThreeFramesAreAckedInOrderEachOnlyAfterItsHandlerReturned() async throws {
        let guids = ["g-1", "g-2", "g-3"]
        let frames = try guids.map { try Self.frame(Self.envelope($0)) }
        let acked = expectation(description: "three acks")
        acked.expectedFulfillmentCount = 3
        let request = try await startServer(
            onConnect: { connection in frames.forEach { connection.send(text: $0) } },
            onText: { _, text in
                if Self.ackedGuid(text) != nil {
                    acked.fulfill()
                }
            }
        )
        let firstHandled = expectation(description: "the first frame reached the handler")
        let (release, releaseContinuation) = AsyncStream<Void>.makeStream()
        let socket = MessageSocket(request: request, pingInterval: nil)

        await socket.start { envelope in
            if envelope.guid == "g-1" {
                firstHandled.fulfill()
                // Parked until the test has looked at the server: the ack cannot have been sent yet.
                for await _ in release {
                    break
                }
            }
            return .ack
        }
        await fulfillment(of: [firstHandled], timeout: 10)
        XCTAssertEqual(server?.receivedTexts, [], "an ack was sent before the handler returned")
        releaseContinuation.yield()
        await fulfillment(of: [acked], timeout: 10)

        XCTAssertEqual(server?.receivedTexts.compactMap(Self.ackedGuid), guids)
        XCTAssertEqual(server?.receivedTexts.first, #"{"ack":"g-1"}"#)
        XCTAssertEqual(server?.authorizations, ["Basic QS4xOnA="], "the upgrade carries the device Basic credential")
        let state = await socket.state
        XCTAssertEqual(state, .connected)
        await socket.stop()
        let stopped = await socket.state
        XCTAssertEqual(stopped, .stopped)
    }

    // MARK: - AC2: 1 s, 2 s, 4 s after three abnormal closes, nothing after 4409

    func testReconnectsAt1_2_4SecondsAfterAbnormalClosesThenStopsOn4409() async throws {
        let fifthAttempt = expectation(description: "a fifth connection attempt")
        fifthAttempt.isInverted = true
        let request = try await startServer(onConnect: { connection in
            switch connection.index {
            case 0 ..< 3: connection.drop()
            case 3: connection.close(code: 4409)
            default: fifthAttempt.fulfill()
            }
        })
        let delays = DelayRecorder()
        let events = EventRecorder()
        let replaced = expectation(description: "replaced")
        let socket = MessageSocket(
            request: request,
            sleep: { await delays.record($0) },
            jitter: ReconnectBackoff.noJitter,
            pingInterval: nil,
            onEvent: { event in
                await events.record(event)
                if event == .replaced {
                    replaced.fulfill()
                }
            }
        )

        await socket.start { _ in .ack }
        await fulfillment(of: [replaced], timeout: 20)
        // Bounded proof of absence: no fifth attempt arrives (the loop has returned).
        await fulfillment(of: [fifthAttempt], timeout: 1)

        let slept = await delays.delays
        XCTAssertEqual(slept, [.seconds(1), .seconds(2), .seconds(4)])
        XCTAssertEqual(server?.attempts.count, 4)
        let state = await socket.state
        XCTAssertEqual(state, .replaced)
        let recorded = await events.events
        XCTAssertEqual(recorded.last, .replaced)
        XCTAssertEqual(recorded.filter { $0 == .replaced }.count, 1)
        await socket.start { _ in .ack }
        let afterRestart = await socket.state
        XCTAssertEqual(afterRestart, .replaced, "a replaced socket never starts again")
    }

    // MARK: - Scripted connections

    func testAHandledFrameResetsTheFailureCount() async throws {
        let frame = try Self.frame(Self.envelope("g-1"))
        let connector = ScriptedConnector([
            ScriptedConnection([.closed(code: nil)]),
            ScriptedConnection([.closed(code: 1011)]),
            ScriptedConnection([.text(frame), .closed(code: nil)]),
            ScriptedConnection([.closed(code: MessageSocket.replacedCloseCode)]),
        ])
        let delays = DelayRecorder()
        let replaced = expectation(description: "replaced")
        let socket = try MessageSocket(
            request: URLRequest(url: XCTUnwrap(URL(string: "wss://example.test/v1/websocket"))),
            connector: connector,
            sleep: { await delays.record($0) },
            jitter: ReconnectBackoff.noJitter,
            pingInterval: nil,
            onEvent: {
                if $0 == .replaced {
                    replaced.fulfill()
                }
            }
        )

        await socket.start { _ in .ack }
        await fulfillment(of: [replaced], timeout: 10)

        let slept = await delays.delays
        XCTAssertEqual(slept, [.seconds(1), .seconds(2), .seconds(1)], "the handled frame reset the count")
        XCTAssertEqual(connector.connections[2].sent, [#"{"ack":"g-1"}"#])
    }

    func testRetryLaterSendsNoAckAndReconnectsAfterABackoff() async throws {
        let frame = try Self.frame(Self.envelope("g-1"))
        let first = ScriptedConnection([.text(frame), .text(frame)])
        let connector = ScriptedConnector([
            first,
            ScriptedConnection([.closed(code: MessageSocket.replacedCloseCode)]),
        ])
        let delays = DelayRecorder()
        let replaced = expectation(description: "replaced")
        let socket = try MessageSocket(
            request: URLRequest(url: XCTUnwrap(URL(string: "wss://example.test/v1/websocket"))),
            connector: connector,
            sleep: { await delays.record($0) },
            jitter: ReconnectBackoff.noJitter,
            pingInterval: nil,
            onEvent: {
                if $0 == .replaced {
                    replaced.fulfill()
                }
            }
        )

        await socket.start { _ in .retryLater }
        await fulfillment(of: [replaced], timeout: 10)

        XCTAssertEqual(first.sent, [], "a retryLater frame is never acked")
        XCTAssertTrue(first.cancelled, "the connection is dropped so the server redelivers")
        XCTAssertEqual(first.remaining, 1, "frames after a retryLater are not handled on that connection")
        let slept = await delays.delays
        XCTAssertEqual(slept, [.seconds(1)])
    }

    func testAnUndecodableFrameIsIgnoredAndTheNextIsHandled() async throws {
        let frame = try Self.frame(Self.envelope("g-2"))
        let connection = ScriptedConnection([.text("not json"), .data(Data([0xFF])), .text(frame)])
        let connector = ScriptedConnector([
            connection,
            ScriptedConnection([.closed(code: MessageSocket.replacedCloseCode)]),
        ])
        let replaced = expectation(description: "replaced")
        let socket = try MessageSocket(
            request: URLRequest(url: XCTUnwrap(URL(string: "wss://example.test/v1/websocket"))),
            connector: connector,
            sleep: { _ in },
            jitter: ReconnectBackoff.noJitter,
            pingInterval: nil,
            onEvent: {
                if $0 == .replaced {
                    replaced.fulfill()
                }
            }
        )

        await socket.start { _ in .ack }
        await fulfillment(of: [replaced], timeout: 10)

        XCTAssertEqual(connection.sent, [#"{"ack":"g-2"}"#])
    }

    func testAfterAckRunsOnlyOnceTheAckFrameWasSentAndNeverForARetry() async throws {
        let acked = try Self.frame(Self.envelope("g-1"))
        let retried = try Self.frame(Self.envelope("g-2"))
        let connection = ScriptedConnection([.text(acked), .text(retried)])
        let connector = ScriptedConnector([
            connection,
            ScriptedConnection([.closed(code: MessageSocket.replacedCloseCode)]),
        ])
        let replaced = expectation(description: "replaced")
        let socket = try MessageSocket(
            request: URLRequest(url: XCTUnwrap(URL(string: "wss://example.test/v1/websocket"))),
            connector: connector,
            sleep: { _ in },
            jitter: ReconnectBackoff.noJitter,
            pingInterval: nil,
            onEvent: {
                if $0 == .replaced {
                    replaced.fulfill()
                }
            }
        )
        let afterAcks = AfterAckRecorder()

        await socket.start(
            handler: { $0.guid == "g-1" ? .ack : .retryLater },
            afterAck: { guid in await afterAcks.record(guid, sent: connection.sent) }
        )
        await fulfillment(of: [replaced], timeout: 10)

        let calls = await afterAcks.calls
        XCTAssertEqual(calls.map(\.guid), ["g-1"], "a frame that was not acked ran afterAck")
        XCTAssertEqual(calls.first?.sent, [#"{"ack":"g-1"}"#], "afterAck ran before the ack frame was sent")
    }
}

/// A connection that plays back `frames`, then reports an abnormal close; records what was sent.
private final class ScriptedConnection: WebSocketConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [WebSocketFrame]
    private var sentTexts: [String] = []
    private var wasCancelled = false

    init(_ frames: [WebSocketFrame]) {
        self.frames = frames
    }

    var sent: [String] {
        lock.withLock { sentTexts }
    }

    var cancelled: Bool {
        lock.withLock { wasCancelled }
    }

    var remaining: Int {
        lock.withLock { frames.count }
    }

    func receive() async -> WebSocketFrame {
        lock.withLock { frames.isEmpty || wasCancelled ? .closed(code: nil) : frames.removeFirst() }
    }

    func send(text: String) async throws {
        lock.withLock { sentTexts.append(text) }
    }

    func sendPing() async throws {}

    func cancel(code _: Int) {
        lock.withLock { wasCancelled = true }
    }
}

/// Hands out the scripted connections in order; past the end, connecting fails.
private final class ScriptedConnector: WebSocketConnecting, @unchecked Sendable {
    let connections: [ScriptedConnection]
    private let lock = NSLock()
    private var next = 0

    init(_ connections: [ScriptedConnection]) {
        self.connections = connections
    }

    func connect(_: URLRequest) async throws -> any WebSocketConnection {
        let index = lock.withLock {
            defer { next += 1 }
            return next
        }
        guard index < connections.count else { throw URLError(.cannotConnectToHost) }
        return connections[index]
    }
}
