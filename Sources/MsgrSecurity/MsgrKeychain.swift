import Foundation
import Security

/// The real Keychain: generic-password items under one service, one account per `KeychainItem`.
///
/// Invariants: every item is `kSecAttrSynchronizable = false` (never in iCloud Keychain),
/// `kSecUseDataProtectionKeychain = true` (the iOS-style keychain on macOS too) and ThisDeviceOnly.
/// MSGR-4.21-IOS splits the items in two (`KeychainItem.isSharedWithExtension`): the ones the Notification
/// Service Extension decrypts with (database key, identity, registration id, device credential) are added
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` — readable while the device is locked AFTER its first
/// unlock since boot, the class Signal uses — and, when an `accessGroup` is configured, into that group
/// (`sharedAccessGroup`, the only keychain group the extension's entitlement names). Every other item (the
/// MSGR-9.3-IOS secure-backup keys, any unknown account) keeps `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
/// and names no group, so it lands in the app's default group, which the extension cannot read. `set` deletes
/// then adds, so the class is re-asserted on every write instead of inheriting an older item's;
/// `migrateAccessibility` moves a shared item written by an earlier build to its class and group in place
/// (`SecItemUpdate`, never delete-then-add, so a crash can never lose the item) and never touches any other
/// item. The query builders are pure statics so those attributes are unit-tested without a Keychain. Nothing
/// here logs.
public struct MsgrKeychain: KeychainStoring, KeychainAccessibilityMigrating {
    /// The default `kSecAttrService`: the app's bundle id.
    public static let defaultService = "com.jonathanecole.msgr"

    /// MSGR-4.21-IOS: the keychain access group the app and its Notification Service Extension share — the
    /// `keychain-access-groups` entry `$(AppIdentifierPrefix)com.jonathanecole.msgr.shared` on team C7NXKNYHK8. It is
    /// NOT the app's default group (`$(AppIdentifierPrefix)com.jonathanecole.msgr`, listed first by the app only), so
    /// an item that names no group — every app-only item — stays out of the extension's reach.
    public static let sharedAccessGroup = "C7NXKNYHK8.com.jonathanecole.msgr.shared"

    /// The class of the items the extension needs (`KeychainItem.isSharedWithExtension`).
    public static let sharedAccessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
    /// The class of every other item: unchanged from before MSGR-4.21-IOS.
    public static let appOnlyAccessibility = kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String

    public let service: String
    /// The access group every SHARED item's add names; nil uses the process's default group (tests, an unentitled
    /// host). App-only items never name it.
    public let accessGroup: String?

    public init(service: String = MsgrKeychain.defaultService, accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    /// Whether `account` is one of the items the extension reads (an unknown account is not).
    public static func isShared(account: String) -> Bool {
        KeychainItem(rawValue: account)?.isSharedWithExtension ?? false
    }

    /// The accessibility class `account`'s item is written with.
    public static func accessibility(account: String) -> String {
        isShared(account: account) ? sharedAccessibility : appOnlyAccessibility
    }

    /// The query that names one item: class, service, account, data-protection keychain. It names no access group, so
    /// it finds an item in any group the process may read (an item an earlier build wrote included).
    public static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    /// The `SecItemAdd` attributes for one item: the base query plus the data, the item's accessibility class,
    /// synchronizable = false and — for a shared item only — the given access group.
    public static func addAttributes(
        service: String,
        account: String,
        data: Data,
        accessGroup: String? = nil
    ) -> [String: Any] {
        var attributes = baseQuery(service: service, account: account)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = accessibility(account: account)
        attributes[kSecAttrSynchronizable as String] = false
        if let accessGroup, isShared(account: account) {
            attributes[kSecAttrAccessGroup as String] = accessGroup
        }
        return attributes
    }

    /// The `SecItemUpdate` attributes `migrateAccessibility` writes for a shared item: its class and, when given, the
    /// group.
    public static func migrationAttributes(accessGroup: String?) -> [String: Any] {
        var attributes: [String: Any] = [kSecAttrAccessible as String: sharedAccessibility]
        if let accessGroup {
            attributes[kSecAttrAccessGroup as String] = accessGroup
        }
        return attributes
    }

    public func set(_ data: Data, account: String) throws(KeychainError) {
        try delete(account: account)
        let attributes = Self.addAttributes(service: service, account: account, data: data, accessGroup: accessGroup)
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw .unexpectedStatus(status) }
    }

    public func get(account: String) throws(KeychainError) -> Data? {
        var query = Self.baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { throw .unexpectedStatus(errSecInternalError) }
            return data
        case errSecItemNotFound:
            return nil
        default:
            throw .unexpectedStatus(status)
        }
    }

    public func delete(account: String) throws(KeychainError) {
        let status = SecItemDelete(Self.baseQuery(service: service, account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .unexpectedStatus(status) }
    }

    /// Moves a shared `account`'s item to the shared class (and the configured group) in place. False when the item is
    /// absent, already current, or not one the extension reads (an app-only item is never touched). A WhenUnlocked
    /// item cannot be read while the device is locked: that read error is thrown and the item is left as it is, for
    /// the next launch to retry.
    public func migrateAccessibility(account: String) throws(KeychainError) -> Bool {
        guard Self.isShared(account: account) else { return false }
        var query = Self.baseQuery(service: service, account: account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            break
        case errSecItemNotFound:
            return false
        default:
            throw .unexpectedStatus(status)
        }
        guard let attributes = result as? [String: Any] else { throw .unexpectedStatus(errSecInternalError) }
        let currentClass = attributes[kSecAttrAccessible as String] as? String
        let currentGroup = attributes[kSecAttrAccessGroup as String] as? String
        let groupIsCurrent = accessGroup == nil || currentGroup == accessGroup
        guard currentClass != Self.sharedAccessibility || !groupIsCurrent else { return false }
        let update = SecItemUpdate(
            Self.baseQuery(service: service, account: account) as CFDictionary,
            Self.migrationAttributes(accessGroup: accessGroup) as CFDictionary
        )
        guard update == errSecSuccess else { throw .unexpectedStatus(update) }
        return true
    }
}
