import Foundation
@testable import MsgrSecurity
import Security
import XCTest

/// MSGR-9.3-IOS: the secure-backup items are Keychain items written by `MsgrKeychain` and never synchronized, and the
/// recovery key itself is not an item. MSGR-4.21-IOS lowered only the items the Notification Service Extension needs
/// to AfterFirstUnlock and shared them with it: the backup items stay WhenUnlockedThisDeviceOnly, in the app's own
/// access group, and out of the accessibility migration — the extension never reads them.
final class BackupKeychainItemTests: XCTestCase {
    private static let backupItems: [KeychainItem] = [
        .backupId, .backupAuthKey, .backupArchiveKey, .backupEnrollmentPending,
    ]

    func testTheBackupItemsAreTheOnlyNewAccounts() {
        XCTAssertEqual(
            KeychainItem.allCases.map(\.rawValue),
            [
                "deviceCredential", "identityKeyPair", "registrationId", "dbKey",
                "backupId", "backupAuthKey", "backupArchiveKey", "backupEnrollmentPending",
            ]
        )
        XCTAssertFalse(KeychainItem.allCases.contains { $0.rawValue.lowercased().contains("recovery") })
    }

    func testEveryBackupItemIsWrittenWhenUnlockedThisDeviceOnlyAndNeverSynchronized() {
        for item in Self.backupItems {
            let query = MsgrKeychain.addAttributes(
                service: MsgrKeychain.defaultService,
                account: item.rawValue,
                data: Data([1, 2, 3])
            )
            XCTAssertEqual(
                query[kSecAttrAccessible as String] as? String,
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
                item.rawValue
            )
            XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false, item.rawValue)
            XCTAssertEqual(query[kSecAttrAccount as String] as? String, item.rawValue)
        }
    }

    /// Even a keychain configured with the shared group (the app's) never writes a backup item into it.
    func testNoBackupItemIsWrittenIntoTheGroupSharedWithTheExtension() {
        for item in Self.backupItems {
            let query = MsgrKeychain.addAttributes(
                service: MsgrKeychain.defaultService,
                account: item.rawValue,
                data: Data([1, 2, 3]),
                accessGroup: MsgrKeychain.sharedAccessGroup
            )
            XCTAssertNil(query[kSecAttrAccessGroup as String], item.rawValue)
        }
    }

    /// An upgraded install's backup items keep their class: the migration neither reports nor moves them.
    func testTheMigrationLeavesTheBackupItemsAlone() {
        let keychain = InMemoryKeychain()
        for item in Self.backupItems {
            keychain.seedLegacy(Data(repeating: 5, count: 32), account: item.rawValue)
        }

        let report = KeychainAccessibilityMigration.run(on: keychain)

        XCTAssertEqual(report.migrated, [])
        XCTAssertEqual(report.deferred, [])
        for item in Self.backupItems {
            XCTAssertEqual(
                keychain.accessibility(account: item.rawValue),
                InMemoryKeychain.legacyAccessibility,
                item.rawValue
            )
        }
    }

    func testTheBackupItemsRoundTripThroughTheKeychainSeam() throws {
        let keychain = InMemoryKeychain()
        try keychain.set(Data(repeating: 7, count: 32), for: .backupAuthKey)
        XCTAssertEqual(try keychain.get(.backupAuthKey), Data(repeating: 7, count: 32))
        try keychain.delete(.backupAuthKey)
        XCTAssertNil(try keychain.get(.backupAuthKey))
    }
}
