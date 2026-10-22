import Darwin
import Foundation
import MsgrCore
import Network

struct LinkPreviewHTTPResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data
}

protocol LinkPreviewRequesting: Sendable {
    func response(for url: URL, cap: Int) async throws -> LinkPreviewHTTPResponse
}

/// Resolve once, refuse every nonpublic result, and connect to a parsed literal. The original name
/// is retained solely for HTTP Host, TLS SNI, and strict system certificate hostname verification.
struct LinkPreviewPinnedTransport: LinkPreviewRequesting {
    typealias Resolver = @Sendable (String) async throws -> [String]
    typealias Exchange = @Sendable (URL, String, Int) async throws -> LinkPreviewHTTPResponse
    let resolve: Resolver
    let exchange: Exchange

    init(
        resolve: @escaping Resolver = LinkPreviewDNS.resolve,
        exchange: @escaping Exchange = LinkPreviewTLS.exchange
    ) {
        self.resolve = resolve
        self.exchange = exchange
    }

    func response(for url: URL, cap: Int) async throws -> LinkPreviewHTTPResponse {
        guard LinkPreviewRules.isFetchable(url), let host = url.host(percentEncoded: false) else {
            throw LinkPreviewFetchFailure.refusedTarget
        }
        let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let addresses = literal(name) ? [name] : try await resolve(name)
        try Task.checkCancellation()
        guard !addresses.isEmpty, addresses.allSatisfy({ literal($0) && !LinkPreviewRules.isRefusedHost($0) }) else {
            throw LinkPreviewFetchFailure.refusedTarget
        }
        var lastFailure: any Error = LinkPreviewFetchFailure.network
        for address in addresses {
            try Task.checkCancellation()
            do {
                return try await exchange(url, address, cap)
            } catch {
                try Task.checkCancellation()
                if error is CancellationError {
                    throw error
                }
                if let failure = error as? LinkPreviewFetchFailure, failure != .network {
                    throw failure
                }
                lastFailure = error
            }
        }
        throw lastFailure
    }

    private func literal(_ address: String) -> Bool {
        IPv4Address(address) != nil || IPv6Address(address) != nil
    }
}

/// A resolver may finish after cancellation, but its result cannot start a connection or keep the
/// caller's timeout task group alive. Neither this resolver nor its completion performs any HTTP.
enum LinkPreviewDNS {
    static func resolve(_ host: String) async throws -> [String] {
        let result = LinkPreviewAsyncResult<[String]>()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            DispatchQueue.global(qos: .utility).async {
                var hints = addrinfo()
                hints.ai_family = AF_UNSPEC
                hints.ai_socktype = SOCK_STREAM
                hints.ai_protocol = IPPROTO_TCP
                var first: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, nil, &hints, &first) == 0 else {
                    result.finish(.failure(LinkPreviewFetchFailure.network))
                    return
                }
                defer {
                    if let first {
                        freeaddrinfo(first)
                    }
                }
                var addresses: [String] = []
                var current = first
                while let entry = current {
                    var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let code = getnameinfo(
                        entry.pointee.ai_addr, entry.pointee.ai_addrlen,
                        &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST
                    )
                    if code == 0 {
                        addresses.append(String(cString: buffer))
                    }
                    current = entry.pointee.ai_next
                }
                result.finish(.success(addresses))
            }
            return try await result.value()
        } onCancel: {
            result.finish(.failure(CancellationError()))
        }
    }
}

/// Exactly one terminal result, including cancellation before continuation installation.
final class LinkPreviewAsyncResult<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value, any Error>?
    private var continuation: CheckedContinuation<Value, any Error>?

    func value() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            let ready: Result<Value, any Error>? = lock.withLock {
                if let result {
                    return result
                }
                self.continuation = continuation
                return nil
            }
            if let ready {
                continuation.resume(with: ready)
            }
        }
    }

    func finish(_ result: Result<Value, any Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<Value, any Error>? in
            guard self.result == nil else { return nil }
            self.result = result
            let waiting = continuation
            continuation = nil
            return waiting
        }
        waiting?.resume(with: result)
    }
}
