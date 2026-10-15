import Foundation
import MsgrAPI
@testable import MsgrRegistration
import MsgrSecurity
import XCTest

final class ProtectedCredentialTests: XCTestCase {
    private let credential = DeviceCredential(aci: Fixture.aci, deviceId: 1, password: "pw")

    func testProtectedDataPreflightReadsAndDeletesNothingEvenWithAnIncompleteAccount() throws {
        let backing = InMemoryKeychain(seed: [KeychainItem.deviceCredential.rawValue: Data("incomplete".utf8)])
        let keychain = RecoveringKeychain(backing: backing, failingRead: nil)
        let store = CredentialStore(keychain: keychain)

        XCTAssertEqual(store.launchState(protectedDataAvailable: false), .unavailable)
        XCTAssertEqual(keychain.reads, 0)
        XCTAssertEqual(keychain.deletes, 0)
        XCTAssertEqual(try backing.get(.deviceCredential), Data("incomplete".utf8))
    }

    func testFailureAtAnyReadPreservesEveryItemAndTheSameStoreRecoversAfterUnlock() throws {
        for failingRead in 1 ... 3 {
            let backing = InMemoryKeychain()
            try CredentialStore(keychain: backing).save(
                credential: credential, identityKeyPair: .generate(), registrationId: 42
            )
            let before = try CredentialStore.registrationItems.map { try backing.get($0) }
            let keychain = RecoveringKeychain(backing: backing, failingRead: failingRead)
            let store = CredentialStore(keychain: keychain)

            XCTAssertEqual(store.launchState(), .unavailable, "read #\(failingRead)")
            XCTAssertEqual(keychain.deletes, 0)
            XCTAssertEqual(try CredentialStore.registrationItems.map { try backing.get($0) }, before)
            keychain.unlock()
            XCTAssertEqual(store.launchState(), .registered(credential))
            XCTAssertEqual(keychain.deletes, 0)
            XCTAssertEqual(try CredentialStore.registrationItems.map { try backing.get($0) }, before)
        }
    }
}

private final class RecoveringKeychain: KeychainStoring, @unchecked Sendable {
    let backing: InMemoryKeychain
    private let lock = NSLock()
    private var failingRead: Int?
    private var readCount = 0
    private var deleteCount = 0

    init(backing: InMemoryKeychain, failingRead: Int?) {
        self.backing = backing
        self.failingRead = failingRead
    }

    var reads: Int {
        lock.withLock { readCount }
    }

    var deletes: Int {
        lock.withLock { deleteCount }
    }

    func unlock() {
        lock.withLock { failingRead = nil }
    }

    func get(account: String) throws(KeychainError) -> Data? {
        let fails = lock.withLock {
            readCount += 1
            return failingRead == readCount
        }
        if fails {
            throw .unexpectedStatus(-25308)
        }
        return try backing.get(account: account)
    }

    func set(_ data: Data, account: String) throws(KeychainError) {
        try backing.set(data, account: account)
    }

    func delete(account: String) throws(KeychainError) {
        lock.withLock { deleteCount += 1 }
        try backing.delete(account: account)
    }
}
