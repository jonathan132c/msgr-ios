import Foundation
import MsgrSecurity
import Security
import XCTest

/// MSGR-4.21-IOS AC6 (Keychain half): an upgraded install's items move from WhenUnlockedThisDeviceOnly to
/// AfterFirstUnlockThisDeviceOnly with their bytes intact, and a second run is a no-op. The real SecItem behaviour is
/// pinned app-hosted by `KeychainAttributeTests`; this pins the run's logic over the in-memory model.
final class KeychainAccessibilityMigrationTests: XCTestCase {
    private let identity = Data(repeating: 7, count: 33)
    private let dbKey = Data(repeating: 9, count: 32)

    func testLegacyItemsMoveToTheNewClassWithTheirBytesIntact() throws {
        let keychain = InMemoryKeychain()
        keychain.seedLegacy(identity, account: KeychainItem.identityKeyPair.rawValue)
        keychain.seedLegacy(dbKey, account: KeychainItem.dbKey.rawValue)

        let report = KeychainAccessibilityMigration.run(on: keychain)

        XCTAssertEqual(report.migrated, [.identityKeyPair, .dbKey])
        XCTAssertEqual(report.deferred, [])
        for item in [KeychainItem.identityKeyPair, .dbKey] {
            XCTAssertEqual(
                keychain.accessibility(account: item.rawValue), MsgrKeychain.sharedAccessibility, item.rawValue
            )
        }
        XCTAssertEqual(try keychain.get(.identityKeyPair), identity)
        XCTAssertEqual(try keychain.get(.dbKey), dbKey)
    }

    func testASecondRunIsANoOp() throws {
        let keychain = InMemoryKeychain()
        keychain.seedLegacy(dbKey, account: KeychainItem.dbKey.rawValue)
        KeychainAccessibilityMigration.run(on: keychain)

        let again = KeychainAccessibilityMigration.run(on: keychain)

        XCTAssertEqual(again.migrated, [], "re-running the migration must change nothing")
        XCTAssertEqual(try keychain.get(.dbKey), dbKey)
        XCTAssertEqual(keychain.accounts, [KeychainItem.dbKey.rawValue], "no item may be added or removed")
    }

    func testItemsWrittenByThisBuildAreAlreadyCurrent() throws {
        let keychain = InMemoryKeychain()
        try keychain.set(dbKey, for: .dbKey)

        XCTAssertEqual(KeychainAccessibilityMigration.run(on: keychain).migrated, [])
    }

    /// A locked phone cannot read a WhenUnlocked item: that item is deferred (left as it is), the rest still move.
    func testAnUnreadableItemIsDeferredAndTheOthersStillMove() {
        let keychain = LockedForOneItem(locked: KeychainItem.identityKeyPair.rawValue)
        keychain.inner.seedLegacy(dbKey, account: KeychainItem.dbKey.rawValue)
        keychain.inner.seedLegacy(identity, account: KeychainItem.identityKeyPair.rawValue)

        let report = KeychainAccessibilityMigration.run(on: keychain)

        XCTAssertEqual(report.migrated, [.dbKey])
        XCTAssertEqual(report.deferred, [.identityKeyPair, .deviceCredential], "a deferred key holds the credential")
        XCTAssertEqual(
            keychain.inner.accessibility(account: KeychainItem.identityKeyPair.rawValue),
            InMemoryKeychain.legacyAccessibility
        )
    }

    func testTheUpdateWritesTheNewClassAndTheSharedGroupOnly() {
        let attributes = MsgrKeychain.migrationAttributes(accessGroup: MsgrKeychain.sharedAccessGroup)

        XCTAssertEqual(
            attributes[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
        XCTAssertEqual(
            attributes[kSecAttrAccessGroup as String] as? String, "C7NXKNYHK8.com.jonathanecole.msgr.shared"
        )
        XCTAssertNil(attributes[kSecValueData as String], "the migration never rewrites an item's bytes")
        XCTAssertEqual(attributes.count, 2)
    }

    /// Exactly the items the extension reads are migrated; the secure-backup keys never are.
    func testTheMigratedItemsAreExactlyTheOnesTheExtensionReads() {
        XCTAssertEqual(
            KeychainAccessibilityMigration.items,
            [.identityKeyPair, .registrationId, .dbKey, .deviceCredential]
        )
        XCTAssertFalse(MsgrKeychain.isShared(account: KeychainItem.backupAuthKey.rawValue))
        XCTAssertFalse(MsgrKeychain.isShared(account: "not-an-item"), "an unknown account is never shared")
    }

    /// deviceCredential is the commit marker: the extension must never see it in the shared group without its keys,
    /// so it moves last, after every other shared item.
    func testTheDeviceCredentialIsMigratedLast() {
        let keychain = RecordingMigrations()
        for item in KeychainAccessibilityMigration.items {
            keychain.inner.seedLegacy(Data([1]), account: item.rawValue)
        }

        let report = KeychainAccessibilityMigration.run(on: keychain)

        XCTAssertEqual(keychain.calls.last, KeychainItem.deviceCredential.rawValue)
        XCTAssertEqual(report.migrated.last, .deviceCredential)
    }

    /// A deferred key keeps the credential where it is, so the extension never finds a credential without its keys
    /// (and deletes it as corrupt); it moves at a later launch once the keys have.
    func testADeferredKeyHoldsTheDeviceCredentialBack() {
        let keychain = LockedForOneItem(locked: KeychainItem.identityKeyPair.rawValue)
        for item in KeychainAccessibilityMigration.items {
            keychain.inner.seedLegacy(Data([1]), account: item.rawValue)
        }

        let report = KeychainAccessibilityMigration.run(on: keychain)

        XCTAssertEqual(report.migrated, [.registrationId, .dbKey])
        XCTAssertEqual(report.deferred, [.identityKeyPair, .deviceCredential])
        XCTAssertEqual(
            keychain.inner.accessibility(account: KeychainItem.deviceCredential.rawValue),
            InMemoryKeychain.legacyAccessibility
        )
    }
}

/// An in-memory keychain that records the order of the migration's calls.
private final class RecordingMigrations: KeychainAccessibilityMigrating, @unchecked Sendable {
    let inner = InMemoryKeychain()
    private(set) var calls: [String] = []

    func migrateAccessibility(account: String) throws(KeychainError) -> Bool {
        calls.append(account)
        return try inner.migrateAccessibility(account: account)
    }
}

/// An in-memory keychain whose one item cannot be read (the device is locked and it is still WhenUnlocked).
private final class LockedForOneItem: KeychainAccessibilityMigrating, @unchecked Sendable {
    let inner = InMemoryKeychain()
    private let locked: String

    init(locked: String) {
        self.locked = locked
    }

    func migrateAccessibility(account: String) throws(KeychainError) -> Bool {
        guard account != locked else { throw .unexpectedStatus(errSecInteractionNotAllowed) }
        return try inner.migrateAccessibility(account: account)
    }
}
