import Foundation
import MsgrCore
import Network
import Security

enum LinkPreviewTLS {
    static func exchange(_ url: URL, address: String, cap: Int) async throws -> LinkPreviewHTTPResponse {
        let operation = try Operation(url: url, address: address, cap: cap)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            operation.start()
            return try await operation.result.value()
        } onCancel: {
            operation.cancel()
        }
    }

    /// NW callbacks and connection state live on one serial queue; only the result gate crosses queues.
    final class Operation: @unchecked Sendable {
        let result = LinkPreviewAsyncResult<LinkPreviewHTTPResponse>()
        private let queue: DispatchQueue
        private let cancellationLock = NSLock()
        private var cancelled = false
        private let connection: NWConnection
        private let request: Data
        private let cap: Int
        private var bytes = Data()
        private var finished = false
        private var sent = false

        init(
            url: URL, address: String, cap: Int,
            queue: DispatchQueue = DispatchQueue(label: "msgr.link-preview.tls")
        ) throws {
            self.queue = queue
            let endpoint: NWEndpoint.Host
            if let ipv4 = IPv4Address(address) {
                endpoint = .ipv4(ipv4)
            } else if let ipv6 = IPv6Address(address) {
                endpoint = .ipv6(ipv6)
            } else {
                throw LinkPreviewFetchFailure.refusedTarget
            }
            guard let host = url.host(percentEncoded: false),
                  let port = NWEndpoint.Port(rawValue: UInt16(exactly: url.port ?? 443) ?? 0),
                  port.rawValue != 0, !LinkPreviewRules.isRefusedHost(address),
                  host.utf8.allSatisfy({ $0 > 32 && $0 < 127 })
            else {
                throw LinkPreviewFetchFailure.refusedTarget
            }
            let hostname = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, hostname)
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
                let reference = sec_trust_copy_ref(trust).takeRetainedValue()
                let policy = SecPolicyCreateSSL(true, hostname as CFString)
                guard SecTrustSetPolicies(reference, policy) == errSecSuccess,
                      SecTrustSetNetworkFetchAllowed(reference, false) == errSecSuccess
                else {
                    complete(false)
                    return
                }
                complete(SecTrustEvaluateWithError(reference, nil))
            }, queue)
            connection = NWConnection(host: endpoint, port: port, using: NWParameters(tls: tls))
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let path = components.map { $0.percentEncodedPath.isEmpty ? "/" : $0.percentEncodedPath } ?? "/"
            let query = components?.percentEncodedQuery.map { "?" + $0 } ?? ""
            let authority = host + (url.port.map { ":\($0)" } ?? "")
            request = Data(("GET \(path)\(query) HTTP/1.1\r\nHost: \(authority)\r\n"
                    + "Accept: text/html,application/xhtml+xml,image/*\r\n"
                    + "Accept-Encoding: identity\r\nConnection: close\r\n\r\n").utf8)
            self.cap = cap
        }

        func start() {
            queue.async { [self] in
                cancellationLock.withLock {
                    guard !cancelled, !finished else { return }
                    connection.stateUpdateHandler = { [weak self] state in self?.stateChanged(state) }
                    connection.start(queue: queue)
                }
            }
        }

        func cancel() {
            cancellationLock.withLock { cancelled = true }
            result.finish(.failure(CancellationError()))
            connection.cancel()
            queue.async { [self] in finish(.failure(CancellationError())) }
        }

        private func stateChanged(_ state: NWConnection.State) {
            switch state {
            case .ready:
                cancellationLock.withLock {
                    guard !cancelled, !sent, !finished else { return }
                    sent = true
                    connection.send(content: request, completion: .contentProcessed { [weak self] error in
                        guard let self, !finished else { return }
                        if let error {
                            finish(.failure(error))
                        } else {
                            receive()
                        }
                    })
                }
            // A pinned attempt cannot recover by changing endpoints. TLS rejection may enter
            // waiting rather than failed; end it so the validated-address loop can proceed.
            case let .failed(error), let .waiting(error): finish(.failure(error))
            case .cancelled: finish(.failure(CancellationError()))
            default: break
            }
        }

        private func receive() {
            guard !finished else { return }
            connection
                .receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, eof, error in
                    guard let self, !finished else { return }
                    do {
                        if let error {
                            throw error
                        }
                        if let data {
                            bytes.append(data)
                        }
                        guard bytes.count <= cap + 64 * 1024 else { throw LinkPreviewFetchFailure.tooLarge }
                        if let response = try LinkPreviewHTTP.decode(bytes, eof: eof, cap: cap) {
                            finish(.success(response))
                        } else {
                            receive()
                        }
                    } catch { finish(.failure(error)) }
                }
        }

        private func finish(_ outcome: Result<LinkPreviewHTTPResponse, any Error>) {
            guard !finished else { return }
            finished = true
            connection.stateUpdateHandler = nil
            connection.cancel()
            result.finish(outcome)
        }
    }
}
