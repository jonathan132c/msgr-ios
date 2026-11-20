import CryptoKit
import Foundation
import LibSignalClient
import MsgrAPI
import MsgrProtocol

/// An independent verifier of received requests and uploaded bytes. No production signing helper is used to verify.
final class BackupPaidVerifyingStub: URLProtocol {
    final class Server: @unchecked Sendable {
        let host = "paid-\(UUID().uuidString.lowercased()).test"
        private let lock = NSLock()
        private var publicKey: Data?
        private var backupID: String?
        private var captured: [URLRequest] = []
        private var objects: [String: Data] = [:]
        private var failurePath: String?
        private var failureStatus = 503
        private var grantedTier = "paid"
        private var tierStatus = 200
        private var holds: [String: @Sendable () -> Void] = [:]
        private var parked: [String: @Sendable () -> Void] = [:]
        private var lengths: [String: Int] = [:]

        init() {
            BackupPaidVerifyingStub.registry.add(self)
        }

        var session: URLSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [BackupPaidVerifyingStub.self]
            return URLSession(configuration: configuration)
        }

        var client: MsgrClient {
            guard let url = URL(string: "https://\(host)") else { preconditionFailure("invalid test host") }
            return MsgrClient(baseURL: url, session: session)
        }

        var requests: [URLRequest] {
            lock.withLock { captured }
        }

        var uploaded: [String: Data] {
            lock.withLock { objects }
        }

        var mediaPuts: [URLRequest] {
            requests.filter { $0.httpMethod == "PUT" && path($0).hasPrefix("/media/") }
        }

        func register(keys: BackupKeys) {
            lock.withLock {
                publicKey = keys.authPublicKey
                backupID = keys.backupId.base64EncodedString()
            }
        }

        func fail(_ path: String?, status: Int = 503) {
            lock.withLock {
                failurePath = path
                failureStatus = status
            }
        }

        func tier(status: Int = 200, granted: String = "paid") {
            lock.withLock {
                tierStatus = status
                grantedTier = granted
            }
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

        func park(_ path: String, deliver: @escaping @Sendable () -> Void) -> Bool {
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

        func answer(_ request: URLRequest) -> (Int, Data) {
            lock.withLock {
                captured.append(request)
                let route = path(request)
                let body = request.httpBody ?? Data()
                let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
                if route == "/v1/backups/auth" {
                    publicKey = (json["publicKey"] as? String).flatMap { Data(base64Encoded: $0) }
                    backupID = request.value(forHTTPHeaderField: "X-Backup-Id")
                    return (204, Data())
                }
                if route.hasPrefix("/v1/backups/") {
                    guard verifies(request) else { return (401, Data()) }
                    return backupResponse(route: route, json: json)
                }
                return objectResponse(request, route: route, body: body)
            }
        }

        private func backupResponse(route: String, json: [String: Any]) -> (Int, Data) {
            if route == failurePath {
                return (failureStatus, Data())
            }
            if route == "/v1/backups/tier" {
                return (tierStatus, Data("{\"tier\":\"\(grantedTier)\"}".utf8))
            }
            guard let length = json["contentLength"] as? Int, length >= 28 else { return (400, Data()) }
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
                "uploadUrl": "https://\(host)\(object)?signed=paid-proof",
                "uploadHeaders": ["content-length": String(length), "x-proof": "paid-proof"],
            ]
            return (200, (try? JSONSerialization.data(withJSONObject: response)) ?? Data())
        }

        private func objectResponse(_ request: URLRequest, route: String, body: Data) -> (Int, Data) {
            guard request.httpMethod == "PUT", body.count == lengths[route],
                  request.value(forHTTPHeaderField: "content-length") == String(body.count),
                  request.value(forHTTPHeaderField: "x-proof") == "paid-proof",
                  request.value(forHTTPHeaderField: "Authorization") == nil
            else { return (400, Data()) }
            if route == failurePath {
                return (failureStatus, Data())
            }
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
            let pathAndQuery = url.path(percentEncoded: true) + query
            let canonical = "\(request.httpMethod ?? "")\n\(pathAndQuery)\n\(timestamp)\n\(digest)"
            return (try? key.verifySignature(message: Data(canonical.utf8), signature: signature)) == true
        }

        private func path(_ request: URLRequest) -> String {
            request.url?.path() ?? ""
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
