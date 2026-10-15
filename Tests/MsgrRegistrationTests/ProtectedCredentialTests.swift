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

        let inspection = store.inspectLaunch(protectedDataAvailable: false)
        XCTAssertEqual(inspection.state, .unavailable)
        XCTAssertEqual(inspection.reason, .protectedDataUnavailable)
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

            let blocked = store.inspectLaunch()
            XCTAssertEqual(blocked.state, .unavailable, "read #\(failingRead)")
            XCTAssertEqual(blocked.reason, .readFailed)
            XCTAssertEqual(keychain.deletes, 0)
            XCTAssertEqual(try CredentialStore.registrationItems.map { try backing.get($0) }, before)
            keychain.unlock()
            let recovered = store.inspectLaunch()
            XCTAssertEqual(recovered.state, .registered(credential))
            XCTAssertEqual(recovered.reason, .registered)
            XCTAssertEqual(keychain.deletes, 0)
            XCTAssertEqual(try CredentialStore.registrationItems.map { try backing.get($0) }, before)
        }
    }

    func testMissingAndInvalidRegistrationHaveDistinctReasonsFromUnreadableStorage() throws {
        let keychain = InMemoryKeychain()
        let store = CredentialStore(keychain: keychain)
        let missing = store.inspectLaunch()
        XCTAssertEqual(missing.state, .needsRegistration)
        XCTAssertEqual(missing.reason, .registrationMissing)
        try store.save(credential: credential, identityKeyPair: .generate(), registrationId: 42)
        try keychain.set(Data("not a credential".utf8), for: .deviceCredential)
        let invalid = store.inspectLaunch()
        XCTAssertEqual(invalid.state, .needsRegistration)
        XCTAssertEqual(invalid.reason, .registrationInvalid)
        XCTAssertEqual(keychain.accounts, [], "diagnostics preserve the existing corrupt-item policy")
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
