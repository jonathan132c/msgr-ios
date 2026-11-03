import Foundation
import MsgrSecurity
import Security
import XCTest

/// AC3 (MSGR-4.21-IOS: AfterFirstUnlockThisDeviceOnly), against the simulator's real Keychain (app-hosted, so the
/// data-protection keychain is available): a written `deviceCredential` reads back as AfterFirstUnlockThisDeviceOnly
/// and not synchronizable, and an item an earlier build wrote WhenUnlockedThisDeviceOnly is moved to the new class in
/// place by the migration — bytes intact, a second run a no-op — while a secure-backup item stays WhenUnlocked and
/// untouched (the extension never reads it). Each test uses its own service so a leftover item from
/// an earlier run can never answer for this one; tearDown deletes it.
final class KeychainAttributeTests: XCTestCase {
    private var service = ""

    override func setUp() {
        service = "com.jonathanecole.msgr.apptests.\(UUID().uuidString)"
    }

    override func tearDown() {
        try? MsgrKeychain(service: service).delete(.deviceCredential)
        try? MsgrKeychain(service: service).delete(.dbKey)
    }

    func testDeviceCredentialIsAfterFirstUnlockThisDeviceOnlyAndNotSynchronizable() throws {
        let keychain = MsgrKeychain(service: service)
        try keychain.set(Data(#"{"aci":"a","deviceId":1,"password":"p"}"#.utf8), for: .deviceCredential)

        let attributes = try readAttributes(account: KeychainItem.deviceCredential.rawValue)

        XCTAssertEqual(
            attributes[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
        let synchronizable = attributes[kSecAttrSynchronizable as String]
        XCTAssertTrue(
            (synchronizable as? Bool) == false || (synchronizable as? NSNumber)?.intValue == 0,
            "kSecAttrSynchronizable read back as \(String(describing: synchronizable))"
        )
    }

    func testRoundTripAndIdempotentDeleteOnTheRealKeychain() throws {
        let keychain = MsgrKeychain(service: service)
        try keychain.set(Data([1]), for: .deviceCredential)
        try keychain.set(Data([2]), for: .deviceCredential)
        XCTAssertEqual(try keychain.get(.deviceCredential), Data([2]))
        try keychain.delete(.deviceCredential)
        XCTAssertNil(try keychain.get(.deviceCredential))
        XCTAssertNoThrow(try keychain.delete(.deviceCredential))
    }

    /// MSGR-4.21-IOS AC6: a WhenUnlockedThisDeviceOnly item (as builds before it wrote) moves in place.
    func testALegacyItemMovesToAfterFirstUnlockInPlaceAndASecondRunIsANoOp() throws {
        let key = Data(repeating: 5, count: 32)
        var legacy = MsgrKeychain.baseQuery(service: service, account: KeychainItem.dbKey.rawValue)
        legacy[kSecValueData as String] = key
        legacy[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        legacy[kSecAttrSynchronizable as String] = false
        XCTAssertEqual(SecItemAdd(legacy as CFDictionary, nil), errSecSuccess)
        let keychain = MsgrKeychain(service: service)

        XCTAssertTrue(try keychain.migrateAccessibility(account: KeychainItem.dbKey.rawValue))

        let attributes = try readAttributes(account: KeychainItem.dbKey.rawValue)
        XCTAssertEqual(
            attributes[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
        XCTAssertEqual(try keychain.get(.dbKey), key, "the migration never changes an item's bytes")
        XCTAssertFalse(try keychain.migrateAccessibility(account: KeychainItem.dbKey.rawValue), "a re-run is a no-op")
    }

    /// The secure-backup keys are app-only: written WhenUnlockedThisDeviceOnly and never moved by the migration.
    func testABackupItemStaysWhenUnlockedAndTheMigrationLeavesIt() throws {
        let keychain = MsgrKeychain(service: service)
        try keychain.set(Data(repeating: 6, count: 32), for: .backupAuthKey)
        defer { try? keychain.delete(.backupAuthKey) }

        XCTAssertFalse(try keychain.migrateAccessibility(account: KeychainItem.backupAuthKey.rawValue))

        let attributes = try readAttributes(account: KeychainItem.backupAuthKey.rawValue)
        XCTAssertEqual(
            attributes[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
        )
    }

    private func readAttributes(account: String) throws -> [String: Any] {
        var query = MsgrKeychain.baseQuery(service: service, account: account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        XCTAssertEqual(status, errSecSuccess)
        return try XCTUnwrap(result as? [String: Any], "no attributes returned")
    }
}
