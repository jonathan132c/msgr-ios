/// Why publishing or refreshing prekeys stopped. Payload-free on purpose (beyond an HTTP status): no case carries a
/// key,
/// an id, an aci or an underlying error description, so it can be shown or reported without leaking.
public enum PreKeyFailure: Error, Equatable, Sendable {
    /// `PUT /keys` answered 409 `IDENTITY_KEY_MISMATCH`: the server holds a different identity key for this account.
    /// Fatal — only re-registering recovers.
    case identityMismatch
    /// The Keychain holds no identity, or the server no longer accepts this device's credential (401).
    case notRegistered
    /// The Keychain is unavailable or the encrypted database could not be read or written
    /// (including an exhausted prekey id space).
    case storage
    /// LibSignalClient could not generate or encode a key record.
    case keyGenerationFailed
    /// A Kyber public key did not serialize as libsignal's 1569-byte, 0x08-prefixed form; nothing was sent.
    case unexpectedKeyEncoding
    /// The server refused the request with a status no retry can fix.
    case rejected(status: Int)
    /// The calling task was cancelled while waiting to retry.
    case cancelled
}
