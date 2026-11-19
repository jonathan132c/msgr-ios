#if DEBUG
    import Foundation
    import MsgrAPI

    /// An isolated in-process relay for the encrypted UI proof. Unknown routes fail closed.
    final class PreviewUITestHTTP: @unchecked Sendable {
        private let lock = NSLock()
        private let host = "preview-\(UUID().uuidString.lowercased()).test"
        private var uploaded: Data?
        private var bundle: Data?
        private var submissions: [String: Data] = [:]
        private var groupSubmission: Data?
        private var served: [String] = []

        /// Every answered request as method, path and status (never a body), for a fixture's failure message.
        var servedRoutes: [String] {
            lock.withLock { served }
        }

        init() {
            PreviewUITestURLProtocol.register(self, host: host)
        }

        deinit { PreviewUITestURLProtocol.remove(host: host) }

        func client(aci: String) -> MsgrClient {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [PreviewUITestURLProtocol.self]
            guard let url = URL(string: "https://\(host)") else { preconditionFailure("invalid fixture URL") }
            return MsgrClient(
                baseURL: url, credential: DeviceCredential(aci: aci, deviceId: 1, password: "ui-proof"),
                session: URLSession(configuration: config)
            )
        }

        func setBundle(_ value: MsgrAPI.PreKeyBundle) throws {
            let bytes = try MsgrWire.makeEncoder().encode(value)
            lock.withLock { bundle = bytes }
        }

        func upload() throws -> PreKeyUpload {
            guard let bytes = lock.withLock({ uploaded }) else { throw URLError(.cannotDecodeContentData) }
            return try MsgrWire.makeDecoder().decode(PreKeyUpload.self, from: bytes)
        }

        func batch(to aci: String) throws -> OutgoingMessageBatch {
            guard let bytes = lock.withLock({ submissions[aci] }) else { throw URLError(.cannotDecodeContentData) }
            return try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: bytes)
        }

        func groupBatch() throws -> GroupMessageBatch {
            guard let bytes = lock.withLock({ groupSubmission }) else { throw URLError(.cannotDecodeContentData) }
            return try MsgrWire.makeDecoder().decode(GroupMessageBatch.self, from: bytes)
        }

        func response(_ request: URLRequest, body: Data?) -> (Int, Data) {
            let result = route(request, body: body)
            lock.withLock { served.append("\(request.httpMethod ?? "?") \(request.url?.path ?? "") \(result.0)") }
            return result
        }

        private func route(_ request: URLRequest, body: Data?) -> (Int, Data) {
            lock.withLock {
                let path = request.url?.path ?? ""
                if request.httpMethod == "PUT", path == "/v1/keys" {
                    uploaded = body
                    return (204, Data())
                }
                if request.httpMethod == "GET", path.hasPrefix("/v1/keys/"), let bundle {
                    return (200, bundle)
                }
                if request.httpMethod == "PUT", path.hasPrefix("/v1/messages/"), let body {
                    submissions[String(path.dropFirst("/v1/messages/".count))] = body
                    return (204, Data())
                }
                if request.httpMethod == "PUT", path.hasPrefix("/v1/groups/"), path.hasSuffix("/messages") {
                    groupSubmission = body
                    return (200, Data("{}".utf8))
                }
                if request.httpMethod == "GET", path == "/v1/messages" {
                    return (200, Data(#"{"messages":[],"more":false}"#.utf8))
                }
                if request.httpMethod == "DELETE", path.hasPrefix("/v1/messages/") {
                    return (204, Data())
                }
                return (404, Data())
            }
        }
    }

    private final class PreviewUITestURLProtocol: URLProtocol {
        private final class Registry: @unchecked Sendable {
            let lock = NSLock()
            var servers: [String: WeakServer] = [:]
        }

        private struct WeakServer { weak var value: PreviewUITestHTTP? }
        private static let registry = Registry()

        static func register(_ server: PreviewUITestHTTP, host: String) {
            registry.lock.withLock { registry.servers[host] = WeakServer(value: server) }
        }

        static func remove(host: String) {
            _ = registry.lock.withLock { registry.servers.removeValue(forKey: host) }
        }

        override static func canInit(with request: URLRequest) -> Bool {
            registry.lock.withLock { registry.servers[request.url?.host ?? ""]?.value != nil }
        }

        override static func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            let server = Self.registry.lock.withLock { Self.registry.servers[request.url?.host ?? ""]?.value }
            guard let server, let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
                return
            }
            let result = server.response(request, body: body())
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: result.0,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )
            else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: result.1)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        private func body() -> Data? {
            if let body = request.httpBody {
                return body
            }
            guard let stream = request.httpBodyStream else { return nil }
            stream.open()
            defer { stream.close() }
            var result = Data()
            var bytes = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&bytes, maxLength: bytes.count)
                guard count > 0 else { break }
                result.append(contentsOf: bytes.prefix(count))
            }
            return result
        }
    }
#endif
