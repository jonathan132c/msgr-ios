import Foundation

/// A `KeychainStoring` held in process memory: the store behind every `swift test` suite (the real Keychain needs an
/// app host) and behind the DEBUG-only UI-test launch seam. It holds the same contract as `MsgrKeychain` — replace
/// on set, nil when absent, idempotent delete — and never fails. Never used for a real credential in a release build.
///
/// MSGR-4.21-IOS: it also models each item's accessibility class, so the keychain migration is testable without a
/// device: `set` writes the item's class (`MsgrKeychain.accessibility(account:)`), `seedLegacy` plants an item as an
/// earlier build wrote it, and `migrateAccessibility` moves a legacy SHARED item to the shared class without touching
/// its bytes (an app-only item is never moved, as in `MsgrKeychain`).
public final class InMemoryKeychain: KeychainStoring, KeychainAccessibilityMigrating, @unchecked Sendable {
    /// The class an item seeded by `seedLegacy` reads back as (the pre-MSGR-4.21-IOS WhenUnlockedThisDeviceOnly).
    public static let legacyAccessibility = "legacy-when-unlocked-this-device-only"

    private let lock = NSLock()
    private var items: [String: Data]
    private var classes: [String: String]

    /// `seed` maps account names to their initial bytes, written with the current class.
    public init(seed: [String: Data] = [:]) {
        items = seed
        classes = Dictionary(uniqueKeysWithValues: seed.keys.map { ($0, MsgrKeychain.accessibility(account: $0)) })
    }

    public func set(_ data: Data, account: String) throws(KeychainError) {
        lock.withLock {
            items[account] = data
            classes[account] = MsgrKeychain.accessibility(account: account)
        }
    }

    public func get(account: String) throws(KeychainError) -> Data? {
        lock.withLock { items[account] }
    }

    public func delete(account: String) throws(KeychainError) {
        lock.withLock {
            _ = items.removeValue(forKey: account)
            _ = classes.removeValue(forKey: account)
        }
    }

    /// Every account currently holding a value, sorted; for tests asserting "no partial item".
    public var accounts: [String] {
        lock.withLock { items.keys.sorted() }
    }

    /// Plants `data` as an earlier build wrote it (the legacy accessibility class).
    public func seedLegacy(_ data: Data, account: String) {
        lock.withLock {
            items[account] = data
            classes[account] = Self.legacyAccessibility
        }
    }

    /// The accessibility class `account`'s item carries, nil when absent.
    public func accessibility(account: String) -> String? {
        lock.withLock { classes[account] }
    }

    public func migrateAccessibility(account: String) throws(KeychainError) -> Bool {
        guard MsgrKeychain.isShared(account: account) else { return false }
        return lock.withLock {
            guard items[account] != nil, classes[account] != MsgrKeychain.sharedAccessibility else { return false }
            classes[account] = MsgrKeychain.sharedAccessibility
            return true
        }
    }
}
