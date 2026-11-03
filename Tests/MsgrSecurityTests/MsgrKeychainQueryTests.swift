import Foundation
import MsgrSecurity
import Security
import XCTest

/// Pins the attributes every `MsgrKeychain` add carries, on the pure query builder (the real Keychain needs an app
/// host; `KeychainAttributeTests` in the app target reads them back from the simulator's Keychain).
final class MsgrKeychainQueryTests: XCTestCase {
    private let data = Data([1, 2, 3])

    func testAddIsAfterFirstUnlockThisDeviceOnly() {
        let attributes = MsgrKeychain.addAttributes(service: "svc", account: "acct", data: data)
        XCTAssertEqual(
            attributes[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
    }

    /// MSGR-4.21-IOS: the app and its Notification Service Extension read the same items through one access group;
    /// the query that finds an item names none, so items an earlier build wrote are still found.
    func testAddNamesTheSharedAccessGroupWhenConfiguredAndTheQueryNamesNone() {
        let shared = MsgrKeychain.addAttributes(
            service: "svc", account: "acct", data: data, accessGroup: MsgrKeychain.sharedAccessGroup
        )
        XCTAssertEqual(shared[kSecAttrAccessGroup as String] as? String, "C7NXXNYHK8.com.jonathanecole.msgr")
        let local = MsgrKeychain.addAttributes(service: "svc", account: "acct", data: data)
        XCTAssertNil(local[kSecAttrAccessGroup as String])
        XCTAssertNil(MsgrKeychain.baseQuery(service: "svc", account: "acct")[kSecAttrAccessGroup as String])
        XCTAssertNil(MsgrKeychain().accessGroup, "the default (tests, an unentitled host) uses the process's group")
    }

    func testAddIsNeverSynchronizable() {
        let attributes = MsgrKeychain.addAttributes(service: "svc", account: "acct", data: data)
        XCTAssertEqual(attributes[kSecAttrSynchronizable as String] as? Bool, false)
    }

    func testAddUsesTheDataProtectionKeychainAndNamesTheItem() {
        let attributes = MsgrKeychain.addAttributes(service: "svc", account: "acct", data: data)
        XCTAssertEqual(attributes[kSecClass as String] as? String, kSecClassGenericPassword as String)
        XCTAssertEqual(attributes[kSecAttrService as String] as? String, "svc")
        XCTAssertEqual(attributes[kSecAttrAccount as String] as? String, "acct")
        XCTAssertEqual(attributes[kSecUseDataProtectionKeychain as String] as? Bool, true)
        XCTAssertEqual(attributes[kSecValueData as String] as? Data, data)
    }

    func testBaseQueryCarriesNoDataAndNoAccessibilityOverride() {
        let query = MsgrKeychain.baseQuery(service: "svc", account: "acct")
        XCTAssertNil(query[kSecValueData as String])
        XCTAssertNil(query[kSecAttrAccessible as String])
        XCTAssertEqual(query[kSecAttrAccount as String] as? String, "acct")
    }

    func testDefaultServiceIsTheBundleId() {
        XCTAssertEqual(MsgrKeychain().service, "com.jonathanecole.msgr")
    }

    /// Registration/database, three backup keys and an unfinished-enrollment marker; never a PIN.
    func testItemsAreTheNamedAccountsAndNoPin() {
        XCTAssertEqual(
            KeychainItem.allCases.map(\.rawValue),
            [
                "deviceCredential", "identityKeyPair", "registrationId", "dbKey",
                "backupId", "backupAuthKey", "backupArchiveKey", "backupEnrollmentPending",
            ]
        )
        XCTAssertFalse(KeychainItem.allCases.contains { $0.rawValue.lowercased().contains("pin") })
    }
}
