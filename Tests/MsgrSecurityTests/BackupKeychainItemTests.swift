import Foundation
@testable import MsgrSecurity
import Security
import XCTest

/// MSGR-9.3-IOS: the three secure-backup items are Keychain items like every other — written by `MsgrKeychain`
/// AfterFirstUnlockThisDeviceOnly (MSGR-4.21-IOS) and never synchronized — and the recovery key itself is not an item.
final class BackupKeychainItemTests: XCTestCase {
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

    func testEveryBackupItemIsWrittenThisDeviceOnlyAndNeverSynchronized() {
        for item in [KeychainItem.backupId, .backupAuthKey, .backupArchiveKey, .backupEnrollmentPending] {
            let query = MsgrKeychain.addAttributes(
                service: MsgrKeychain.defaultService,
                account: item.rawValue,
                data: Data([1, 2, 3])
            )
            XCTAssertEqual(
                query[kSecAttrAccessible as String] as? String,
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String,
                item.rawValue
            )
            XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false, item.rawValue)
            XCTAssertEqual(query[kSecAttrAccount as String] as? String, item.rawValue)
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
