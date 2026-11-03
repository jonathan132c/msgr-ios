import Foundation

/// A keychain that can move an item written by an earlier build to the current accessibility class in place.
///
/// Invariant every conformer holds: `migrateAccessibility` never changes an item's bytes and never deletes it; it
/// answers false for an absent item or one that is already current, so running it again is a no-op.
public protocol KeychainAccessibilityMigrating: Sendable {
    /// True when `account`'s item was moved to the current class; false when absent or already current.
    func migrateAccessibility(account: String) throws(KeychainError) -> Bool
}

/// MSGR-4.21-IOS: the one-time upgrade of every `KeychainItem` from `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` to
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (and into the shared access group), so the Notification Service
/// Extension can read the database key and the identity material while the phone is locked after its first unlock.
///
/// Run at every app launch: an item that cannot be read yet (a locked device still holds WhenUnlocked items) is left
/// as it is and retried at the next launch; an item already current is untouched, so the run is idempotent. Nothing
/// here logs; the report names items, never their bytes.
public enum KeychainAccessibilityMigration {
    /// What one run did.
    public struct Report: Equatable, Sendable {
        /// The items moved to the current class by this run.
        public let migrated: [KeychainItem]
        /// The items that could not be read or updated (retried at the next launch).
        public let deferred: [KeychainItem]
    }

    /// Migrates every `KeychainItem` that `keychain` holds; never throws (a failure defers that item).
    @discardableResult
    public static func run(on keychain: any KeychainAccessibilityMigrating) -> Report {
        var migrated: [KeychainItem] = []
        var deferred: [KeychainItem] = []
        for item in KeychainItem.allCases {
            do {
                if try keychain.migrateAccessibility(account: item.rawValue) {
                    migrated.append(item)
                }
            } catch {
                deferred.append(item)
            }
        }
        return Report(migrated: migrated, deferred: deferred)
    }
}
