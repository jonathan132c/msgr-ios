import Foundation

/// MSGR-5.13-IOS: the link-preview fetcher's stubbed web — canned responses by absolute URL (a 3xx with its
/// `Location` is delivered as a plain response, so the fetcher's own redirect handling is what runs), a request that
/// never answers (`hangs`, signalled by `onArrival`), and a transport failure (`fails`). Every request is recorded by
/// host before it is answered; an unscripted URL fails with `.cannotFindHost`.
final class PreviewStub: URLProtocol {
    struct Response {
        var status: Int
        var headers: [String: String] = [:]
        var body = Data()
        var hangs = false
        var fails = false
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var routes: [String: Response] = [:]
    private nonisolated(unsafe) static var seen: [String: [String]] = [:]
    private nonisolated(unsafe) static var arrivals: [String: @Sendable () -> Void] = [:]

    static func on(_ url: URL, _ response: Response) {
        lock.withLock { routes[url.absoluteString] = response }
    }

    /// Runs `handler` once a request for `url` arrives (now or later).
    static func onArrival(of url: URL, _ handler: @escaping @Sendable () -> Void) {
        let already = lock.withLock { () -> Bool in
            let host = url.host() ?? ""
            if seen[host]?.contains(url.absoluteString) == true {
                return true
            }
            arrivals[url.absoluteString] = handler
            return false
        }
        if already {
            handler()
        }
    }

    /// The absolute URLs requested on `host`, in arrival order.
    static func requested(host: String) -> [String] {
        lock.withLock { seen[host] ?? [] }
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let key = url.absoluteString
        let (response, arrived) = Self.lock.withLock { () -> (Response?, (@Sendable () -> Void)?) in
            Self.seen[url.host() ?? "", default: []].append(key)
            return (Self.routes[key], Self.arrivals.removeValue(forKey: key))
        }
        arrived?()
        guard let response else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        if response.hangs {
            return
        }
        if response.fails {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        guard let http = HTTPURLResponse(
            url: url,
            statusCode: response.status,
            httpVersion: "HTTP/1.1",
            headerFields: response.headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        if !response.body.isEmpty {
            client?.urlProtocol(self, didLoad: response.body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
