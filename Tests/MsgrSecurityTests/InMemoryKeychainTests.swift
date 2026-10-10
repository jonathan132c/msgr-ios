import Foundation
import MsgrSecurity
import XCTest

final class InMemoryKeychainTests: XCTestCase {
    func testSetThenGetReturnsTheBytes() throws {
        let keychain = InMemoryKeychain()
        try keychain.set(Data([1, 2]), account: "a")
        XCTAssertEqual(try keychain.get(account: "a"), Data([1, 2]))
    }

    func testSetReplaces() throws {
        let keychain = InMemoryKeychain()
        try keychain.set(Data([1]), for: .registrationId)
        try keychain.set(Data([2]), for: .registrationId)
        XCTAssertEqual(try keychain.get(.registrationId), Data([2]))
    }

    func testGetOfAnAbsentAccountIsNil() throws {
        XCTAssertNil(try InMemoryKeychain().get(account: "missing"))
    }

    func testDeleteRemovesAndIsIdempotent() throws {
        let keychain = InMemoryKeychain(seed: ["a": Data([1])])
        try keychain.delete(account: "a")
        XCTAssertNil(try keychain.get(account: "a"))
        XCTAssertNoThrow(try keychain.delete(account: "a"))
        XCTAssertEqual(keychain.accounts, [])
    }

    func testSeedIsVisible() throws {
        let keychain = InMemoryKeychain(seed: [KeychainItem.dbKey.rawValue: Data([9])])
        XCTAssertEqual(try keychain.get(.dbKey), Data([9]))
        XCTAssertEqual(keychain.accounts, ["dbKey"])
    }
}
