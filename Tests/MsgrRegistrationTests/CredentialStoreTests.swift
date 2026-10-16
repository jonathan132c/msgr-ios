import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrRegistration
import MsgrSecurity
import XCTest

/// AC5: a Keychain write that fails after `POST /registration` returned 200 leaves no partial item, and relaunch
/// routes to registration. Also pins the corrupt-credential rule.
final class CredentialStoreTests: XCTestCase {
    private let credential = DeviceCredential(aci: Fixture.aci, deviceId: 1, password: "pw")

    func testSaveThatFailsOnAnyWriteLeavesNoItem() {
        for failingSet in 1 ... 3 {
            let keychain = ThrowingKeychain(failingSet: failingSet)
            let store = CredentialStore(keychain: keychain)

            XCTAssertThrowsError(
                try store.save(credential: credential, identityKeyPair: .generate(), registrationId: 42)
            ) { error in
                XCTAssertEqual(error as? RegistrationFailure, .couldNotSaveCredential, "set #\(failingSet)")
            }
            XCTAssertEqual(keychain.backing.accounts, [], "set #\(failingSet) left a partial item")
            XCTAssertEqual(
                CredentialStore(keychain: keychain.backing).launchState(),
                .needsRegistration,
                "set #\(failingSet)"
            )
        }
    }

    func testSaveWritesTheCredentialLast() throws {
        let keychain = ThrowingKeychain(failingSet: 3)
        let store = CredentialStore(keychain: keychain)
        let pair = IdentityKeyPair.generate()

        XCTAssertThrowsError(try store.save(credential: credential, identityKeyPair: pair, registrationId: 42))

        XCTAssertEqual(keychain.backing.accounts, [], "the two key items written before the credential are rolled back")
    }

    func testSaveReplacesAPreviousRegistration() throws {
        let keychain = InMemoryKeychain()
        let store = CredentialStore(keychain: keychain)
        try store.save(credential: credential, identityKeyPair: .generate(), registrationId: 1)
        let second = DeviceCredential(aci: "other", deviceId: 2, password: "pw2")

        try store.save(credential: second, identityKeyPair: .generate(), registrationId: 2)

        XCTAssertEqual(store.launchState(), .registered(second))
        XCTAssertEqual(try keychain.get(.registrationId), Data("2".utf8))
    }

    func testLaunchStateAfterAGoodSaveIsRegistered() throws {
        let keychain = InMemoryKeychain()
        try CredentialStore(keychain: keychain).save(
            credential: credential,
            identityKeyPair: .generate(),
            registrationId: 16380
        )

        XCTAssertEqual(CredentialStore(keychain: keychain).launchState(), .registered(credential))
    }

    func testEmptyKeychainNeedsRegistration() {
        XCTAssertEqual(CredentialStore(keychain: InMemoryKeychain()).launchState(), .needsRegistration)
    }

    func testCredentialWithoutAnIdentityKeyPairIsCorruptAndDeleted() throws {
        let keychain = InMemoryKeychain()
        let store = CredentialStore(keychain: keychain)
        try store.save(credential: credential, identityKeyPair: .generate(), registrationId: 7)
        try keychain.delete(.identityKeyPair)

        XCTAssertEqual(CredentialStore(keychain: keychain).launchState(), .needsRegistration)
        XCTAssertEqual(keychain.accounts, [])
    }

    func testCredentialAloneIsCorruptAndDeleted() {
        let keychain = InMemoryKeychain(seed: [
            KeychainItem.deviceCredential.rawValue: Data(#"{"aci":"a","deviceId":1,"password":"p"}"#.utf8),
        ])

        XCTAssertEqual(CredentialStore(keychain: keychain).launchState(), .needsRegistration)
        XCTAssertEqual(keychain.accounts, [])
    }

    func testUndecodablePiecesAreCorrupt() throws {
        let cases: [(KeychainItem, Data)] = [
            (.deviceCredential, Data("not json".utf8)),
            (.identityKeyPair, Data([1, 2, 3])),
            (.registrationId, Data("0".utf8)),
            (.registrationId, Data("16381".utf8)),
            (.registrationId, Data("abc".utf8)),
        ]
        for (item, bytes) in cases {
            let keychain = InMemoryKeychain()
            try CredentialStore(keychain: keychain).save(
                credential: credential,
                identityKeyPair: .generate(),
                registrationId: 7
            )
            try keychain.set(bytes, for: item)

            XCTAssertEqual(CredentialStore(keychain: keychain).launchState(), .needsRegistration, "\(item)")
            XCTAssertEqual(keychain.accounts, [], "\(item)")
        }
    }

    func testKeysWithoutACredentialAreNotRegisteredAndKept() {
        let keychain = InMemoryKeychain(seed: [KeychainItem.registrationId.rawValue: Data("7".utf8)])

        XCTAssertEqual(CredentialStore(keychain: keychain).launchState(), .needsRegistration)
        XCTAssertEqual(keychain.accounts, ["registrationId"], "harmless; the next save clears it")
    }

    func testLockedKeychainDoesNotOfferRegistration() {
        let keychain = UnreadableKeychain()

        XCTAssertNotEqual(
            CredentialStore(keychain: keychain).launchState(),
            .needsRegistration,
            "A locked phone must wait for its existing account, not offer a new registration"
        )
        XCTAssertEqual(keychain.deletes, 0)
    }

    func testAReadErrorDeletesNothing() {
        let keychain = UnreadableKeychain()

        XCTAssertEqual(CredentialStore(keychain: keychain).launchState(), .unavailable)
        XCTAssertEqual(keychain.deletes, 0)
    }

    func testLockedLaunchPreservesTheAccountAndUnlockRestoresItWithoutRegistration() throws {
        let keychain = InMemoryKeychain()
        let store = CredentialStore(keychain: keychain)
        try store.save(credential: credential, identityKeyPair: .generate(), registrationId: 42)
        let original = try CredentialStore.registrationItems.map { try keychain.get($0) }

        XCTAssertEqual(store.launchState(protectedDataAvailable: false), .unavailable)
        XCTAssertEqual(try CredentialStore.registrationItems.map { try keychain.get($0) }, original)
        XCTAssertEqual(store.launchState(protectedDataAvailable: true), .registered(credential))
        XCTAssertEqual(try CredentialStore.registrationItems.map { try keychain.get($0) }, original)
    }

    func testLockedEmptyKeychainDoesNotPretendTheAccountIsMissingUntilUnlock() {
        let store = CredentialStore(keychain: InMemoryKeychain())
        XCTAssertEqual(store.launchState(protectedDataAvailable: false), .unavailable)
        XCTAssertEqual(store.launchState(protectedDataAvailable: true), .needsRegistration)
    }

    func testDbKeyIsNotARegistrationItem() throws {
        let keychain = InMemoryKeychain(seed: [KeychainItem.dbKey.rawValue: Data(repeating: 1, count: 32)])
        let store = CredentialStore(keychain: keychain)
        try store.save(credential: credential, identityKeyPair: .generate(), registrationId: 7)

        store.clear()

        XCTAssertEqual(keychain.accounts, ["dbKey"])
    }
}

/// AC5 through the machine: `POST /registration` returns 200, then the Keychain write fails.
@MainActor
final class RegistrationSaveFailureTests: XCTestCase {
    func testFailedKeychainWriteAfter200LeavesNothingAndRestartsRegistration() async {
        for failingSet in 1 ... 3 {
            let server = Fixture.server(clock: TestClock())
            server.on(Fixture.register, Fixture.registered)
            let keychain = ThrowingKeychain(failingSet: failingSet)
            let machine = Fixture.machine(server, keychain: keychain)
            await Fixture.verify(machine)

            await machine.register()

            XCTAssertEqual(server.requests(Fixture.register).count, 1, "set #\(failingSet)")
            XCTAssertEqual(machine.failure, .couldNotSaveCredential, "set #\(failingSet)")
            XCTAssertEqual(machine.state, .enteringNumber, "set #\(failingSet)")
            for item in KeychainItem.allCases {
                XCTAssertNil(try keychain.backing.get(item), "set #\(failingSet) left \(item)")
            }
            XCTAssertEqual(
                CredentialStore(keychain: keychain.backing).launchState(),
                .needsRegistration,
                "relaunch shows registration (set #\(failingSet))"
            )
        }
    }
}

/// Every read fails; counts deletes.
private final class UnreadableKeychain: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var deleteCount = 0

    var deletes: Int {
        lock.withLock { deleteCount }
    }

    func set(_: Data, account _: String) throws(KeychainError) {}

    func get(account _: String) throws(KeychainError) -> Data? {
        throw .unexpectedStatus(-25308)
    }

    func delete(account _: String) throws(KeychainError) {
        lock.withLock { deleteCount += 1 }
    }
}
