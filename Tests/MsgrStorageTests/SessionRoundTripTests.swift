import Foundation
import LibSignalClient
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// AC3: two LibSignalClient identities, each over its own encrypted database, complete a PQXDH session — the round
/// trip every later messaging ticket builds on.
final class SessionRoundTripTests: XCTestCase {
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

    func testAEncryptsHiBDecryptsAndTheServedPrekeyIsConsumed() throws {
        let root = try XCTUnwrap(directory)
        let alice = try Fixture.party(name: "alice", in: root)
        let bob = try Fixture.party(name: "bob", in: root)
        let bundle = try publishBundle(bob)

        try processPreKeyBundle(
            bundle,
            for: bob.address,
            ourAddress: alice.address,
            sessionStore: alice.store,
            identityStore: alice.store,
            context: context
        )
        let ciphertext = try signalEncrypt(
            message: Data("hi".utf8),
            for: bob.address,
            localAddress: alice.address,
            sessionStore: alice.store,
            identityStore: alice.store,
            context: context
        )
        XCTAssertEqual(ciphertext.messageType, .preKey)

        let plaintext = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: ciphertext.serialize()),
            from: alice.address,
            localAddress: bob.address,
            sessionStore: bob.store,
            identityStore: bob.store,
            preKeyStore: bob.store,
            signedPreKeyStore: bob.store,
            kyberPreKeyStore: bob.store,
            context: context
        )

        XCTAssertEqual(String(bytes: plaintext, encoding: .utf8), "hi")
        XCTAssertEqual(try sessionRows(alice.database, for: bob.address), 1, "no session row on A's side")
        XCTAssertEqual(try sessionRows(bob.database, for: alice.address), 1, "no session row on B's side")
        XCTAssertNotNil(try alice.store.loadSession(for: bob.address, context: context))
        XCTAssertNotNil(try bob.store.loadSession(for: alice.address, context: context))
        XCTAssertEqual(
            try Fixture.count(bob.database, "SELECT count(*) FROM pre_keys WHERE id = ?", [Self.preKeyId]),
            0,
            "the one-time prekey B served was not deleted"
        )
        XCTAssertEqual(try bob.store.isKyberPreKeyUsed(id: Self.kyberPreKeyId), true)
        XCTAssertEqual(try alice.store.identity(for: bob.address, context: context), bob.identity.identityKey)
        XCTAssertEqual(try bob.store.identity(for: alice.address, context: context), alice.identity.identityKey)
    }

    private static let preKeyId: UInt32 = 21
    private static let signedPreKeyId: UInt32 = 22
    private static let kyberPreKeyId: UInt32 = 23

    /// Generates the party's one-time, signed and Kyber prekeys, stores them through its store, and returns the bundle
    /// a server would serve for it.
    private func publishBundle(_ party: Party) throws -> PreKeyBundle {
        let preKey = try PreKeyRecord(id: Self.preKeyId, privateKey: PrivateKey.generate())
        let signedPrivate = PrivateKey.generate()
        let signedSignature = party.identity.privateKey.generateSignature(message: signedPrivate.publicKey.serialize())
        let signedPreKey = try SignedPreKeyRecord(
            id: Self.signedPreKeyId,
            timestamp: 1_700_000_000_000,
            privateKey: signedPrivate,
            signature: signedSignature
        )
        let kyberPair = KEMKeyPair.generate()
        let kyberSignature = party.identity.privateKey.generateSignature(message: kyberPair.publicKey.serialize())
        let kyberPreKey = try KyberPreKeyRecord(
            id: Self.kyberPreKeyId,
            timestamp: 1_700_000_000_000,
            keyPair: kyberPair,
            signature: kyberSignature
        )
        try party.store.storePreKey(preKey, id: Self.preKeyId, context: context)
        try party.store.storeSignedPreKey(signedPreKey, id: Self.signedPreKeyId, context: context)
        try party.store.storeKyberPreKey(kyberPreKey, id: Self.kyberPreKeyId, context: context)

        return try PreKeyBundle(
            registrationId: party.store.localRegistrationId(context: context),
            deviceId: party.address.deviceId,
            prekeyId: Self.preKeyId,
            prekey: preKey.publicKey(),
            signedPrekeyId: Self.signedPreKeyId,
            signedPrekey: signedPreKey.publicKey(),
            signedPrekeySignature: signedSignature,
            identity: party.store.identityKeyPair(context: context).identityKey,
            kyberPrekeyId: Self.kyberPreKeyId,
            kyberPrekey: kyberPreKey.publicKey(),
            kyberPrekeySignature: kyberSignature
        )
    }

    private func sessionRows(_ database: MsgrDatabase, for address: ProtocolAddress) throws -> Int {
        try Fixture.count(
            database,
            "SELECT count(*) FROM sessions WHERE address = ? AND device_id = ?",
            [address.name, address.deviceId]
        )
    }
}
