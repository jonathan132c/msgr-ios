import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// The uploaded wire keys are what a sender builds a PQXDH session from: a second party turns the CAPTURED `PUT /keys`
/// body into a LibSignalClient bundle (prepending 0x08 to each Kyber key) and the manager's device decrypts. Pins the
/// serve-and-pop semantics: the one-time EC record is deleted after the session store write, the one-time Kyber record
/// is marked used, and the shared last-resort record is never marked used but refuses a replayed base key.
final class PreKeySessionTests: XCTestCase {
    private var directory: URL?
    private let context = NullContext()

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testASessionFromTheUploadedOneTimeKeysConsumesThem() async throws {
        let root = try XCTUnwrap(directory)
        let (bob, upload) = try await publishedDevice(in: root)
        let alice = try ProtocolFixture.party(name: "alice", in: root)
        let oneTime = try XCTUnwrap(upload.oneTimePreKeys.first)
        let kyber = try XCTUnwrap(upload.pqOneTimePreKeys.first)

        let message = try send(
            "hi",
            from: alice,
            as: "alice",
            bundle: bundle(bob, upload, preKey: oneTime, kyber: kyber)
        )
        let plaintext = try receive(message, from: "alice", at: bob)

        XCTAssertEqual(String(bytes: plaintext, encoding: .utf8), "hi")
        XCTAssertNotNil(try bob.store.loadSession(for: address("alice"), context: context))
        XCTAssertEqual(
            try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM pre_keys WHERE id = ?", [oneTime.keyId]),
            0,
            "the served one-time EC record was not deleted"
        )
        XCTAssertEqual(try bob.store.isKyberPreKeyUsed(id: UInt32(kyber.keyId)), true)
        XCTAssertThrowsError(try receive(message, from: "alice", at: bob), "a replayed message decrypted")
    }

    func testTheLastResortKeyServesManySendersButRefusesAReplayedBaseKey() async throws {
        let root = try XCTUnwrap(directory)
        let (bob, upload) = try await publishedDevice(in: root)
        let lastResort = upload.pqLastResortPreKey
        let lastResortId = UInt32(lastResort.keyId)

        for sender in ["carol", "dave"] {
            let party = try ProtocolFixture.party(name: sender, in: root)
            let message = try send(
                "hello",
                from: party,
                as: sender,
                bundle: bundle(bob, upload, preKey: nil, kyber: lastResort)
            )
            XCTAssertEqual(try String(bytes: receive(message, from: sender, at: bob), encoding: .utf8), "hello")
        }
        XCTAssertEqual(try bob.store.isKyberPreKeyUsed(id: lastResortId), false, "a last-resort key was marked used")
        XCTAssertEqual(
            try ProtocolFixture.rows(
                bob.database,
                "SELECT count(*) FROM kyber_base_keys_seen WHERE kyber_id = ?",
                [lastResort.keyId]
            ),
            2
        )

        let replayedBaseKey = PrivateKey.generate().publicKey
        let signedId = UInt32(upload.signedPreKey.keyId)
        try bob.store.markKyberPreKeyUsed(
            id: lastResortId,
            signedPreKeyId: signedId,
            baseKey: replayedBaseKey,
            context: context
        )
        XCTAssertThrowsError(
            try bob.store.markKyberPreKeyUsed(
                id: lastResortId,
                signedPreKeyId: signedId,
                baseKey: replayedBaseKey,
                context: context
            )
        ) { error in
            guard case SignalError.invalidMessage = error else { return XCTFail("unexpected \(error)") }
        }
    }

    // MARK: - Helpers

    private func address(_ name: String) throws -> ProtocolAddress {
        try ProtocolAddress(name: name, deviceId: 1)
    }

    /// The device under test after its initial upload, and the upload the stub server captured.
    private func publishedDevice(in root: URL) async throws -> (ProtocolParty, PreKeyUpload) {
        let bob = try ProtocolFixture.party(name: "bob", in: root)
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)
        try await ProtocolFixture.manager(bob, server).generateInitialBatch()
        return try (bob, XCTUnwrap(ProtocolFixture.uploads(server).first))
    }

    /// The bundle a server would serve, built only from the wire upload.
    private func bundle(
        _ party: ProtocolParty,
        _ upload: PreKeyUpload,
        preKey: MsgrAPI.PreKey?,
        kyber: SignedPreKey
    ) throws -> LibSignalClient.PreKeyBundle {
        let registrationId = try party.store.localRegistrationId(context: context)
        let identity = try IdentityKey(bytes: upload.identityKey)
        let kyberKey = try KyberWireKey.kemPublicKey(fromWire: kyber.publicKey)
        if let preKey {
            return try LibSignalClient.PreKeyBundle(
                registrationId: registrationId,
                deviceId: 1,
                prekeyId: UInt32(preKey.keyId),
                prekey: PublicKey(preKey.publicKey),
                signedPrekeyId: UInt32(upload.signedPreKey.keyId),
                signedPrekey: PublicKey(upload.signedPreKey.publicKey),
                signedPrekeySignature: upload.signedPreKey.signature,
                identity: identity,
                kyberPrekeyId: UInt32(kyber.keyId),
                kyberPrekey: kyberKey,
                kyberPrekeySignature: kyber.signature
            )
        }
        return try LibSignalClient.PreKeyBundle(
            registrationId: registrationId,
            deviceId: 1,
            signedPrekeyId: UInt32(upload.signedPreKey.keyId),
            signedPrekey: PublicKey(upload.signedPreKey.publicKey),
            signedPrekeySignature: upload.signedPreKey.signature,
            identity: identity,
            kyberPrekeyId: UInt32(kyber.keyId),
            kyberPrekey: kyberKey,
            kyberPrekeySignature: kyber.signature
        )
    }

    private func send(
        _ text: String,
        from sender: ProtocolParty,
        as name: String,
        bundle: LibSignalClient.PreKeyBundle
    ) throws -> CiphertextMessage {
        try processPreKeyBundle(
            bundle,
            for: address("bob"),
            ourAddress: address(name),
            sessionStore: sender.store,
            identityStore: sender.store,
            context: context
        )
        let message = try signalEncrypt(
            message: Data(text.utf8),
            for: address("bob"),
            localAddress: address(name),
            sessionStore: sender.store,
            identityStore: sender.store,
            context: context
        )
        XCTAssertEqual(message.messageType, .preKey)
        return message
    }

    private func receive(_ message: CiphertextMessage, from name: String, at receiver: ProtocolParty) throws -> Data {
        try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: message.serialize()),
            from: address(name),
            localAddress: address("bob"),
            sessionStore: receiver.store,
            identityStore: receiver.store,
            preKeyStore: receiver.store,
            signedPreKeyStore: receiver.store,
            kyberPreKeyStore: receiver.store,
            context: context
        )
    }
}
