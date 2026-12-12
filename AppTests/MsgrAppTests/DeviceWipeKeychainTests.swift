import Foundation
@testable import MsgrAppShell
import MsgrSecurity
import Security
import XCTest

/// MSGR-32.8-IOS: the unlink wipe against the simulator's REAL Keychain (app-hosted, so both access groups exist):
/// after it, no `KeychainItem` is left in the shared group `C7NXKNYHK8.com.jonathanecole.msgr.shared` (the credential,
/// the identity keys and the database key) or in the app's own default group (the secure-backup keys). Its own
/// service, so no other test's item answers for this one.
final class DeviceWipeKeychainTests: XCTestCase {
    private var service = ""
    private var root: URL?

    override func setUpWithError() throws {
        service = "com.jonathanecole.msgr.apptests.\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeviceWipeKeychainTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.root = root
    }

    override func tearDownWithError() throws {
        let keychain = MsgrKeychain(service: service, accessGroup: MsgrKeychain.sharedAccessGroup)
        for item in KeychainItem.allCases {
            try? keychain.delete(item)
        }
        if let root {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testTheWipeLeavesNoItemInEitherAccessGroup() throws {
        let root = try XCTUnwrap(root)
        let keychain = MsgrKeychain(service: service, accessGroup: MsgrKeychain.sharedAccessGroup)
        for item in KeychainItem.allCases {
            try keychain.set(Data([7, 7, 7]), for: item)
        }
        for item in KeychainItem.allCases {
            let attributes = try readAttributes(item)
            if item.isSharedWithExtension {
                XCTAssertEqual(
                    attributes[kSecAttrAccessGroup as String] as? String, MsgrKeychain.sharedAccessGroup,
                    "\(item.rawValue) must start in the shared group"
                )
            } else {
                XCTAssertNotEqual(
                    attributes[kSecAttrAccessGroup as String] as? String, MsgrKeychain.sharedAccessGroup,
                    "\(item.rawValue) is app-only: the extension must not be able to read it"
                )
            }
        }
        let wipe = DeviceWipe(
            root: root, keychain: keychain, temporaryDirectory: root,
            clearDefaults: {}, clearMemory: {}, notifications: nil
        )

        XCTAssertTrue(wipe.run())

        for item in KeychainItem.allCases {
            XCTAssertNil(try keychain.get(item), "\(item.rawValue) survived (any group)")
            XCTAssertEqual(
                status(item, group: MsgrKeychain.sharedAccessGroup), errSecItemNotFound,
                "\(item.rawValue) survived in the shared group"
            )
            XCTAssertEqual(
                status(item, group: nil), errSecItemNotFound, "\(item.rawValue) survived in the default group"
            )
        }
    }

    private func query(_ item: KeychainItem, group: String?) -> [String: Any] {
        var query = MsgrKeychain.baseQuery(service: service, account: item.rawValue)
        if let group {
            query[kSecAttrAccessGroup as String] = group
        }
        return query
    }

    private func status(_ item: KeychainItem, group: String?) -> OSStatus {
        var result: CFTypeRef?
        var query = query(item, group: group)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, &result)
    }

    private func readAttributes(_ item: KeychainItem) throws -> [String: Any] {
        var query = query(item, group: nil)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &result), errSecSuccess, item.rawValue)
        return try XCTUnwrap(result as? [String: Any], "no attributes for \(item.rawValue)")
    }
}
