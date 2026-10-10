import Foundation

/// Records every request any `URLSession` using the default protocol stack would send, and answers none of them.
/// Registered globally for a test (`URLProtocol.registerClass`), so a search that reached for the network would show
/// up in `requests` (AC3: zero requests during a search).
final class RecordingURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var recorded: [URLRequest] = []

    static var requests: [URLRequest] {
        lock.withLock { recorded }
    }

    static func reset() {
        lock.withLock { recorded = [] }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        lock.withLock { recorded.append(request) }
        return true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}
