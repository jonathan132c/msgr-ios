import Foundation
import Network

/// An in-process WebSocket server on 127.0.0.1 (Network.framework `NWListener` + `NWProtocolWebSocket`), so
/// `MessageSocket` is proven over a real `URLSessionWebSocketTask` without a network. Loopback is exempt from ATS.
///
/// Each accepted connection is handed to `onConnect` once its upgrade completed; the test scripts it (send text frames,
/// close with a code, drop it abruptly). Every received text frame goes to `onText` on the server's queue, so a test
/// can inspect state synchronously at the moment an ack arrives. Connection attempts, upgrade `Authorization` headers
/// and received text frames are recorded. Pings are answered automatically. Tests wait on the callbacks (fulfilling
/// expectations), never on sleeps.
///
/// Test targets cannot share sources: MsgrProtocolTests carries an identical copy (the RouteStubURLProtocol precedent).
final class FakeWebSocketServer: @unchecked Sendable {
    /// One accepted, upgraded connection.
    final class Connection: @unchecked Sendable {
        /// 0 for the first connection the server accepted, then 1, 2, …
        let index: Int
        private let connection: NWConnection

        init(index: Int, connection: NWConnection) {
            self.index = index
            self.connection = connection
        }

        /// Sends one text frame.
        func send(text: String) {
            let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
            let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
            connection.send(content: Data(text.utf8), contentContext: context, completion: .idempotent)
        }

        /// Sends a close frame with the application-defined `code` (4000-4999, e.g. 4409), then ends the connection.
        func close(code: UInt16) {
            let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
            metadata.closeCode = .privateCode(code)
            let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
            let connection = connection
            let sent = NWConnection.SendCompletion.contentProcessed { _ in connection.cancel() }
            connection.send(content: nil, contentContext: context, isComplete: true, completion: sent)
        }

        /// Drops the connection without a close frame: the client sees an abnormal (1006) closure.
        func drop() {
            connection.forceCancel()
        }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "msgr.tests.fake-websocket-server")
    private let lock = NSLock()
    private let onConnect: @Sendable (Connection) -> Void
    private let onText: @Sendable (Connection, String) -> Void
    private var attemptTimes: [Date] = []
    private let headerLog = HeaderLog()
    private var texts: [String] = []
    private var live: [NWConnection] = []

    /// `onConnect` scripts each upgraded connection; `onText` sees every text frame the client sends.
    init(
        onConnect: @escaping @Sendable (Connection) -> Void,
        onText: @escaping @Sendable (Connection, String) -> Void = { _, _ in }
    ) throws {
        self.onConnect = onConnect
        self.onText = onText
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        // Set before the parameters are handed to the listener, which copies them.
        let headerLog = headerLog
        options.setClientRequestHandler(queue) { _, headers in
            headerLog.append(headers.first { $0.name.lowercased() == "authorization" }?.value)
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    deinit {
        listener.cancel()
    }

    /// Starts listening and returns the `http://127.0.0.1:<port>` base URL once the listener is ready.
    func start() async throws -> URL {
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard let port = self?.listener.port?.rawValue else { return }
                    once.run { continuation.resume(returning: port) }
                case let .failed(error):
                    once.run { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        guard let url = URL(string: "http://127.0.0.1:\(port)") else { throw URLError(.badURL) }
        return url
    }

    /// Stops listening and drops every open connection.
    func stop() {
        listener.cancel()
        let open = lock.withLock { live }
        for connection in open {
            connection.forceCancel()
        }
    }

    /// When each connection attempt (a TCP accept) arrived, in order.
    var attempts: [Date] {
        lock.withLock { attemptTimes }
    }

    /// The `Authorization` header of each upgrade request, in order.
    var authorizations: [String?] {
        headerLog.values
    }

    /// Every text frame received, in order.
    var receivedTexts: [String] {
        lock.withLock { texts }
    }

    private func accept(_ connection: NWConnection) {
        let index: Int = lock.withLock {
            attemptTimes.append(Date())
            live.append(connection)
            return attemptTimes.count - 1
        }
        let scripted = Connection(index: index, connection: connection)
        let once = Once()
        connection.stateUpdateHandler = { [weak self] state in
            guard case .ready = state else { return }
            once.run {
                self?.receive(on: connection, scripted: scripted)
                self?.onConnect(scripted)
            }
        }
        connection.start(queue: queue)
    }

    private func receive(on connection: NWConnection, scripted: Connection) {
        connection.receiveMessage { [weak self] content, context, _, error in
            guard let self else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata
            if metadata?.opcode == .text, let content, let text = String(data: content, encoding: .utf8) {
                lock.withLock { texts.append(text) }
                onText(scripted, text)
            }
            if error == nil, metadata?.opcode != .close {
                receive(on: connection, scripted: scripted)
            }
        }
    }
}

/// The upgrade requests' `Authorization` headers, appended from the server's queue.
private final class HeaderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String?] = []

    var values: [String?] {
        lock.withLock { recorded }
    }

    func append(_ value: String?) {
        lock.withLock { recorded.append(value) }
    }
}

/// Runs a closure at most once, from any thread.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        let first: Bool = lock.withLock {
            defer { done = true }
            return !done
        }
        if first {
            body()
        }
    }
}
