import Foundation

/// A keychain that can move an item written by an earlier build to the current accessibility class in place.
///
/// Invariant every conformer holds: `migrateAccessibility` never changes an item's bytes and never deletes it; it
/// answers false for an absent item, one that is already current or one that is not shared with the extension, so
/// running it again is a no-op.
public protocol KeychainAccessibilityMigrating: Sendable {
    /// True when `account`'s item was moved to the current class; false when absent, current or app-only.
    func migrateAccessibility(account: String) throws(KeychainError) -> Bool
}

/// MSGR-4.21-IOS: the one-time upgrade of the items the Notification Service Extension needs
/// (`KeychainItem.isSharedWithExtension`: the database key, identity and registration material) from
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` to `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` and into the
/// shared access group, so the extension can read them while the phone is locked after its first unlock. Every other
/// item (the secure-backup keys) is left exactly as it is.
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

    /// The items the migration moves: exactly those the extension reads, with `deviceCredential` LAST. It is the
    /// commit marker (`CredentialStore` writes it last too): the extension, which sees only the shared group, must
    /// never find the credential there without its keys, or it reads the account as corrupt and deletes it.
    public static let items = KeychainItem.allCases.filter { $0.isSharedWithExtension && $0 != .deviceCredential }
        + [.deviceCredential]

    /// Migrates every shared `KeychainItem` that `keychain` holds; never throws (a failure defers that item).
    /// `deviceCredential` moves only once every other shared item has: while any of them is deferred, it is deferred
    /// too, untouched, and retried at the next launch.
    @discardableResult
    public static func run(on keychain: any KeychainAccessibilityMigrating) -> Report {
        var migrated: [KeychainItem] = []
        var deferred: [KeychainItem] = []
        for item in items {
            if item == .deviceCredential, !deferred.isEmpty {
                deferred.append(item)
                continue
            }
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
