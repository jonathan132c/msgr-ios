import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// AC1: the initial batch's `PUT /keys` body — counts, key lengths and every signature.
final class PreKeyManagerInitialBatchTests: XCTestCase {
    func testUnavailableIdentityIsStorageFailureAndSendsNothing() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        let manager = PreKeyManager(
            store: MsgrSignalProtocolStore(database: party.database, keychain: UnavailableIdentityKeychain()),
            client: server.client
        )
        do throws(PreKeyFailure) {
            try await manager.generateInitialBatch()
            XCTFail("expected storage failure")
        } catch {
            XCTAssertEqual(error, .storage)
        }
        XCTAssertTrue(server.requests.isEmpty)
    }

    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testInitialUploadShapeAndSignaturesVerify() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)

        try await ProtocolFixture.manager(party, server).generateInitialBatch()

        let uploads = try ProtocolFixture.uploads(server)
        XCTAssertEqual(uploads.count, 1)
        let upload = try XCTUnwrap(uploads.first)
        XCTAssertEqual(upload.oneTimePreKeys.count, 100)
        XCTAssertEqual(upload.pqOneTimePreKeys.count, 100)
        XCTAssertEqual(upload.identityKey.count, 33)
        XCTAssertEqual(upload.identityKey, party.identity.publicKey.serialize())

        let identity = try IdentityKey(bytes: upload.identityKey).publicKey
        XCTAssertEqual(upload.signedPreKey.publicKey.count, 33)
        XCTAssertTrue(
            try identity.verifySignature(
                message: upload.signedPreKey.publicKey,
                signature: upload.signedPreKey.signature
            ),
            "the signed prekey's signature does not verify over its 33-byte key"
        )
        for key in upload.oneTimePreKeys {
            XCTAssertEqual(key.publicKey.count, 33)
            XCTAssertNoThrow(try PublicKey(key.publicKey))
        }

        for kyber in [upload.pqLastResortPreKey] + upload.pqOneTimePreKeys {
            XCTAssertEqual(kyber.publicKey.count, 1568, "a Kyber wire key is the raw 1568-byte key")
            let serialized = Data([0x08]) + kyber.publicKey
            XCTAssertTrue(
                try identity.verifySignature(message: serialized, signature: kyber.signature),
                "Kyber key \(kyber.keyId): the signature does not verify over 0x08 || publicKey"
            )
            XCTAssertFalse(
                try identity.verifySignature(message: kyber.publicKey, signature: kyber.signature),
                "Kyber key \(kyber.keyId) is signed over the wire bytes; it must be over 0x08 || publicKey"
            )
            XCTAssertNoThrow(try KEMPublicKey(serialized), "0x08 || publicKey is not a libsignal Kyber key")
        }

        let allIds = ProtocolFixture.ids(upload)
        XCTAssertEqual(Set(allIds).count, allIds.count, "an id appears twice in one batch")
    }

    func testTheBatchIsStoredAndTheStateRecordsTheUpload() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)
        let clock = TestClock()
        let context = NullContext()

        try await ProtocolFixture.manager(party, server, clock: clock).generateInitialBatch()

        let upload = try XCTUnwrap(ProtocolFixture.uploads(server).first)
        let state = try party.store.preKeyState()
        XCTAssertEqual(state.initialUploadAt, clock.milliseconds)
        XCTAssertEqual(state.lastCountCheckAt, clock.milliseconds)
        XCTAssertEqual(state.currentSignedPreKeyId.map(Int.init), upload.signedPreKey.keyId)
        XCTAssertEqual(state.uploadedSignedPreKeyId, state.currentSignedPreKeyId)
        XCTAssertEqual(state.currentLastResortKyberId.map(Int.init), upload.pqLastResortPreKey.keyId)
        XCTAssertEqual(state.uploadedLastResortKyberId, state.currentLastResortKyberId)
        XCTAssertEqual(state.identityKey, party.identity.publicKey.serialize())
        XCTAssertEqual(try ProtocolFixture.rows(party.database, "SELECT count(*) FROM pre_keys"), 100)
        XCTAssertEqual(
            try ProtocolFixture.rows(party.database, "SELECT count(*) FROM kyber_pre_keys WHERE last_resort = 0"),
            100
        )
        XCTAssertEqual(
            try ProtocolFixture.rows(party.database, "SELECT count(*) FROM kyber_pre_keys WHERE last_resort = 1"),
            1
        )
        let signed = try party.store.loadSignedPreKey(id: UInt32(upload.signedPreKey.keyId), context: context)
        XCTAssertEqual(signed.timestamp, UInt64(clock.milliseconds))
        XCTAssertEqual(try signed.publicKey().serialize(), upload.signedPreKey.publicKey)
    }

    func testASecondCallAfterTheUploadSendsNothing() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)
        let manager = ProtocolFixture.manager(party, server)

        try await manager.generateInitialBatch()
        try await manager.generateInitialBatch()

        XCTAssertEqual(server.requests(ProtocolFixture.putKeys).count, 1)
        let pending = try await manager.initialUploadPending()
        XCTAssertFalse(pending)
    }

    func testTheUploadCarriesTheDeviceCredential() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)

        try await ProtocolFixture.manager(party, server).generateInitialBatch()

        let request = try XCTUnwrap(server.requests(ProtocolFixture.putKeys).first)
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "Authorization"),
            ProtocolFixture.credential.authorizationHeaderValue
        )
    }

    func testAnUnregisteredKeychainIsNotRegisteredAndSendsNothing() async throws {
        let keychain = InMemoryKeychain()
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName),
            keychain: keychain
        )
        let server = ProtocolFixture.server()
        let manager = PreKeyManager(
            store: MsgrSignalProtocolStore(database: database, keychain: keychain),
            client: server.client,
            sleep: RecordingSleeper().sleeper
        )

        do throws(PreKeyFailure) {
            try await manager.generateInitialBatch()
            XCTFail("expected notRegistered")
        } catch {
            XCTAssertEqual(error, .notRegistered)
        }
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testKyberWireKeyStripsExactlyTheTypeByteAndRoundTrips() throws {
        let key = KEMKeyPair.generate().publicKey
        let wire = try KyberWireKey.wireBytes(key)

        XCTAssertEqual(wire.count, 1568)
        XCTAssertEqual(Data([0x08]) + wire, key.serialize())
        XCTAssertEqual(try KyberWireKey.kemPublicKey(fromWire: wire).serialize(), key.serialize())
        XCTAssertThrowsError(try KyberWireKey.kemPublicKey(fromWire: Data(wire.dropFirst()))) { error in
            XCTAssertEqual(error as? PreKeyFailure, .unexpectedKeyEncoding)
        }
    }
}

private struct UnavailableIdentityKeychain: KeychainStoring {
    func get(account: String) throws(KeychainError) -> Data? {
        throw .unexpectedStatus(-25308)
    }

    func set(_ data: Data, account: String) throws(KeychainError) {}
    func delete(account: String) throws(KeychainError) {}
}
