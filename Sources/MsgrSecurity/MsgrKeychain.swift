import Foundation
import Security

/// The real Keychain: generic-password items under one service, one account per `KeychainItem`.
///
/// Invariants: every item is added with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` (never readable while the
/// device is locked, never in a backup or on another device), `kSecAttrSynchronizable = false` (never in iCloud
/// Keychain) and `kSecUseDataProtectionKeychain = true` (the iOS-style keychain on macOS too). `set` deletes then
/// adds, so the accessibility class is re-asserted on every write instead of inheriting an older item's. The query
/// builders are pure statics so those attributes are unit-tested without a Keychain. Nothing here logs.
public struct MsgrKeychain: KeychainStoring {
    /// The default `kSecAttrService`: the app's bundle id.
    public static let defaultService = "com.jonathanecole.msgr"

    public let service: String

    public init(service: String = MsgrKeychain.defaultService) {
        self.service = service
    }

    /// The query that names one item: class, service, account, data-protection keychain.
    public static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    /// The `SecItemAdd` attributes for one item: the base query plus the data, the ThisDeviceOnly accessibility
    /// class and synchronizable = false.
    public static func addAttributes(service: String, account: String, data: Data) -> [String: Any] {
        var attributes = baseQuery(service: service, account: account)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecAttrSynchronizable as String] = false
        return attributes
    }

    public func set(_ data: Data, account: String) throws(KeychainError) {
        try delete(account: account)
        let status = SecItemAdd(Self.addAttributes(service: service, account: account, data: data) as CFDictionary, nil)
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
}
