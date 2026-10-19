import Foundation
import MsgrAPI

/// Why a call could not get TURN credentials. Payload-free.
public enum TurnFetchFailure: Error, Equatable, Sendable {
    /// `GET /calling/turn` did not complete (offline, a non-2xx, no credential).
    case network
}

/// The TURN credentials calls use (MSGR-8.3-IOS): fetched from `GET /calling/turn` before a peer connection is created
/// and reused until `ttl − 60 s` after they were fetched, so a credential is never handed to WebRTC in its last minute.
///
/// Invariants: the age is measured on the injected clock (`PreKeyClock`), never a sleep; at exactly `ttl − 60 s` the
/// cache refetches; overlapping callers share the one fetch in flight; a failed fetch is not cached. Holds the
/// credentials in memory only and never logs them.
public actor TurnCredentialCache {
    /// How long before expiry cached credentials stop being reused.
    public static let expiryMargin: TimeInterval = 60

    private let client: MsgrClient
    private let clock: PreKeyClock
    private var cached: (credentials: TurnCredentials, fetchedAt: Date)?
    private var inFlight: Task<Result<TurnCredentials, TurnFetchFailure>, Never>?

    public init(client: MsgrClient, clock: PreKeyClock = .system) {
        self.client = client
        self.clock = clock
    }

    /// The cached credentials while they are younger than `ttl − 60 s`, else freshly fetched ones.
    public func credentials() async throws(TurnFetchFailure) -> TurnCredentials {
        let now = clock.now()
        if let cached, now.timeIntervalSince(cached.fetchedAt) < Self.reuseWindow(ttl: cached.credentials.ttl) {
            return cached.credentials
        }
        if let inFlight {
            return try await inFlight.value.get()
        }
        let client = client
        let fetch = Task { () -> Result<TurnCredentials, TurnFetchFailure> in
            do {
                return try await .success(client.turnCredentials())
            } catch {
                return .failure(.network)
            }
        }
        inFlight = fetch
        let result = await fetch.value
        inFlight = nil
        if case let .success(credentials) = result {
            cached = (credentials, now)
        }
        return try result.get()
    }

    /// Drops the cached credentials (the account changed).
    public func invalidate() {
        cached = nil
    }

    /// How long credentials with `ttl` seconds are reused: `ttl − 60 s`, never negative.
    static func reuseWindow(ttl: Int) -> TimeInterval {
        max(0, TimeInterval(ttl) - expiryMargin)
    }
}
