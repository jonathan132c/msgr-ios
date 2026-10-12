import Foundation
import GRDB
import LibSignalClient
import MsgrSecurity
@testable import MsgrStorage
import XCTest

final class MsgrSignalProtocolStoreTests: XCTestCase {
    func testUnavailableIdentityIsDistinctFromMalformedIdentity() throws {
        let party = try makeParty()
        let unavailable = MsgrSignalProtocolStore(database: party.database, keychain: UnavailableIdentityKeychain())
        XCTAssertThrowsError(try unavailable.identityKeyPair(context: context)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .keychainUnavailable)
        }
        try party.keychain.set(Data([0]), for: .identityKeyPair)
        XCTAssertThrowsError(try party.store.identityKeyPair(context: context)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .identityMissing)
        }
    }

    private var directory: URL?
    private let context = NullContext()

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func makeParty(_ name: String = "alice") throws -> Party {
        try Fixture.party(name: name, in: XCTUnwrap(directory))
    }

    private func remoteAddress() throws -> ProtocolAddress {
        try ProtocolAddress(name: "9d0652a3-dcc3-4d11-975f-74d61598733f", deviceId: 1)
    }

    // MARK: Identity

    func testIdentityKeyPairAndRegistrationIdComeFromTheKeychain() throws {
        let party = try makeParty()

        XCTAssertEqual(try party.store.identityKeyPair(context: context).serialize(), party.identity.serialize())
        XCTAssertEqual(try party.store.localRegistrationId(context: context), party.registrationId)
    }

    func testAnUnregisteredKeychainThrowsIdentityMissing() throws {
        let keychain = InMemoryKeychain()
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)),
            keychain: keychain
        )
        let store = MsgrSignalProtocolStore(database: database, keychain: keychain)

        XCTAssertThrowsError(try store.identityKeyPair(context: context)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .identityMissing)
        }
        XCTAssertThrowsError(try store.localRegistrationId(context: context)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .identityMissing)
        }
    }

    /// AC4: libsignal 0.105's `saveIdentity` returns `IdentityChange`, not Bool — `.replacedExisting` IS "returns
    /// true". The row is replaced, and the changed key is untrusted for sending until the user re-trusts it.
    func testSavingADifferentIdentityReturnsReplacedExistingReplacesTheRowAndIsUntrustedForSending() throws {
        let store = try makeParty().store
        let address = try remoteAddress()
        let first = IdentityKeyPair.generate().identityKey
        let second = IdentityKeyPair.generate().identityKey

        XCTAssertEqual(try store.saveIdentity(first, for: address, context: context), .newOrUnchanged)
        XCTAssertTrue(try store.isTrustedIdentity(first, for: address, direction: .sending, context: context))
        XCTAssertEqual(try store.identityTrust(for: address), .trustedOnFirstUse)

        XCTAssertEqual(try store.saveIdentity(second, for: address, context: context), .replacedExisting)

        XCTAssertEqual(try store.identity(for: address, context: context), second)
        XCTAssertEqual(
            try Fixture.count(
                store.database,
                "SELECT count(*) FROM identity_keys WHERE address = ? AND device_id = ?",
                [address.name, address.deviceId]
            ),
            1
        )
        XCTAssertEqual(try store.identityTrust(for: address), .changedUnverified)
        XCTAssertFalse(try store.isTrustedIdentity(second, for: address, direction: .sending, context: context))
        XCTAssertFalse(try store.isTrustedIdentity(first, for: address, direction: .sending, context: context))
        XCTAssertTrue(try store.isTrustedIdentity(second, for: address, direction: .receiving, context: context))

        // Saving the same changed key again is "unchanged" and does not quietly restore trust.
        XCTAssertEqual(try store.saveIdentity(second, for: address, context: context), .newOrUnchanged)
        XCTAssertFalse(try store.isTrustedIdentity(second, for: address, direction: .sending, context: context))

        try store.markIdentityTrusted(for: address)

        XCTAssertEqual(try store.identityTrust(for: address), .verified)
        XCTAssertTrue(try store.isTrustedIdentity(second, for: address, direction: .sending, context: context))
    }

    func testAnUnknownAddressIsTrustedOnFirstUseAndHasNoIdentity() throws {
        let store = try makeParty().store
        let address = try remoteAddress()

        XCTAssertNil(try store.identity(for: address, context: context))
        XCTAssertNil(try store.identityTrust(for: address))
        XCTAssertTrue(
            try store.isTrustedIdentity(
                IdentityKeyPair.generate().identityKey,
                for: address,
                direction: .sending,
                context: context
            )
        )
    }

    // MARK: Records

    func testPreKeyRoundTripsAndRemoveDeletesIt() throws {
        let store = try makeParty().store
        let record = try PreKeyRecord(id: 11, privateKey: PrivateKey.generate())

        try store.storePreKey(record, id: 11, context: context)
        XCTAssertEqual(try store.loadPreKey(id: 11, context: context).serialize(), record.serialize())

        try store.removePreKey(id: 11, context: context)
        XCTAssertThrowsError(try store.loadPreKey(id: 11, context: context)) { error in
            guard case SignalError.invalidKeyIdentifier = error else { return XCTFail("unexpected \(error)") }
        }
    }

    func testSignedPreKeyRoundTripsWithItsTimestamp() throws {
        let party = try makeParty()
        let privateKey = PrivateKey.generate()
        let signature = party.identity.privateKey.generateSignature(message: privateKey.publicKey.serialize())
        let record = try SignedPreKeyRecord(
            id: 3,
            timestamp: 1_700_000_000_000,
            privateKey: privateKey,
            signature: signature
        )

        try party.store.storeSignedPreKey(record, id: 3, context: context)

        XCTAssertEqual(try party.store.loadSignedPreKey(id: 3, context: context).serialize(), record.serialize())
        XCTAssertEqual(
            try Fixture.count(
                party.database,
                "SELECT count(*) FROM signed_pre_keys WHERE id = ? AND created_at = ?",
                [3, 1_700_000_000_000]
            ),
            1
        )
        XCTAssertThrowsError(try party.store.loadSignedPreKey(id: 4, context: context)) { error in
            guard case SignalError.invalidKeyIdentifier = error else { return XCTFail("unexpected \(error)") }
        }
    }

    func testKyberPreKeyRoundTripsAndMarkUsedSetsTheFlag() throws {
        let party = try makeParty()
        let keyPair = KEMKeyPair.generate()
        let signature = party.identity.privateKey.generateSignature(message: keyPair.publicKey.serialize())
        let record = try KyberPreKeyRecord(id: 5, timestamp: 42, keyPair: keyPair, signature: signature)

        try party.store.storeKyberPreKey(record, id: 5, context: context)
        XCTAssertEqual(try party.store.loadKyberPreKey(id: 5, context: context).serialize(), record.serialize())
        XCTAssertEqual(try party.store.isKyberPreKeyUsed(id: 5), false)

        try party.store.markKyberPreKeyUsed(
            id: 5,
            signedPreKeyId: 1,
            baseKey: PrivateKey.generate().publicKey,
            context: context
        )

        XCTAssertEqual(try party.store.isKyberPreKeyUsed(id: 5), true)
        XCTAssertNil(try party.store.isKyberPreKeyUsed(id: 6))
        XCTAssertThrowsError(try party.store.loadKyberPreKey(id: 6, context: context)) { error in
            guard case SignalError.invalidKeyIdentifier = error else { return XCTFail("unexpected \(error)") }
        }
    }

    func testAOneTimeKyberPreKeyUsedTwiceThrows() throws {
        let party = try makeParty()
        let record = try kyberRecord(party, id: 7)
        try party.store.storeKyberPreKey(record, id: 7, context: context)
        let baseKey = PrivateKey.generate().publicKey

        try party.store.markKyberPreKeyUsed(id: 7, signedPreKeyId: 1, baseKey: baseKey, context: context)
        XCTAssertThrowsError(
            try party.store.markKyberPreKeyUsed(
                id: 7,
                signedPreKeyId: 1,
                baseKey: PrivateKey.generate().publicKey,
                context: context
            )
        ) { error in
            guard case SignalError.invalidMessage = error else { return XCTFail("unexpected \(error)") }
        }
        XCTAssertEqual(try party.store.isKyberPreKeyUsed(id: 7), true)
    }

    func testALastResortKyberPreKeyRefusesOnlyAReplayedBaseKeyAndStaysUnused() throws {
        let party = try makeParty()
        let record = try kyberRecord(party, id: 8)
        try party.store.storeGeneratedPreKeys(
            preKeys: [],
            kyberPreKeys: [],
            signed: nil,
            lastResort: record,
            identityKey: party.identity.publicKey.serialize()
        )
        let first = PrivateKey.generate().publicKey

        try party.store.markKyberPreKeyUsed(id: 8, signedPreKeyId: 3, baseKey: first, context: context)
        XCTAssertThrowsError(
            try party.store.markKyberPreKeyUsed(id: 8, signedPreKeyId: 3, baseKey: first, context: context)
        ) { error in
            guard case let SignalError.invalidMessage(message) = error else { return XCTFail("unexpected \(error)") }
            XCTAssertEqual(message, "reused base key")
        }
        XCTAssertNoThrow(
            try party.store.markKyberPreKeyUsed(
                id: 8,
                signedPreKeyId: 3,
                baseKey: PrivateKey.generate().publicKey,
                context: context
            )
        )
        XCTAssertNoThrow(
            try party.store.markKyberPreKeyUsed(id: 8, signedPreKeyId: 4, baseKey: first, context: context),
            "the same base key under a different signed prekey is a different triple"
        )
        XCTAssertEqual(try party.store.isKyberPreKeyUsed(id: 8), false, "a last-resort key was marked used")
    }

    func testMarkingAnUnknownKyberPreKeyThrowsInvalidKeyIdentifier() throws {
        let party = try makeParty()
        XCTAssertThrowsError(
            try party.store.markKyberPreKeyUsed(
                id: 99,
                signedPreKeyId: 1,
                baseKey: PrivateKey.generate().publicKey,
                context: context
            )
        ) { error in
            guard case SignalError.invalidKeyIdentifier = error else { return XCTFail("unexpected \(error)") }
        }
    }

    private func kyberRecord(_ party: Party, id: UInt32) throws -> KyberPreKeyRecord {
        let keyPair = KEMKeyPair.generate()
        let signature = party.identity.privateKey.generateSignature(message: keyPair.publicKey.serialize())
        return try KyberPreKeyRecord(id: id, timestamp: 42, keyPair: keyPair, signature: signature)
    }

    func testMissingSessionsAreNilOrSessionNotFound() throws {
        let store = try makeParty().store
        let address = try remoteAddress()

        XCTAssertNil(try store.loadSession(for: address, context: context))
        XCTAssertThrowsError(try store.loadExistingSessions(for: [address], context: context)) { error in
            guard case SignalError.sessionNotFound = error else { return XCTFail("unexpected \(error)") }
        }
    }

    /// A sender key created by libsignal through this store is stored as bytes and reloads byte-identical.
    func testSenderKeyRoundTripsPerSenderAndDistributionId() throws {
        let party = try makeParty()
        let distributionId = UUID()

        _ = try SenderKeyDistributionMessage(
            from: party.address,
            distributionId: distributionId,
            store: party.store,
            context: context
        )

        let loaded = try XCTUnwrap(
            try party.store.loadSenderKey(from: party.address, distributionId: distributionId, context: context)
        )
        let rowBytes = try party.database.queue.read { db in
            try Data.fetchOne(db, sql: "SELECT record FROM sender_keys")
        }
        XCTAssertEqual(loaded.serialize(), rowBytes)
        XCTAssertNil(try party.store.loadSenderKey(from: party.address, distributionId: UUID(), context: context))
    }
}

private struct UnavailableIdentityKeychain: KeychainStoring {
    func get(account: String) throws(KeychainError) -> Data? {
        throw .unexpectedStatus(-25308)
    }

    func set(_ data: Data, account: String) throws(KeychainError) {}
    func delete(account: String) throws(KeychainError) {}
}
