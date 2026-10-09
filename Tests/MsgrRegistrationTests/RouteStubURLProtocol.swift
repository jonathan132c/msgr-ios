import Foundation
import MsgrAPI

/// A canned HTTP response for one stubbed route.
struct RouteResponse {
    var status: Int
    var body: Data = .init(#"{}"#.utf8)
    var headers: [String: String] = [:]

    static func json(_ status: Int, _ json: String) -> RouteResponse {
        RouteResponse(status: status, body: Data(json.utf8))
    }
}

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

        func enqueue(_ responses: [RouteResponse], key: String) {
            lock.withLock { queues[key, default: []].append(contentsOf: responses) }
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
    }

    private static let registry = Registry()

    /// One stubbed server: a random host and a client routed through this stub.
    struct Server {
        let host: String
        let client: MsgrClient

        /// Queues `responses` (in order) for `route`, e.g. `"POST /v1/registration"`.
        func on(_ route: String, _ responses: RouteResponse...) {
            RouteStubURLProtocol.registry.enqueue(responses, key: host + " " + route)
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

    static func makeServer() -> Server {
        let host = "stub-\(UUID().uuidString.lowercased()).test"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteStubURLProtocol.self]
        guard let baseURL = URL(string: "https://\(host)") else {
            preconditionFailure("stub host did not form a URL")
        }
        let session = URLSession(configuration: configuration)
        return Server(host: host, client: MsgrClient(baseURL: baseURL, session: session))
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
        guard let stub = Self.registry.record(recorded, host: host, key: host + " " + Self.route(of: request)),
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
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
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
