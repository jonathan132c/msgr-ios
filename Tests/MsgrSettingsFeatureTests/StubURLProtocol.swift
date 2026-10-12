import Foundation
import MsgrAPI

/// A canned HTTP response for one stubbed host. (A copy of MsgrAPITests' helper: test targets cannot share sources.)
struct StubResponse {
    var status: Int
    var body: Data = .init()
    var headers: [String: String] = [:]
}

/// Intercepts every request of a `URLSession` built by `StubURLProtocol.makeSession(...)`, records it, and
/// answers with the response registered for its host. Each test registers under its own random host, so
/// suites stay independent even when XCTest runs them in parallel. The recorded request is stored before the
/// response is delivered, so it is in place by the time the client's `await` returns — no sleeping.
final class StubURLProtocol: URLProtocol {
    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var responses: [String: StubResponse] = [:]
        private var captured: [String: [URLRequest]] = [:]

        func register(_ response: StubResponse, host: String) {
            lock.withLock { responses[host] = response }
        }

        func record(_ request: URLRequest, host: String) -> StubResponse? {
            lock.withLock {
                captured[host, default: []].append(request)
                return responses[host]
            }
        }

        func requests(host: String) -> [URLRequest] {
            lock.withLock { captured[host] ?? [] }
        }
    }

    private static let registry = Registry()

    /// A fresh host plus a client whose session is routed through this stub, answering every request with
    /// `response`.
    static func makeClient(
        responding response: StubResponse,
        credential: DeviceCredential? = nil
    ) -> (client: MsgrClient, host: String) {
        let host = "stub-\(UUID().uuidString.lowercased()).test"
        registry.register(response, host: host)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        guard let baseURL = URL(string: "https://\(host)") else {
            preconditionFailure("stub host did not form a URL")
        }
        return (MsgrClient(baseURL: baseURL, credential: credential, session: session), host)
    }

    /// Every request the stub saw for `host`, in arrival order.
    static func requests(host: String) -> [URLRequest] {
        registry.requests(host: host)
    }

    override static func canInit(with request: URLRequest) -> Bool {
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
        guard let stub = Self.registry.record(recorded, host: host),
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
