import Foundation

/// Moves attachment CIPHERTEXT between this device and the object store over presigned URLs (MSGR-5.5-IOS).
///
/// Invariants:
/// - Only the presigned URL and the headers the caller names are sent (the server's signed upload headers, or a backup
///   archive GET's `X-Backup-*` signature): never an `Authorization` header, never the msgr base URL. The bytes are
///   already sealed (`AttachmentCipher`); this layer never sees a key or a plaintext.
/// - A non-2xx answer is `.http(status:body:)`; no answer is `.transport`.
/// - `get` returns a file the CALLER owns and must delete (it lives in the temporary directory).
/// - Nothing here logs: a presigned URL is a bearer credential for its object until it expires.
public protocol AttachmentObjectTransport: Sendable {
    /// PUTs the file at `fileAt` to `url` with exactly `headers`.
    func put(fileAt file: URL, to url: URL, headers: [String: String]) async throws(MsgrAPIError)
    /// GETs `url` into a new temporary file and returns its location.
    func get(from url: URL) async throws(MsgrAPIError) -> URL
    /// GETs `url` with exactly `headers` (minus any `Authorization`) into a new temporary file (MSGR-9.6-IOS: the
    /// signed backup archive download).
    func get(from url: URL, headers: [String: String]) async throws(MsgrAPIError) -> URL
}

public extension AttachmentObjectTransport {
    /// A transport that cannot send headers on a GET refuses LOUDLY rather than dropping them: a signed request must
    /// never leave unsigned. No headers is the plain `get(from:)`.
    func get(from url: URL, headers: [String: String]) async throws(MsgrAPIError) -> URL {
        guard headers.isEmpty else { throw .transport(URLError(.unsupportedURL)) }
        return try await get(from: url)
    }
}

/// The transport over any `URLSession` that supports async tasks (`.shared`, or a `URLProtocol`-stubbed ephemeral
/// session in tests): `upload(for:fromFile:)` and `download(for:)`, so a 100 MiB body streams from and to disk.
public struct URLSessionAttachmentTransport: AttachmentObjectTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func put(fileAt file: URL, to url: URL, headers: [String: String]) async throws(MsgrAPIError) {
        let request = Self.putRequest(url: url, headers: headers)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.upload(for: request, fromFile: file)
        } catch {
            throw .transport(error as? URLError ?? URLError(.unknown))
        }
        try Self.check(response, body: data)
    }

    public func get(from url: URL) async throws(MsgrAPIError) -> URL {
        try await get(from: url, headers: [:])
    }

    public func get(from url: URL, headers: [String: String]) async throws(MsgrAPIError) -> URL {
        let downloaded: URL
        let response: URLResponse
        do {
            (downloaded, response) = try await session.download(for: Self.getRequest(url: url, headers: headers))
        } catch {
            throw .transport(error as? URLError ?? URLError(.unknown))
        }
        do {
            try Self.check(response, body: Data())
        } catch {
            try? FileManager.default.removeItem(at: downloaded)
            throw error
        }
        return try Self.claim(downloaded)
    }

    /// The PUT for a presigned URL: `headers` verbatim (minus any `Authorization`), nothing else.
    static func putRequest(url: URL, headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        for (name, value) in headers where name.lowercased() != "authorization" {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    /// The GET for a presigned URL: `headers` verbatim (minus any `Authorization`), nothing else.
    static func getRequest(url: URL, headers: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (name, value) in headers where name.lowercased() != "authorization" {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    /// `.http` for a non-2xx response; `.transport(.badServerResponse)` for a non-HTTP one.
    static func check(_ response: URLResponse, body: Data) throws(MsgrAPIError) {
        guard let http = response as? HTTPURLResponse else { throw .transport(URLError(.badServerResponse)) }
        guard (200 ..< 300).contains(http.statusCode) else { throw .http(status: http.statusCode, body: body) }
    }

    /// Moves the session's download into a file of our own in the temporary directory (the session may reclaim its
    /// location), so the caller owns it.
    static func claim(_ downloaded: URL) throws(MsgrAPIError) -> URL {
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("msgr-attachment-\(UUID().uuidString.lowercased())", isDirectory: false)
        do {
            try FileManager.default.moveItem(at: downloaded, to: target)
        } catch {
            try? FileManager.default.removeItem(at: downloaded)
            throw .transport(URLError(.cannotMoveFile))
        }
        return target
    }
}
