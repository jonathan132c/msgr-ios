import Foundation
import MsgrCore

/// What a sender's Generate preview found for a link (MSGR-5.13-IOS): sanitized plain text and the raw bytes of a
/// raster thumbnail (re-encoded and sealed later by the send path), or nil fields when the page had none.
public struct LinkMetadata: Equatable, Sendable {
    public let title: String?
    public let description: String?
    public let image: Data?

    public init(title: String?, description: String?, image: Data?) {
        self.title = title
        self.description = description
        self.image = image
    }
}

/// Why a link-preview fetch produced nothing. Payload-free: never a URL, a title or a body.
public enum LinkPreviewFetchFailure: Error, Equatable, Sendable {
    /// The URL (or a redirect's) is not https, has credentials, or names a refused host (`LinkPreviewRules`).
    case refusedTarget
    /// More than `LinkPreviewRules.maxRedirects` redirects.
    case tooManyRedirects
    /// The 10 s budget ran out.
    case timedOut
    /// The caller cancelled (the user removed the draft's preview).
    case cancelled
    /// The document was larger than `LinkPreviewRules.maxHTMLBytes`.
    case tooLarge
    /// Not HTML, not a 2xx, or no title or description in it.
    case noMetadata
    /// Offline, DNS, TLS or any other transport failure.
    case network
}

/// The sender's metadata fetch for its composer's link preview (MSGR-5.13-IOS). Receivers never call it.
public protocol LinkMetadataFetching: Sendable {
    func fetch(_ url: URL) async throws(LinkPreviewFetchFailure) -> LinkMetadata
}

/// Fetches a link's preview metadata on the SENDING device, only for its own composer with the preference on
/// (MSGR-5.13-IOS; triggered by the composer's debounce since MSGR-5.20-IOS).
///
/// Invariants:
/// - Its own pinned TLS transport: no cookies, no cache, no credentials, never the relay's `MsgrClient` (no
///   Authorization header, no account route).
/// - Only `https` with a host `LinkPreviewRules.isFetchable` accepts. Redirects are never followed by URLSession: each
///   `Location` is resolved and re-validated here BEFORE it is requested (https only, refused hosts refused), at most
///   `maxRedirects` hops per resource. Every resource resolves before connection and pins a parsed public literal
///   IP, retaining the original hostname for strict TLS certificate verification, SNI and HTTP Host. Private DNS
///   answers never reach TCP, TLS or HTTP. Explicit internal URLProtocol fixtures use a separate test adapter.
/// - The whole fetch (page and image) is bounded by `LinkPreviewRules.fetchTimeoutSeconds` through the injected
///   `sleep`, reported as `.timedOut` — distinct from the caller's cancellation (`.cancelled`).
/// - Bodies are read with caps enforced while streaming: 1 MiB of HTML (`.tooLarge` past it), 5 MiB of image (the
///   image is then dropped). HTML is untrusted text read by `LinkPreviewHTML`: no script, no WebView, no subresource
///   besides the one image, which must itself be a raster image by its bytes. A missing or failed image leaves a
///   text-only result; a page without a title or description is `.noMetadata`.
/// - Nothing here logs.
public final class LinkPreviewFetcher: LinkMetadataFetching {
    private let pinnedTransport: (any LinkPreviewRequesting)?
    private let session: URLSession
    private let timeout: Duration
    private let sleep: @Sendable (Duration) async throws -> Void

    /// Default application transport resolves and pins a public literal IP before opening TLS.
    public convenience init(
        timeout: Duration = .seconds(LinkPreviewRules.fetchTimeoutSeconds),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.init(configuration: .ephemeral, transport: LinkPreviewPinnedTransport(), timeout: timeout, sleep: sleep)
    }

    /// Internal test adapter: explicit URLProtocol fixtures do not perform DNS or real socket I/O.
    convenience init(
        configuration: URLSessionConfiguration,
        timeout: Duration = .seconds(LinkPreviewRules.fetchTimeoutSeconds),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.init(configuration: configuration, transport: nil, timeout: timeout, sleep: sleep)
    }

    convenience init(
        transport: any LinkPreviewRequesting,
        timeout: Duration = .seconds(LinkPreviewRules.fetchTimeoutSeconds),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.init(configuration: .ephemeral, transport: transport, timeout: timeout, sleep: sleep)
    }

    private init(
        configuration: URLSessionConfiguration,
        transport: (any LinkPreviewRequesting)?,
        timeout: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) {
        pinnedTransport = transport
        let configuration = configuration
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = TimeInterval(LinkPreviewRules.fetchTimeoutSeconds)
        configuration.timeoutIntervalForResource = TimeInterval(LinkPreviewRules.fetchTimeoutSeconds)
        configuration.httpAdditionalHeaders = ["Accept": "text/html,application/xhtml+xml"]
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        self.timeout = timeout
        self.sleep = sleep
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func fetch(_ url: URL) async throws(LinkPreviewFetchFailure) -> LinkMetadata {
        guard LinkPreviewRules.isFetchable(url) else { throw .refusedTarget }
        let budget = timeout
        let sleep = sleep
        do {
            return try await withThrowingTaskGroup(of: LinkMetadata?.self) { group in
                group.addTask { try await self.metadata(for: url) }
                group.addTask {
                    try await sleep(budget)
                    return nil
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw LinkPreviewFetchFailure.network }
                guard let metadata = first else { throw LinkPreviewFetchFailure.timedOut }
                return metadata
            }
        } catch let failure as LinkPreviewFetchFailure {
            throw Task.isCancelled ? .cancelled : failure
        } catch {
            throw Task.isCancelled ? .cancelled : .network
        }
    }

    // MARK: - Page and image

    private func metadata(for url: URL) async throws -> LinkMetadata {
        let page = try await get(url, cap: LinkPreviewRules.maxHTMLBytes)
        guard Self.isHTML(page.contentType),
              let html = Self.text(of: page.body) else { throw LinkPreviewFetchFailure.noMetadata }
        let found = LinkPreviewHTML.metadata(in: html, pageURL: page.url)
        guard found.title != nil || found.description != nil else { throw LinkPreviewFetchFailure.noMetadata }
        var image: Data?
        if let imageURL = found.imageURL {
            image = try await thumbnail(at: imageURL)
        }
        return LinkMetadata(title: found.title, description: found.description, image: image)
    }

    /// The page read as text: UTF-8 first, else Latin-1 (which maps every byte), so a legacy-charset page still
    /// yields its metadata. Never executed or rendered; it is only scanned for the card's fields.
    static func text(of body: Data) -> String? {
        String(bytes: body, encoding: .utf8) ?? String(bytes: body, encoding: .isoLatin1)
    }

    /// The image's bytes when it is a raster image within the cap; nil on any refusal or failure (text-only card).
    /// Cancellation and the timeout still end the whole fetch.
    private func thumbnail(at url: URL) async throws -> Data? {
        do {
            let image = try await get(url, cap: LinkPreviewRules.maxImageBytes)
            guard Self.isRasterType(image.contentType), ImageMetadataStripper.isImage(image.body) else { return nil }
            return image.body
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    // MARK: - Bounded GET

    struct Response {
        let url: URL
        let contentType: String?
        let body: Data
    }

    /// GETs `url`, following at most `maxRedirects` redirects that each pass `isFetchable`, and reads at most `cap`
    /// bytes of a 2xx body.
    func get(_ url: URL, cap: Int) async throws -> Response {
        if let pinnedTransport {
            return try await pinnedGet(url, cap: cap, transport: pinnedTransport)
        }
        var current = url
        var redirects = 0
        while true {
            guard LinkPreviewRules.isFetchable(current) else { throw LinkPreviewFetchFailure.refusedTarget }
            var request = URLRequest(url: current)
            request.httpShouldHandleCookies = false
            let metrics = RemoteAddressCheck()
            let (bytes, response) = try await transport {
                try await self.session.bytes(for: request, delegate: metrics)
            }
            guard let http = response as? HTTPURLResponse else { throw LinkPreviewFetchFailure.network }
            if (300 ..< 400).contains(http.statusCode), let location = http.value(forHTTPHeaderField: "Location") {
                bytes.task.cancel()
                redirects += 1
                guard redirects <= LinkPreviewRules.maxRedirects else { throw LinkPreviewFetchFailure.tooManyRedirects }
                guard let next = URL(string: location, relativeTo: current)?.absoluteURL else {
                    throw LinkPreviewFetchFailure.refusedTarget
                }
                current = next
                continue
            }
            guard (200 ..< 300).contains(http.statusCode) else {
                bytes.task.cancel()
                throw LinkPreviewFetchFailure.noMetadata
            }
            if http.expectedContentLength > Int64(cap) {
                bytes.task.cancel()
                throw LinkPreviewFetchFailure.tooLarge
            }
            let body = try await read(bytes, cap: cap)
            guard !metrics.reachedRefusedAddress else { throw LinkPreviewFetchFailure.refusedTarget }
            return Response(url: current, contentType: http.value(forHTTPHeaderField: "Content-Type"), body: body)
        }
    }

    private func pinnedGet(_ url: URL, cap: Int, transport: any LinkPreviewRequesting) async throws -> Response {
        var current = url
        for redirects in 0 ... LinkPreviewRules.maxRedirects {
            guard LinkPreviewRules.isFetchable(current) else { throw LinkPreviewFetchFailure.refusedTarget }
            let response = try await transport.response(for: current, cap: cap)
            if (300 ..< 400).contains(response.status), let location = response.headers["location"] {
                guard redirects < LinkPreviewRules.maxRedirects else { throw LinkPreviewFetchFailure.tooManyRedirects }
                guard let next = URL(string: location, relativeTo: current)?.absoluteURL else {
                    throw LinkPreviewFetchFailure.refusedTarget
                }
                current = next
                continue
            }
            guard (200 ..< 300).contains(response.status) else { throw LinkPreviewFetchFailure.noMetadata }
            guard response.body.count <= cap else { throw LinkPreviewFetchFailure.tooLarge }
            return Response(url: current, contentType: response.headers["content-type"], body: response.body)
        }
        throw LinkPreviewFetchFailure.tooManyRedirects
    }

    /// At most `cap` bytes of `bytes`; one more is `.tooLarge` (the task is cancelled, nothing further is read).
    private func read(_ bytes: URLSession.AsyncBytes, cap: Int) async throws -> Data {
        var body = Data()
        body.reserveCapacity(min(cap, 64 * 1024))
        do {
            for try await byte in bytes {
                guard body.count < cap else {
                    bytes.task.cancel()
                    throw LinkPreviewFetchFailure.tooLarge
                }
                body.append(byte)
            }
        } catch let failure as LinkPreviewFetchFailure {
            throw failure
        } catch {
            try Task.checkCancellation()
            throw LinkPreviewFetchFailure.network
        }
        return body
    }

    /// Runs one request, mapping a transport error to `.network` (cancellation passes through).
    private func transport<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            try Task.checkCancellation()
            throw LinkPreviewFetchFailure.network
        }
    }

    static func isHTML(_ contentType: String?) -> Bool {
        guard let type = mediaType(contentType) else { return false }
        return type == "text/html" || type == "application/xhtml+xml"
    }

    static func isRasterType(_ contentType: String?) -> Bool {
        guard let type = mediaType(contentType) else { return false }
        return ["image/jpeg", "image/png", "image/gif", "image/webp", "image/heic"].contains(type)
    }

    private static func mediaType(_ contentType: String?) -> String? {
        contentType?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    }
}

/// Refuses every automatic redirect, so `LinkPreviewFetcher.get` sees each 3xx and validates its `Location` itself.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

/// Records whether a request's connection reached a refused address (its transaction metrics' `remoteAddress`): a
/// public name that resolves to a private address. Absent metrics (a stubbed protocol) record nothing.
private final class RemoteAddressCheck: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var refused = false

    var reachedRefusedAddress: Bool {
        lock.withLock { refused }
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let hit = metrics.transactionMetrics.contains { transaction in
            transaction.remoteAddress.map(LinkPreviewRules.isRefusedHost) ?? false
        }
        lock.withLock { refused = refused || hit }
    }

    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
