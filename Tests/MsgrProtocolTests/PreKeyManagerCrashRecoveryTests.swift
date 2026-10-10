import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// AC4: a crash after generation but before the upload never reuses an id; plus re-registration and pool-full
/// recovery, which also re-run the initial batch.
final class PreKeyManagerCrashRecoveryTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testARerunAfterACrashBeforeUploadNeverReusesAnId() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)

        // Generation and storage complete; the process dies before the upload.
        let crashed = try await ProtocolFixture.manager(party, server).prepareInitialBatch()
        XCTAssertTrue(server.requests.isEmpty)
        let firstIds = ProtocolFixture.ids(crashed)
        let firstMax = try XCTUnwrap(firstIds.max())

        // Relaunch: the same Keychain and database file, a new connection and manager.
        let relaunched = try party.reopened()
        XCTAssertFalse(try relaunched.store.preKeyState().initialUploadDone)
        try await ProtocolFixture.manager(relaunched, server).generateInitialBatch()

        let uploads = try ProtocolFixture.uploads(server)
        XCTAssertEqual(uploads.count, 1)
        let secondIds = try ProtocolFixture.ids(XCTUnwrap(uploads.first))
        XCTAssertGreaterThan(try XCTUnwrap(secondIds.min()), firstMax)
        XCTAssertTrue(Set(firstIds).isDisjoint(with: secondIds), "an id was reused")
        XCTAssertTrue(try relaunched.store.preKeyState().initialUploadDone)
    }

    func testAReregisteredIdentityUploadsAFreshBatchWithHigherIds() async throws {
        let root = try XCTUnwrap(directory)
        let party = try ProtocolFixture.party(in: root)
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)
        try await ProtocolFixture.manager(party, server).generateInitialBatch()
        let firstMax = try XCTUnwrap(ProtocolFixture.ids(XCTUnwrap(ProtocolFixture.uploads(server).first)).max())

        // Re-registration writes a new identity into the same Keychain; the database stays.
        let newIdentity = IdentityKeyPair.generate()
        try party.keychain.set(newIdentity.serialize(), for: .identityKeyPair)
        let manager = ProtocolFixture.manager(party, server)
        let pending = try await manager.initialUploadPending()
        XCTAssertTrue(pending)
        try await manager.generateInitialBatch()

        let uploads = try ProtocolFixture.uploads(server)
        XCTAssertEqual(uploads.count, 2)
        let second = try XCTUnwrap(uploads.last)
        XCTAssertEqual(second.identityKey, newIdentity.publicKey.serialize())
        XCTAssertEqual(second.oneTimePreKeys.count, 100)
        XCTAssertGreaterThan(try XCTUnwrap(ProtocolFixture.ids(second).min()), firstMax)
        XCTAssertTrue(try newIdentity.publicKey.verifySignature(
            message: second.signedPreKey.publicKey,
            signature: second.signedPreKey.signature
        ))
    }

    func testPoolFullAfterAnUploadThatLandedRefillsOnlyTheDeficit() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        // The first run's upload landed but the app died before recording it, so this run's full batch overflows.
        server.on(
            ProtocolFixture.putKeys,
            ProtocolFixture.serverError(409, code: "PREKEY_POOL_FULL"),
            ProtocolFixture.accepted
        )
        server.on(ProtocolFixture.getCount, ProtocolFixture.count(oneTime: 100, pqOneTime: 95))

        try await ProtocolFixture.manager(party, server).generateInitialBatch()

        let uploads = try ProtocolFixture.uploads(server)
        XCTAssertEqual(uploads.count, 2)
        XCTAssertEqual(server.requests(ProtocolFixture.getCount).count, 1)
        let first = try XCTUnwrap(uploads.first)
        let fallback = try XCTUnwrap(uploads.last)
        XCTAssertEqual(fallback.oneTimePreKeys.count, 0)
        XCTAssertEqual(fallback.pqOneTimePreKeys.count, 0, "95 is above the refill threshold")
        XCTAssertEqual(fallback.signedPreKey, first.signedPreKey)
        XCTAssertEqual(fallback.pqLastResortPreKey, first.pqLastResortPreKey)
        let state = try party.store.preKeyState()
        XCTAssertTrue(state.initialUploadDone)
        XCTAssertEqual(state.uploadedSignedPreKeyId, state.currentSignedPreKeyId)
    }
}
