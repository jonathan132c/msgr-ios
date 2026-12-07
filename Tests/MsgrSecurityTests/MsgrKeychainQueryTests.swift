import Foundation
import MsgrSecurity
import Security
import XCTest

/// Pins the attributes every `MsgrKeychain` add carries, on the pure query builder (the real Keychain needs an app
/// host; `KeychainAttributeTests` in the app target reads them back from the simulator's Keychain).
final class MsgrKeychainQueryTests: XCTestCase {
    private let data = Data([1, 2, 3])

    /// MSGR-4.21-IOS: the items the Notification Service Extension reads are AfterFirstUnlockThisDeviceOnly.
    func testSharedItemsAreAfterFirstUnlockThisDeviceOnly() {
        for item in KeychainItem.allCases where item.isSharedWithExtension {
            let attributes = MsgrKeychain.addAttributes(service: "svc", account: item.rawValue, data: data)
            XCTAssertEqual(
                attributes[kSecAttrAccessible as String] as? String,
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String,
                item.rawValue
            )
        }
    }

    /// Every other account (the backup keys, an unknown one) keeps WhenUnlockedThisDeviceOnly and names no group.
    func testAppOnlyAccountsStayWhenUnlockedThisDeviceOnlyOutsideTheSharedGroup() {
        let attributes = MsgrKeychain.addAttributes(
            service: "svc", account: "acct", data: data, accessGroup: MsgrKeychain.sharedAccessGroup
        )
        XCTAssertEqual(
            attributes[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
        )
        XCTAssertNil(attributes[kSecAttrAccessGroup as String])
    }

    /// MSGR-4.21-IOS: the app and its Notification Service Extension read the shared items through one access group;
    /// the query that finds an item names none, so items an earlier build wrote are still found.
    func testAddNamesTheSharedAccessGroupWhenConfiguredAndTheQueryNamesNone() {
        let account = KeychainItem.dbKey.rawValue
        let shared = MsgrKeychain.addAttributes(
            service: "svc", account: account, data: data, accessGroup: MsgrKeychain.sharedAccessGroup
        )
        XCTAssertEqual(shared[kSecAttrAccessGroup as String] as? String, "C7NXKNYHK8.com.jonathanecole.msgr.shared")
        let local = MsgrKeychain.addAttributes(service: "svc", account: account, data: data)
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
