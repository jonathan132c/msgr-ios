import Foundation

/// MSGR-5.13-IOS: a process-wide URLProtocol, registered for the length of a test, that records (and fails) every
/// request to the fixture's linked sites (`*.example`) made through the shared or a default-configured session — the
/// signal that receiving or rendering a card never contacts the linked site or a thumbnail host.
final class LinkedSiteSentinel: URLProtocol {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var recorded: [String] = []

    /// Every linked-site URL requested while installed.
    static var hits: [String] {
        lock.withLock { recorded }
    }

    static func install() {
        lock.withLock { recorded = [] }
        URLProtocol.registerClass(LinkedSiteSentinel.self)
    }

    static func uninstall() {
        URLProtocol.unregisterClass(LinkedSiteSentinel.self)
    }

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host()?.hasSuffix(".example") == true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let url = request.url?.absoluteString ?? "?"
        Self.lock.withLock { Self.recorded.append(url) }
        client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
    }

    override func stopLoading() {}
}
