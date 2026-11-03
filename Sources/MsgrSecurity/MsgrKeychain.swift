import Foundation
import Security

/// The real Keychain: generic-password items under one service, one account per `KeychainItem`.
///
/// Invariants: every item is added with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (MSGR-4.21-IOS: readable
/// while the device is locked AFTER its first unlock since boot, so the Notification Service Extension can decrypt a
/// pushed message — the class Signal uses; still never in a backup or on another device), `kSecAttrSynchronizable =
/// false` (never in iCloud Keychain) and `kSecUseDataProtectionKeychain = true` (the iOS-style keychain on macOS too).
/// When an `accessGroup` is configured (the app and its extension: `sharedAccessGroup`) every add names it, so both
/// processes read the same items. `set` deletes then adds, so the accessibility class is re-asserted on every write
/// instead of inheriting an older item's; `migrateAccessibility` moves an item written by an earlier build to the
/// current class in place (`SecItemUpdate`, never delete-then-add, so a crash can never lose the item). The query
/// builders are pure statics so those attributes are unit-tested without a Keychain. Nothing here logs.
public struct MsgrKeychain: KeychainStoring, KeychainAccessibilityMigrating {
    /// The default `kSecAttrService`: the app's bundle id.
    public static let defaultService = "com.jonathanecole.msgr"

    /// MSGR-4.21-IOS: the keychain access group the app and its Notification Service Extension share — the
    /// `keychain-access-groups` entitlement `$(AppIdentifierPrefix)com.jonathanecole.msgr` on team C7NXXNYHK8. It is
    /// also the app's former default group (its application identifier), so items written before the entitlement
    /// existed are already in it.
    public static let sharedAccessGroup = "C7NXXNYHK8.com.jonathanecole.msgr"

    /// The accessibility class every item carries.
    public static let accessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String

    public let service: String
    /// The access group every add names; nil uses the process's default group (tests, an unentitled host).
    public let accessGroup: String?

    public init(service: String = MsgrKeychain.defaultService, accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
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

    /// The `SecItemAdd` attributes for one item: the base query plus the data, the AfterFirstUnlockThisDeviceOnly
    /// accessibility class, synchronizable = false and, when given, the shared access group.
    public static func addAttributes(
        service: String,
        account: String,
        data: Data,
        accessGroup: String? = nil
    ) -> [String: Any] {
        var attributes = baseQuery(service: service, account: account)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = accessibility
        attributes[kSecAttrSynchronizable as String] = false
        if let accessGroup {
            attributes[kSecAttrAccessGroup as String] = accessGroup
        }
        return attributes
    }

    /// The `SecItemUpdate` attributes `migrateAccessibility` writes: the current class and, when given, the group.
    public static func migrationAttributes(accessGroup: String?) -> [String: Any] {
        var attributes: [String: Any] = [kSecAttrAccessible as String: accessibility]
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

    /// Moves `account`'s item to the current accessibility class (and the configured group) in place. False when the
    /// item is absent or already current. A WhenUnlocked item cannot be read while the device is locked: that read
    /// error is thrown and the item is left as it is, for the next launch to retry.
    public func migrateAccessibility(account: String) throws(KeychainError) -> Bool {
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
        guard currentClass != Self.accessibility || !groupIsCurrent else { return false }
        let update = SecItemUpdate(
            Self.baseQuery(service: service, account: account) as CFDictionary,
            Self.migrationAttributes(accessGroup: accessGroup) as CFDictionary
        )
        guard update == errSecSuccess else { throw .unexpectedStatus(update) }
        return true
    }
}
