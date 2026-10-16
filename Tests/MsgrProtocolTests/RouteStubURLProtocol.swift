import Foundation
import MsgrAPI

/// A canned HTTP response for one stubbed route.
struct RouteResponse {
    var status: Int
    var body: Data = .init(#"{}"#.utf8)
    var headers: [String: String] = [:]
    /// When set, the request fails with `URLError(.notConnectedToInternet)` instead of answering (still recorded).
    var failsInTransport = false

    /// A request that never gets an HTTP response.
    static let transportFailure = RouteResponse(status: 0, failsInTransport: true)

    static func json(_ status: Int, _ json: String) -> RouteResponse {
        RouteResponse(status: status, body: Data(json.utf8))
    }
}

/// A copy of MsgrRegistrationTests' stub (test targets cannot share sources), plus `makeServer(credential:)`.
///
/// Answers a stubbed `URLSession` per route — host plus "METHOD /path" — from a FIFO queue, so one test can script
/// "423 then 200" on `POST /v1/registration`. The last queued response for a route repeats once the queue drains to
/// it. Each test registers under its own random host, so suites stay independent under parallel XCTest. Every
/// request (body drained from its stream) is recorded before its response is delivered, so it is in place by the time
/// the client's `await` returns — no sleeping. A request for an unscripted route fails with `.cannotFindHost`.
final class RouteStubURLProtocol: URLProtocol {
    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var queues: [String: [RouteResponse]] = [:]
        private var captured: [String: [URLRequest]] = [:]
        private var holds: [String: @Sendable () -> Void] = [:]
        private var parked: [String: @Sendable () -> Void] = [:]

        func enqueue(_ responses: [RouteResponse], key: String) {
            lock.withLock { queues[key, default: []].append(contentsOf: responses) }
        }

        func replace(_ responses: [RouteResponse], key: String) {
            lock.withLock { queues[key] = responses }
        }

        func record(_ request: URLRequest, host: String, key: String) -> RouteResponse? {
            lock.withLock {
                captured[host, default: []].append(request)
                guard var queue = queues[key], let first = queue.first else { return nil }
                if queue.count > 1 {
                    queue.removeFirst()
                    queues[key] = queue
                }
                return first
            }
        }

        func requests(host: String) -> [URLRequest] {
            lock.withLock { captured[host] ?? [] }
        }

        func hold(key: String, arrived: @escaping @Sendable () -> Void) {
            lock.withLock { holds[key] = arrived }
        }

        /// Parks `deliver` when `key` is held (once) and signals the arrival; false when the route is not held.
        func park(key: String, deliver: @escaping @Sendable () -> Void) -> Bool {
            let arrived: (@Sendable () -> Void)? = lock.withLock {
                guard let arrived = holds.removeValue(forKey: key) else { return nil }
                parked[key] = deliver
                return arrived
            }
            arrived?()
            return arrived != nil
        }

        func release(key: String) {
            let deliver = lock.withLock { parked.removeValue(forKey: key) }
            deliver?()
        }
    }

    private static let registry = Registry()

    /// One stubbed server: a random host and a client routed through this stub.
    struct Server {
        let host: String
        let client: MsgrClient
        /// The stubbed session itself, for transports that take absolute URLs on this host (presigned object URLs).
        let session: URLSession

        /// Queues `responses` (in order) for `route`, e.g. `"POST /v1/registration"`.
        func on(_ route: String, _ responses: RouteResponse...) {
            RouteStubURLProtocol.registry.enqueue(responses, key: host + " " + route)
        }

        /// Drops whatever is still queued for `route` and queues `responses` instead (a later phase of a test).
        func replace(_ route: String, _ responses: RouteResponse...) {
            RouteStubURLProtocol.registry.replace(responses, key: host + " " + route)
        }

        /// Holds the next request for `route` unanswered until `release(route)`; `arrived` runs once it is parked, so a
        /// test waits on that signal (an expectation with a timeout), never a sleep.
        func hold(_ route: String, arrived: @escaping @Sendable () -> Void) {
            RouteStubURLProtocol.registry.hold(key: host + " " + route, arrived: arrived)
        }

        /// Answers the held request for `route` with its scripted response.
        func release(_ route: String) {
            RouteStubURLProtocol.registry.release(key: host + " " + route)
        }

        /// Every request the server saw, in arrival order.
        var requests: [URLRequest] {
            RouteStubURLProtocol.registry.requests(host: host)
        }

        /// The requests for one route ("METHOD /path"), in arrival order.
        func requests(_ route: String) -> [URLRequest] {
            requests.filter { RouteStubURLProtocol.route(of: $0) == route }
        }
    }

    /// A server whose client carries `credential` (nil for the no-auth registration routes); the `/keys` routes are
    /// device-auth, so the prekey suites pass one.
    static func makeServer(credential: DeviceCredential? = nil) -> Server {
        let host = "stub-\(UUID().uuidString.lowercased()).test"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteStubURLProtocol.self]
        guard let baseURL = URL(string: "https://\(host)") else {
            preconditionFailure("stub host did not form a URL")
        }
        let session = URLSession(configuration: configuration)
        return Server(
            host: host,
            client: MsgrClient(baseURL: baseURL, credential: credential, session: session),
            session: session
        )
    }

    static func route(of request: URLRequest) -> String {
        "\(request.httpMethod ?? "?") \(request.url?.path() ?? "?")"
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let host = request.url?.host() ?? ""
        var recorded = request
        if recorded.httpBody == nil, let stream = request.httpBodyStream {
            recorded.httpBody = Self.drain(stream)
        }
        let key = host + " " + Self.route(of: request)
        let scripted = Self.registry.record(recorded, host: host, key: key)
        if scripted?.failsInTransport == true {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        guard let stub = scripted,
              let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: stub.status,
                  httpVersion: "HTTP/1.1",
                  headerFields: stub.headers
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let delivery = Delivery(loader: self, response: response, body: stub.body)
        if !Self.registry.park(key: key, deliver: { delivery.deliver() }) {
            delivery.deliver()
        }
    }

    /// One response, deliverable now or after a held route is released.
    private struct Delivery: @unchecked Sendable {
        let loader: URLProtocol
        let response: HTTPURLResponse
        let body: Data

        func deliver() {
            loader.client?.urlProtocol(loader, didReceive: response, cacheStoragePolicy: .notAllowed)
            loader.client?.urlProtocol(loader, didLoad: body)
            loader.client?.urlProtocolDidFinishLoading(loader)
        }
    }

    override func stopLoading() {}

    private static func drain(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}
