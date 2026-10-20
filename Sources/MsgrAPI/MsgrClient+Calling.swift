import Foundation

/// The calling route (MSGR-8.3-IOS over MSGR-8.1-SERVER), device-auth. Like every route here it never logs: the TURN
/// password is a credential for its whole ttl.
public extension MsgrClient {
    /// `GET /calling/turn`: time-limited TURN credentials and the relay URIs (plain and TLS). Fetched before a peer
    /// connection is created; MsgrProtocol's `TurnCredentialCache` reuses them until `ttl − 60 s`.
    func turnCredentials() async throws(MsgrAPIError) -> TurnCredentials {
        try await send(.get, ["calling", "turn"], auth: .device)
    }
}
