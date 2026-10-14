import Foundation

/// One thing a websocket connection delivered (MSGR-4.7-IOS).
public enum WebSocketFrame: Equatable, Sendable {
    /// A text frame.
    case text(String)
    /// A binary frame.
    case data(Data)
    /// The connection ended: the peer's close code (4409, 1000, …), or nil when it ended without a close frame (an
    /// abnormal 1006 closure, a dropped network, a cancelled task).
    case closed(code: Int?)
}

/// One open websocket connection. `MessageSocket` drives it; tests script it.
public protocol WebSocketConnection: Sendable {
    /// The next frame, or `.closed` once the connection has ended (it never throws).
    func receive() async -> WebSocketFrame
    /// Sends one text frame.
    func send(text: String) async throws
    /// Sends a ping and waits for its pong. It need not honour task cancellation or time out on its own: the caller
    /// bounds it (`MessageSocket` cancels the connection when the pong is late).
    func sendPing() async throws
    /// Closes the connection with `code` and releases it; a pending `receive()` returns `.closed`.
    func cancel(code: Int)
}

/// Opens websocket connections (the upgrade request carries the device-auth header).
public protocol WebSocketConnecting: Sendable {
    /// Opens a connection and returns once the upgrade has completed; throws when it failed.
    func connect(_ request: URLRequest) async throws -> any WebSocketConnection
}

/// The live connector: one `URLSessionWebSocketTask` per connection, on its own ephemeral `URLSession` whose delegate
/// records the open and the peer's close code. URLSession answers the server's pings itself. Nothing here logs.
public struct URLSessionWebSocketConnector: WebSocketConnecting {
    /// How long a failed `receive()` waits for the delegate's close callback before reading the close code anyway.
    let closeCodeGrace: Duration

    public init(closeCodeGrace: Duration = .seconds(2)) {
        self.closeCodeGrace = closeCodeGrace
    }

    public func connect(_ request: URLRequest) async throws -> any WebSocketConnection {
        let delegate = WebSocketDelegate()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        let task = session.webSocketTask(with: request)
        let connection = URLSessionWebSocketConnection(
            task: task,
            session: session,
            delegate: delegate,
            closeCodeGrace: closeCodeGrace
        )
        do {
            try await withTaskCancellationHandler {
                try await delegate.waitForOpen { task.resume() }
            } onCancel: {
                connection.cancel(code: URLSessionWebSocketTask.CloseCode.goingAway.rawValue)
            }
        } catch {
            connection.cancel(code: URLSessionWebSocketTask.CloseCode.goingAway.rawValue)
            throw error
        }
        return connection
    }
}

/// A live connection over one `URLSessionWebSocketTask`.
final class URLSessionWebSocketConnection: WebSocketConnection {
    private let task: URLSessionWebSocketTask
    private let session: URLSession
    private let delegate: WebSocketDelegate
    private let closeCodeGrace: Duration

    init(task: URLSessionWebSocketTask, session: URLSession, delegate: WebSocketDelegate, closeCodeGrace: Duration) {
        self.task = task
        self.session = session
        self.delegate = delegate
        self.closeCodeGrace = closeCodeGrace
    }

    func receive() async -> WebSocketFrame {
        do {
            switch try await task.receive() {
            case let .string(text):
                return .text(text)
            case let .data(data):
                return .data(data)
            @unknown default:
                return .data(Data())
            }
        } catch {
            // The close frame's code can reach the delegate slightly after the receive fails; wait for the task to
            // end (bounded) so a 4409 is never mistaken for a generic error.
            await delegate.waitForEnd(timeout: closeCodeGrace)
            return .closed(code: delegate.closeCode ?? Self.code(task.closeCode))
        }
    }

    func send(text: String) async throws {
        try await task.send(.string(text))
    }

    func sendPing() async throws {
        try await Self.awaitPong { task.sendPing(pongReceiveHandler: $0) }
    }

    static func awaitPong(_ ping: (@escaping @Sendable ((any Error)?) -> Void) -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let completion = PingCompletion(continuation)
            ping { completion.finish($0) }
        }
    }

    func cancel(code: Int) {
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
        task.cancel(with: closeCode, reason: nil)
        session.finishTasksAndInvalidate()
    }

    /// The task's close code, or nil when none was received.
    private static func code(_ closeCode: URLSessionWebSocketTask.CloseCode) -> Int? {
        closeCode == .invalid ? nil : closeCode.rawValue
    }
}

/// Connection teardown may race a pong callback. Only the first outcome can resume its Swift task.
private final class PingCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, any Error>?

    init(_ continuation: CheckedContinuation<Void, any Error>) {
        self.continuation = continuation
    }

    func finish(_ error: (any Error)?) {
        let waiter = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        if let error {
            waiter?.resume(throwing: error)
        } else {
            waiter?.resume()
        }
    }
}

/// Records one task's open, close code and end, and lets the connection await them.
final class WebSocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var ended = false
    private var endError: (any Error)?
    private var receivedCloseCode: Int?
    private var openWaiter: CheckedContinuation<Void, any Error>?
    private var endWaiters: [CheckedContinuation<Void, Never>] = []

    /// The peer's close code, once its close frame arrived.
    var closeCode: Int? {
        lock.withLock { receivedCloseCode }
    }

    /// Runs `start`, then returns once the upgrade completed or throws once the task failed first.
    func waitForOpen(_ start: () -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let outcome: Result<Void, any Error>? = lock.withLock {
                if opened {
                    return .success(())
                }
                if ended {
                    return .failure(endError ?? URLError(.cannotConnectToHost))
                }
                openWaiter = continuation
                return nil
            }
            if let outcome {
                continuation.resume(with: outcome)
            } else {
                start()
            }
        }
    }

    /// Returns once the task closed or completed, or after `timeout`.
    func waitForEnd(timeout: Duration) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let done: Bool = lock.withLock {
                if ended || receivedCloseCode != nil {
                    return true
                }
                endWaiters.append(continuation)
                return false
            }
            if done {
                continuation.resume()
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.finishEndWaiters()
            }
        }
    }

    func urlSession(
        _: URLSession,
        webSocketTask _: URLSessionWebSocketTask,
        didOpenWithProtocol _: String?
    ) {
        let waiter: CheckedContinuation<Void, any Error>? = lock.withLock {
            opened = true
            defer { openWaiter = nil }
            return openWaiter
        }
        waiter?.resume()
    }

    func urlSession(
        _: URLSession,
        webSocketTask _: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason _: Data?
    ) {
        lock.withLock {
            if closeCode != .invalid {
                receivedCloseCode = closeCode.rawValue
            }
        }
        finishEndWaiters()
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let waiter: CheckedContinuation<Void, any Error>? = lock.withLock {
            ended = true
            endError = error
            defer { openWaiter = nil }
            return opened ? nil : openWaiter
        }
        waiter?.resume(throwing: error ?? URLError(.cannotConnectToHost))
        finishEndWaiters()
    }

    private func finishEndWaiters() {
        let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
            defer { endWaiters = [] }
            return endWaiters
        }
        for waiter in waiters {
            waiter.resume()
        }
    }
}
