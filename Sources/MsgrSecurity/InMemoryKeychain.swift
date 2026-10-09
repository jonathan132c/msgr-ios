import Foundation

/// A `KeychainStoring` held in process memory: the store behind every `swift test` suite (the real Keychain needs an
/// app host) and behind the DEBUG-only UI-test launch seam. It holds the same contract as `MsgrKeychain` — replace
/// on set, nil when absent, idempotent delete — and never fails. Never used for a real credential in a release build.
public final class InMemoryKeychain: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data]

    /// `seed` maps account names to their initial bytes.
    public init(seed: [String: Data] = [:]) {
        items = seed
    }

    public func set(_ data: Data, account: String) throws(KeychainError) {
        lock.withLock { items[account] = data }
    }

    public func get(account: String) throws(KeychainError) -> Data? {
        lock.withLock { items[account] }
    }

    public func delete(account: String) throws(KeychainError) {
        _ = lock.withLock { items.removeValue(forKey: account) }
    }

    /// Every account currently holding a value, sorted; for tests asserting "no partial item".
    public var accounts: [String] {
        lock.withLock { items.keys.sorted() }
    }
}
