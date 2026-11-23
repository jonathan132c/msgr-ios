import CryptoKit
import Foundation
import LibSignalClient
import MsgrAPI
import MsgrProtocol

/// The secure-backup server and object store a restore talks to, verifying every signed request on its own (libsignal
/// `PublicKey.verifySignature` over the canonical string it rebuilds — no production signing helper). It also accepts
/// the production coordinators' uploads, so a round trip restores exactly what `BackupRunner` uploaded.
///
/// Routes: `PUT /v1/backups/auth`, signed `POST /v1/backups/upload-url` / `media/upload-url`, `PUT /v1/backups/tier`,
/// `GET /v1/backups/info`, `GET /v1/backups/media/{id}/download-url`; presigned `PUT`/`GET` of `/archive` (the GET
/// signed, 401 otherwise) and `/media/{id}`; and the relay's device-auth `GET /v1/attachments/{id}/download-url` +
/// `GET /relay/{id}`.
final class BackupRestoreStub: URLProtocol {
    final class Server: @unchecked Sendable {
        let host = "restore-\(UUID().uuidString.lowercased()).test"
        private let lock = NSLock()
        private var publicKey: Data?
        private var backupID: String?
        private var captured: [URLRequest] = []
        private var signedVerified: [String] = []
        private var objects: [String: Data] = [:]
        private var lengths: [String: Int] = [:]
        private var failures: [String: Int] = [:]
        private var drops: Set<String> = []
        private var holds: [String: @Sendable () -> Void] = [:]
        private var parked: [String: @Sendable () -> Void] = [:]
        var tier = "free"

        init() {
            BackupRestoreStub.registry.add(self)
        }

        var session: URLSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [BackupRestoreStub.self]
            return URLSession(configuration: configuration)
        }

        var baseURL: URL {
            guard let url = URL(string: "https://\(host)") else { preconditionFailure("invalid test host") }
            return url
        }

        var client: MsgrClient {
            MsgrClient(baseURL: baseURL, session: session)
        }

        var transport: URLSessionAttachmentTransport {
            URLSessionAttachmentTransport(session: session)
        }

        var requests: [URLRequest] {
            lock.withLock { captured }
        }

        /// "METHOD path" of every backup route whose X-Backup signature verified, in order.
        var verifiedSignedRequests: [String] {
            lock.withLock { signedVerified }
        }

        func object(_ path: String) -> Data? {
            lock.withLock { objects[path] }
        }

        func store(_ path: String, _ data: Data) {
            lock.withLock { objects[path] = data }
        }

        func remove(_ path: String) {
            lock.withLock { _ = objects.removeValue(forKey: path) }
        }

        func register(keys: BackupKeys) {
            lock.withLock {
                publicKey = keys.authPublicKey
                backupID = keys.backupId.base64EncodedString()
            }
        }

        func fail(_ path: String, status: Int) {
            lock.withLock { failures[path] = status }
        }

        func drop(_ path: String) {
            lock.withLock { _ = drops.insert(path) }
        }

        func hold(_ path: String, arrived: @escaping @Sendable () -> Void) {
            lock.withLock { holds[path] = arrived }
        }

        func release(_ path: String) {
            let deliver = lock.withLock {
                holds.removeValue(forKey: path)
                return parked.removeValue(forKey: path)
            }
            deliver?()
        }

        fileprivate func park(_ path: String, deliver: @escaping @Sendable () -> Void) -> Bool {
            let arrived = lock.withLock {
                let arrived = holds.removeValue(forKey: path)
                if arrived != nil {
                    parked[path] = deliver
                }
                return arrived
            }
            arrived?()
            return arrived != nil
        }

        fileprivate func dropped(_ path: String) -> Bool {
            lock.withLock { drops.contains(path) }
        }

        fileprivate func answer(_ request: URLRequest) -> (Int, Data) {
            lock.withLock {
                captured.append(request)
                let route = request.url?.path() ?? ""
                if let status = failures[route] {
                    return (status, Data())
                }
                let body = request.httpBody ?? Data()
                let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
                if route == "/v1/backups/auth" {
                    publicKey = (json["publicKey"] as? String).flatMap { Data(base64Encoded: $0) }
                    backupID = request.value(forHTTPHeaderField: "X-Backup-Id")
                    return (204, Data())
                }
                if route.hasPrefix("/v1/backups/") {
                    guard verifies(request) else { return (401, Data()) }
                    signedVerified.append("\(request.httpMethod ?? "") \(route)")
                    return backupResponse(request, route: route, json: json)
                }
                if route.hasPrefix("/v1/attachments/") {
                    return relayResponse(request, route: route)
                }
                guard archiveGetIsSigned(request, route: route) else { return (401, Data()) }
                return objectResponse(request, route: route, body: body)
            }
        }

        private func backupResponse(_ request: URLRequest, route: String, json: [String: Any]) -> (Int, Data) {
            switch (request.httpMethod, route) {
            case ("PUT", "/v1/backups/tier"):
                tier = (json["tier"] as? String) ?? tier
                return (200, Data("{\"tier\":\"\(tier)\"}".utf8))
            case ("GET", "/v1/backups/info"):
                var info: [String: Any] = [
                    "tier": tier, "createdAt": "2026-10-12T09:00:00.000Z", "lastUsedAt": "2026-10-12T09:00:00.000Z",
                    "mediaCount": objects.keys.filter { $0.hasPrefix("/media/") }.count, "mediaBytes": 0,
                ]
                if let archive = objects["/archive"] {
                    info["archiveBytes"] = archive.count
                    info["archiveUpdatedAt"] = "2026-10-12T09:00:00.000Z"
                    info["archiveDownloadUrl"] = "https://\(host)/archive?signed=get"
                }
                return (200, (try? JSONSerialization.data(withJSONObject: info)) ?? Data())
            case ("GET", _) where route.hasPrefix("/v1/backups/media/") && route.hasSuffix("/download-url"):
                let id = route.split(separator: "/")[3]
                guard objects["/media/\(id)"] != nil else { return (404, Data()) }
                let response = ["downloadUrl": "https://\(host)/media/\(id)?signed=get"]
                return (200, (try? JSONSerialization.data(withJSONObject: response)) ?? Data())
            default:
                return uploadURL(route: route, json: json)
            }
        }

        private func uploadURL(route: String, json: [String: Any]) -> (Int, Data) {
            guard let length = json["contentLength"] as? Int else { return (400, Data()) }
            let object: String
            if route == "/v1/backups/media/upload-url", let id = json["mediaId"] as? String {
                object = "/media/" + id
            } else if route == "/v1/backups/upload-url" {
                object = "/archive"
            } else {
                return (404, Data())
            }
            lengths[object] = length
            let response: [String: Any] = [
                "uploadUrl": "https://\(host)\(object)?signed=put",
                "uploadHeaders": ["content-length": String(length)],
            ]
            return (200, (try? JSONSerialization.data(withJSONObject: response)) ?? Data())
        }

        private func relayResponse(_ request: URLRequest, route: String) -> (Int, Data) {
            guard request.value(forHTTPHeaderField: "Authorization") != nil,
                  request.httpMethod == "GET", route.hasSuffix("/download-url")
            else { return (401, Data()) }
            let id = route.split(separator: "/")[2]
            guard objects["/relay/\(id)"] != nil else { return (404, Data()) }
            let response = ["downloadUrl": "https://\(host)/relay/\(id)?signed=get"]
            return (200, (try? JSONSerialization.data(withJSONObject: response)) ?? Data())
        }

        private func objectResponse(_ request: URLRequest, route: String, body: Data) -> (Int, Data) {
            guard request.value(forHTTPHeaderField: "Authorization") == nil else { return (400, Data()) }
            if request.httpMethod == "GET" {
                guard let object = objects[route] else { return (404, Data()) }
                return (200, object)
            }
            guard request.httpMethod == "PUT", body.count == lengths[route] else { return (400, Data()) }
            objects[route] = body
            return (200, Data())
        }

        private func verifies(_ request: URLRequest) -> Bool {
            let signatureHeader = request.value(forHTTPHeaderField: "X-Backup-Signature")
            guard request.value(forHTTPHeaderField: "Authorization") == nil,
                  request.value(forHTTPHeaderField: "X-Backup-Id") == backupID,
                  let timestamp = request.value(forHTTPHeaderField: "X-Backup-Timestamp"),
                  let milliseconds = Int64(timestamp),
                  abs(milliseconds - Int64(Date().timeIntervalSince1970 * 1000)) <= 300_000,
                  let publicKey, let key = try? PublicKey(publicKey),
                  let signatureHeader, let signature = Data(base64Encoded: signatureHeader),
                  let url = request.url
            else { return false }
            let digest = SHA256.hash(data: request.httpBody ?? Data()).map { String(format: "%02x", $0) }.joined()
            let query = url.query(percentEncoded: true).map { "?" + $0 } ?? ""
            let canonical = "\(request.httpMethod ?? "")\n\(url.path(percentEncoded: true) + query)\n\(timestamp)\n"
                + digest
            return (try? key.verifySignature(message: Data(canonical.utf8), signature: signature)) == true
        }
    }

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var servers: [String: Server] = [:]

        func add(_ server: Server) {
            lock.withLock { servers[server.host] = server }
        }

        func server(_ host: String) -> Server? {
            lock.withLock { servers[host] }
        }
    }

    private static let registry = Registry()

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, let server = Self.registry.server(url.host() ?? "") else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        var received = request
        if received.httpBody == nil, let stream = received.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 8192)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 {
                    break
                }
                data.append(buffer, count: count)
            }
            received.httpBody = data
        }
        if server.dropped(url.path()) {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let (status, body) = server.answer(received)
        let delivery = Delivery(loader: self, url: url, status: status, body: body)
        if !server.park(url.path(), deliver: { delivery.deliver() }) {
            delivery.deliver()
        }
    }

    private struct Delivery: @unchecked Sendable {
        let loader: URLProtocol
        let url: URL
        let status: Int
        let body: Data

        func deliver() {
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: [:])
            else { return }
            loader.client?.urlProtocol(loader, didReceive: response, cacheStoragePolicy: .notAllowed)
            loader.client?.urlProtocol(loader, didLoad: body)
            loader.client?.urlProtocolDidFinishLoading(loader)
        }
    }

    override func stopLoading() {}
}

private extension BackupRestoreStub.Server {
    /// The archive download is signed like every backup request (MSGR-9.6-IOS AC2 / AC3): true for any other request;
    /// for `GET /archive`, true and recorded only when its X-Backup signature verifies. Called under the server's lock.
    func archiveGetIsSigned(_ request: URLRequest, route: String) -> Bool {
        guard route == "/archive", request.httpMethod == "GET" else { return true }
        guard verifies(request) else { return false }
        signedVerified.append("GET \(route)")
        return true
    }
}
