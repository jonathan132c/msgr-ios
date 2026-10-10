import Foundation
import GRDB
import LibSignalClient
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// The `prekey_state` row (MSGR-4.4-IOS): the monotonic id counter, atomic batch storage, upload bookkeeping, the
/// identity reset and the prune.
final class PreKeyStateTests: XCTestCase {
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

    private func makeParty() throws -> Party {
        try Fixture.party(name: "alice", in: XCTUnwrap(directory))
    }

    func testAFreshStateStartsAtOneWithNothingCurrentOrUploaded() throws {
        let state = try makeParty().store.preKeyState()

        XCTAssertEqual(state.nextKeyId, 1)
        XCTAssertNil(state.currentSignedPreKeyId)
        XCTAssertNil(state.currentLastResortKyberId)
        XCTAssertNil(state.uploadedSignedPreKeyId)
        XCTAssertNil(state.identityKey)
        XCTAssertFalse(state.initialUploadDone)
        XCTAssertNil(state.lastCountCheckAt)
    }

    func testReservationsAreConsecutiveOnlyIncreaseAndSurviveAReopen() throws {
        let root = try XCTUnwrap(directory)
        let party = try makeParty()

        let first = try party.store.reserveIds(preKeys: 100, kyberPreKeys: 101, signedPreKeys: 1)
        XCTAssertEqual(first.preKeys, 1 ..< 101)
        XCTAssertEqual(first.kyberPreKeys, 101 ..< 202)
        XCTAssertEqual(first.signedPreKeys, 202 ..< 203)

        let url = Fixture.databaseURL(in: root.appendingPathComponent("alice", isDirectory: true))
        let reopened = try MsgrSignalProtocolStore(
            database: MsgrDatabase.open(at: url, keychain: party.keychain),
            keychain: party.keychain
        )
        XCTAssertEqual(try reopened.preKeyState().nextKeyId, 203, "the counter did not survive a reopen")
        let second = try reopened.reserveIds(preKeys: 3, kyberPreKeys: 0, signedPreKeys: 0)
        XCTAssertEqual(second.preKeys, 203 ..< 206)
        XCTAssertTrue(second.kyberPreKeys.isEmpty)
    }

    func testReservingPastInt32MaxIsRefusedAndReservesNothing() throws {
        let party = try makeParty()
        let max = Int64(Int32.max)
        try party.database.queue.write { db in
            try db.execute(sql: "UPDATE prekey_state SET next_key_id = ? WHERE id = 1", arguments: [max - 1])
        }

        XCTAssertThrowsError(try party.store.reserveIds(preKeys: 2, kyberPreKeys: 1, signedPreKeys: 0)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .preKeyIdSpaceExhausted)
        }
        XCTAssertEqual(try Int64(party.store.preKeyState().nextKeyId), max - 1)

        let last = try party.store.reserveIds(preKeys: 2, kyberPreKeys: 0, signedPreKeys: 0)
        XCTAssertEqual(last.preKeys.upperBound - 1, MsgrSignalProtocolStore.maxPreKeyId)
        XCTAssertThrowsError(try party.store.reserveIds(preKeys: 1, kyberPreKeys: 0, signedPreKeys: 0))
    }

    func testStoringABatchWritesEveryRecordAndMakesTheSignedAndLastResortCurrent() throws {
        let party = try makeParty()
        let preKey = try PreKeyRecord(id: 1, privateKey: PrivateKey.generate())
        let kyber = try kyberRecord(party, id: 2, timestamp: 10)
        let lastResort = try kyberRecord(party, id: 3, timestamp: 10)
        let signed = try signedRecord(party, id: 4, timestamp: 10)

        try party.store.storeGeneratedPreKeys(
            preKeys: [preKey],
            kyberPreKeys: [kyber],
            signed: signed,
            lastResort: lastResort,
            identityKey: party.identity.publicKey.serialize()
        )

        let state = try party.store.preKeyState()
        XCTAssertEqual(state.currentSignedPreKeyId, 4)
        XCTAssertEqual(state.currentLastResortKyberId, 3)
        XCTAssertEqual(state.lastRotationAt, 10)
        XCTAssertNil(state.uploadedSignedPreKeyId, "storing is not uploading")
        XCTAssertEqual(state.identityKey, party.identity.publicKey.serialize())
        XCTAssertEqual(try party.store.loadPreKey(id: 1, context: context).serialize(), preKey.serialize())
        XCTAssertEqual(try party.store.loadSignedPreKey(id: 4, context: context).serialize(), signed.serialize())
        XCTAssertEqual(
            try Fixture.count(party.database, "SELECT count(*) FROM kyber_pre_keys WHERE last_resort = 1", []),
            1
        )
        XCTAssertEqual(
            try Fixture.count(
                party.database,
                "SELECT count(*) FROM kyber_pre_keys WHERE id = 2 AND last_resort = 0",
                []
            ),
            1
        )
    }

    func testMarkUploadedRecordsTheInitialUploadOnce() throws {
        let party = try makeParty()

        try party.store.markUploaded(signedPreKeyId: 4, lastResortKyberId: 3, initial: true, at: 100)
        try party.store.markUploaded(signedPreKeyId: 9, lastResortKyberId: 8, initial: true, at: 200)
        try party.store.markCountChecked(at: 300)

        let state = try party.store.preKeyState()
        XCTAssertEqual(state.initialUploadAt, 100, "a later upload overwrote the initial upload time")
        XCTAssertEqual(state.uploadedSignedPreKeyId, 9)
        XCTAssertEqual(state.uploadedLastResortKyberId, 8)
        XCTAssertEqual(state.lastCountCheckAt, 300)
    }

    func testResetForANewIdentityForgetsProgressButNeverLowersTheCounter() throws {
        let party = try makeParty()
        _ = try party.store.reserveIds(preKeys: 10, kyberPreKeys: 0, signedPreKeys: 0)
        try party.store.storeGeneratedPreKeys(
            preKeys: [],
            kyberPreKeys: [],
            signed: signedRecord(party, id: 4, timestamp: 10),
            lastResort: kyberRecord(party, id: 3, timestamp: 10),
            identityKey: party.identity.publicKey.serialize()
        )
        try party.store.markUploaded(signedPreKeyId: 4, lastResortKyberId: 3, initial: true, at: 100)

        let newIdentity = IdentityKeyPair.generate().publicKey.serialize()
        try party.store.resetForNewIdentity(newIdentity)

        let state = try party.store.preKeyState()
        XCTAssertEqual(state.nextKeyId, 11)
        XCTAssertEqual(state.identityKey, newIdentity)
        XCTAssertFalse(state.initialUploadDone)
        XCTAssertNil(state.currentSignedPreKeyId)
        XCTAssertNil(state.uploadedSignedPreKeyId)
        XCTAssertNil(state.currentLastResortKyberId)
    }

    func testPruneDeletesOnlyOldRecordsThatAreNeitherCurrentNorUploaded() throws {
        let party = try makeParty()
        let identity = party.identity.publicKey.serialize()
        // id 1/2: old and superseded. id 3/4: old but the uploaded pair. id 5/6: current. id 7: old one-time Kyber.
        try party.store.storeGeneratedPreKeys(
            preKeys: [],
            kyberPreKeys: [kyberRecord(party, id: 7, timestamp: 10)],
            signed: signedRecord(party, id: 1, timestamp: 10),
            lastResort: kyberRecord(party, id: 2, timestamp: 10),
            identityKey: identity
        )
        try party.store.storeGeneratedPreKeys(
            preKeys: [],
            kyberPreKeys: [],
            signed: signedRecord(party, id: 3, timestamp: 20),
            lastResort: kyberRecord(party, id: 4, timestamp: 20),
            identityKey: identity
        )
        try party.store.markUploaded(signedPreKeyId: 3, lastResortKyberId: 4, initial: true, at: 20)
        try party.store.storeGeneratedPreKeys(
            preKeys: [],
            kyberPreKeys: [],
            signed: signedRecord(party, id: 5, timestamp: 30),
            lastResort: kyberRecord(party, id: 6, timestamp: 30),
            identityKey: identity
        )
        try party.store.markKyberPreKeyUsed(
            id: 2,
            signedPreKeyId: 1,
            baseKey: PrivateKey.generate().publicKey,
            context: context
        )

        XCTAssertEqual(try party.store.pruneStaleSignedAndLastResort(olderThan: 1000), 2)

        XCTAssertThrowsError(try party.store.loadSignedPreKey(id: 1, context: context))
        XCTAssertThrowsError(try party.store.loadKyberPreKey(id: 2, context: context))
        for id: UInt32 in [3, 5] {
            XCTAssertNoThrow(try party.store.loadSignedPreKey(id: id, context: context))
        }
        for id: UInt32 in [4, 6, 7] {
            XCTAssertNoThrow(try party.store.loadKyberPreKey(id: id, context: context))
        }
        XCTAssertEqual(try Fixture.count(party.database, "SELECT count(*) FROM kyber_base_keys_seen", []), 0)
    }

    func testAVersion2DatabaseUpgradesWithExistingKyberRowsAsOneTime() throws {
        let root = try XCTUnwrap(directory)
        let url = Fixture.databaseURL(in: root)
        let queue = try DatabaseQueue(path: url.path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v2_conversations_messages")
        try queue.write { db in
            try db.execute(
                sql: "INSERT INTO kyber_pre_keys (id, record, created_at, used) VALUES (1, x'00', 1, 0)"
            )
        }
        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT last_resort FROM kyber_pre_keys WHERE id = 1"), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT next_key_id FROM prekey_state WHERE id = 1"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM prekey_state"), 1)
        }
    }

    // MARK: - Builders

    private func kyberRecord(_ party: Party, id: UInt32, timestamp: UInt64) throws -> KyberPreKeyRecord {
        let keyPair = KEMKeyPair.generate()
        let signature = party.identity.privateKey.generateSignature(message: keyPair.publicKey.serialize())
        return try KyberPreKeyRecord(id: id, timestamp: timestamp, keyPair: keyPair, signature: signature)
    }

    private func signedRecord(_ party: Party, id: UInt32, timestamp: UInt64) throws -> SignedPreKeyRecord {
        let privateKey = PrivateKey.generate()
        let signature = party.identity.privateKey.generateSignature(message: privateKey.publicKey.serialize())
        return try SignedPreKeyRecord(id: id, timestamp: timestamp, privateKey: privateKey, signature: signature)
    }
}
