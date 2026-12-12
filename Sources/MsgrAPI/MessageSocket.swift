import Foundation

/// Where the live-delivery socket is.
public enum MessageSocketState: Equatable, Sendable {
    /// Never started.
    case idle
    /// Opening a connection (or waiting out a backoff before the next attempt).
    case connecting
    /// Connected; frames are being received.
    case connected
    /// The server closed with 4409: another connection for this device took over. Terminal; nothing reconnects.
    case replaced
    /// The server closed with 4403: this device was unlinked (MSGR-32.8-IOS). Terminal; nothing reconnects.
    case unlinked
    /// `stop()` ended it; `start` may run it again.
    case stopped
}

/// What the socket tells its owner.
public enum MessageSocketEvent: Equatable, Sendable {
    /// A connection opened (each reconnect included): the owner drains anything missed with the pull path.
    case connected
    /// A connection ended for a reason that will be retried after a backoff.
    case disconnected
    /// The server closed with 4409 (signed in elsewhere); no further attempt is made.
    case replaced
    /// The server closed with 4403 (this device was unlinked, MSGR-32.8-IOS); no further attempt is made.
    case unlinked
}

/// What the frame handler decided for one envelope.
public enum SocketAckDecision: Equatable, Sendable {
    /// The envelope's processing committed (or it was already processed, or it is poison that was recorded): ack it.
    case ack
    /// A transient failure: do NOT ack, drop the connection and back off, so the server redelivers it.
    case retryLater
}

/// The live-delivery websocket (MSGR-4.7-IOS): `WS /v1/websocket` with the device credential in the upgrade request.
///
/// Invariants:
/// - Frames are handled ONE at a time, in arrival order: each is decoded as an `IncomingEnvelope` (an undecodable frame
///   is ignored) and handed to `handler`, and `{"ack": guid}` is sent ONLY after the handler returned `.ack` — i.e.
///   after the processor's transaction committed. `.retryLater` sends nothing and reconnects after a backoff. Once the
///   ack frame was sent, `afterAck` gets its guid (the owner's post-ack work: attachment downloads, MSGR-5.5-IOS).
/// - Close code 4409 (another connection for this device) is terminal: state `.replaced`, a `.replaced` event, no
///   further attempt. Close code 4403 (this device was unlinked, MSGR-32.8-IOS) is terminal the same way: state
///   `.unlinked`, an `.unlinked` event, no further attempt, and `start` refuses afterwards. Any other close, error or
///   failed connect (a pong timeout included, which is no close code at all) reconnects after
///   `jitter(ReconnectBackoff.delay(afterFailures:))` — 1 s, 2 s, 4 s … 60 s — and a successfully handled frame resets
///   the failure count.
/// - URLSession answers the server's pings; this sends its own every `pingInterval`. A failed ping ends the
///   connection, and so does a ping not answered within `pongTimeout` (a half-open connection whose pong never comes):
///   the pending `receive()` then returns `.closed` and the loop reconnects.
/// - Frames carry acis and ciphertext: nothing here logs.
public actor MessageSocket {
    /// The close code the server uses when another connection for this device replaced this one.
    public static let replacedCloseCode = 4409
    /// The close code the server uses when this device's row was deleted (msgr-server `CLOSE_UNLINKED`: a phone's
    /// `DELETE /v1/devices/:id` or the idle sweep): the unlink notice (MSGR-32.8-IOS).
    public static let unlinkedCloseCode = 4403
    /// The close code this client sends when it ends a connection itself.
    static let normalCloseCode = 1000

    public private(set) var state: MessageSocketState = .idle

    private let request: URLRequest
    private let connector: any WebSocketConnecting
    private let sleep: ReconnectBackoff.Sleeper
    private let jitter: ReconnectBackoff.Jitter
    private let pingInterval: Duration?
    private let pongTimeout: Duration
    private let onEvent: @Sendable (MessageSocketEvent) async -> Void

    private var loop: Task<Void, Never>?
    private var connection: (any WebSocketConnection)?
    private var generation = 0
    private var failures = 0

    /// `request` is `MsgrClient.webSocketRequest()`. `sleep` waits out a reconnect delay (tests record it), `jitter`
    /// spreads it (`ReconnectBackoff.noJitter` in tests); `pingInterval` nil sends no pings of its own; a ping whose
    /// pong has not arrived within `pongTimeout` ends the connection.
    public init(
        request: URLRequest,
        connector: any WebSocketConnecting = URLSessionWebSocketConnector(),
        sleep: @escaping ReconnectBackoff.Sleeper = ReconnectBackoff.taskSleep,
        jitter: @escaping ReconnectBackoff.Jitter = ReconnectBackoff.randomJitter,
        pingInterval: Duration? = .seconds(30),
        pongTimeout: Duration = .seconds(10),
        onEvent: @escaping @Sendable (MessageSocketEvent) async -> Void = { _ in }
    ) {
        self.request = request
        self.connector = connector
        self.sleep = sleep
        self.jitter = jitter
        self.pingInterval = pingInterval
        self.pongTimeout = pongTimeout
        self.onEvent = onEvent
    }

    /// Starts connecting and handling frames with `handler`; `afterAck` is told each guid whose ack frame was sent. A
    /// no-op while running or once replaced.
    public func start(
        handler: @escaping @Sendable (IncomingEnvelope) async -> SocketAckDecision,
        afterAck: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        guard loop == nil, state != .replaced, state != .unlinked else { return }
        generation += 1
        failures = 0
        let current = generation
        state = .connecting
        loop = Task { await self.run(generation: current, handler: handler, afterAck: afterAck) }
    }

    /// Ends the connection and the reconnect loop. `start` may run it again (unless replaced).
    public func stop() {
        generation += 1
        loop?.cancel()
        loop = nil
        connection?.cancel(code: Self.normalCloseCode)
        connection = nil
        if state != .replaced, state != .unlinked {
            state = .stopped
        }
    }

    // MARK: - Loop

    private enum ConnectionEnd {
        case closed(code: Int?)
        case retryLater
    }

    private func run(
        generation current: Int,
        handler: @escaping @Sendable (IncomingEnvelope) async -> SocketAckDecision,
        afterAck: @escaping @Sendable (String) async -> Void
    ) async {
        while isCurrent(current) {
            state = .connecting
            let opened: any WebSocketConnection
            do {
                opened = try await connector.connect(request)
            } catch {
                guard await backOff(current) else { return }
                continue
            }
            guard isCurrent(current) else {
                opened.cancel(code: Self.normalCloseCode)
                return
            }
            connection = opened
            state = .connected
            await onEvent(.connected)
            let pinger = startPinging(opened)
            let end = await receiveFrames(opened, generation: current, handler: handler, afterAck: afterAck)
            pinger?.cancel()
            opened.cancel(code: Self.normalCloseCode)
            guard isCurrent(current) else { return }
            connection = nil
            if case .closed(Self.replacedCloseCode) = end {
                state = .replaced
                loop = nil
                await onEvent(.replaced)
                return
            }
            if case .closed(Self.unlinkedCloseCode) = end {
                state = .unlinked
                loop = nil
                await onEvent(.unlinked)
                return
            }
            await onEvent(.disconnected)
            guard await backOff(current) else { return }
        }
    }

    /// Handles frames until the connection ends or a frame asks for a retry.
    private func receiveFrames(
        _ connection: any WebSocketConnection,
        generation current: Int,
        handler: @Sendable (IncomingEnvelope) async -> SocketAckDecision,
        afterAck: @Sendable (String) async -> Void
    ) async -> ConnectionEnd {
        while isCurrent(current) {
            let payload: Data
            switch await connection.receive() {
            case let .closed(code):
                return .closed(code: code)
            case let .text(text):
                payload = Data(text.utf8)
            case let .data(data):
                payload = data
            }
            guard let envelope = try? MsgrWire.makeDecoder().decode(IncomingEnvelope.self, from: payload) else {
                continue
            }
            guard await handler(envelope) == .ack else { return .retryLater }
            guard isCurrent(current) else { return .closed(code: nil) }
            do {
                try await connection.send(text: Self.ackFrame(guid: envelope.guid))
            } catch {
                return .closed(code: nil)
            }
            failures = 0
            await afterAck(envelope.guid)
        }
        return .closed(code: nil)
    }

    /// Counts one failure and sleeps its (jittered) delay; false when the loop should end instead.
    private func backOff(_ current: Int) async -> Bool {
        guard isCurrent(current) else { return false }
        failures += 1
        state = .connecting
        do {
            try await sleep(jitter(ReconnectBackoff.delay(afterFailures: failures)))
        } catch {
            return false
        }
        return isCurrent(current)
    }

    private func startPinging(_ connection: any WebSocketConnection) -> Task<Void, Never>? {
        guard let pingInterval else { return nil }
        let pongTimeout = pongTimeout
        return Task {
            while !Task.isCancelled {
                var watchdog: Task<Void, any Error>?
                do {
                    try await Task.sleep(for: pingInterval)
                    // `sendPing` cannot be cancelled (the live one waits on URLSession's pong callback), so a racing
                    // timeout cancels the CONNECTION instead: the pending receive returns `.closed` and reconnects.
                    watchdog = Task {
                        try await Task.sleep(for: pongTimeout)
                        connection.cancel(code: Self.normalCloseCode)
                    }
                    try await connection.sendPing()
                    watchdog?.cancel()
                } catch {
                    watchdog?.cancel()
                    if !Task.isCancelled {
                        // A failed ping ends the connection; the pending receive returns `.closed` and reconnects.
                        connection.cancel(code: Self.normalCloseCode)
                    }
                    return
                }
            }
        }
    }

    private func isCurrent(_ current: Int) -> Bool {
        current == generation && !Task.isCancelled
    }

    /// `{"ack":"<guid>"}`.
    static func ackFrame(guid: String) -> String {
        guard let data = try? MsgrWire.makeEncoder().encode(SocketAck(ack: guid)),
              let text = String(data: data, encoding: .utf8)
        else {
            // A one-string struct always encodes; this is unreachable in practice.
            preconditionFailure("SocketAck failed to encode")
        }
        return text
    }
}
