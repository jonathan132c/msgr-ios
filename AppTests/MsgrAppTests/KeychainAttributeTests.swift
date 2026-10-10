import Foundation
import MsgrSecurity
import Security
import XCTest

/// AC3, against the simulator's real Keychain (app-hosted, so the data-protection keychain is available): a written
/// `deviceCredential` reads back as WhenUnlockedThisDeviceOnly and not synchronizable. Each test uses its own service
/// so a leftover item from an earlier run can never answer for this one; tearDown deletes it.
final class KeychainAttributeTests: XCTestCase {
    private var service = ""

    override func setUp() {
        service = "com.jonathanecole.msgr.apptests.\(UUID().uuidString)"
    }

    override func tearDown() {
        try? MsgrKeychain(service: service).delete(.deviceCredential)
    }

    func testDeviceCredentialIsWhenUnlockedThisDeviceOnlyAndNotSynchronizable() throws {
        let keychain = MsgrKeychain(service: service)
        try keychain.set(Data(#"{"aci":"a","deviceId":1,"password":"p"}"#.utf8), for: .deviceCredential)

        let attributes = try readAttributes(account: KeychainItem.deviceCredential.rawValue)

        XCTAssertEqual(
            attributes[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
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
