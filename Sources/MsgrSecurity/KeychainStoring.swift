import Foundation

/// Byte storage keyed by account name: the one seam every credential write goes through.
///
/// Invariants every conformer holds: `set` replaces any existing value for the account; `get` returns nil (not an
/// error) when the account holds nothing; `delete` is idempotent — deleting an absent account succeeds. A failure is
/// always a `KeychainError`, never a crash. `MsgrKeychain` is the real Keychain; `InMemoryKeychain` backs tests and the
/// DEBUG UI-test seam.
public protocol KeychainStoring: Sendable {
    func set(_ data: Data, account: String) throws(KeychainError)
    func get(account: String) throws(KeychainError) -> Data?
    func delete(account: String) throws(KeychainError)
}

/// Why a Keychain call failed. Carries only the `OSStatus`, never the account's data.
public enum KeychainError: Error, Equatable, Sendable {
    case unexpectedStatus(Int32)
}

public extension KeychainStoring {
    /// `set` keyed by a named item.
    func set(_ data: Data, for item: KeychainItem) throws(KeychainError) {
        try set(data, account: item.rawValue)
    }

    /// `get` keyed by a named item.
    func get(_ item: KeychainItem) throws(KeychainError) -> Data? {
        try get(account: item.rawValue)
    }

    /// `delete` keyed by a named item.
    func delete(_ item: KeychainItem) throws(KeychainError) {
        try delete(account: item.rawValue)
    }
}
