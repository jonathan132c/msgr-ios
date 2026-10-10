import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// AC3: `GET /keys/count` below 10 refills that pool up to 100; at 10 or above nothing is uploaded.
final class PreKeyManagerRefillTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testSevenOneTimeKeysLeftUploads93AndNoKyberKeys() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)
        server.on(ProtocolFixture.getCount, ProtocolFixture.count(oneTime: 7, pqOneTime: 100))
        let clock = TestClock()
        let manager = ProtocolFixture.manager(party, server, clock: clock)
        try await manager.generateInitialBatch()
        let initial = try XCTUnwrap(ProtocolFixture.uploads(server).first)
        let initialMax = try XCTUnwrap(ProtocolFixture.ids(initial).max())

        clock.advance(hours: 1)
        try await manager.rotateIfNeeded()

        let uploads = try ProtocolFixture.uploads(server)
        XCTAssertEqual(uploads.count, 2, "exactly one refill upload")
        let refill = try XCTUnwrap(uploads.last)
        XCTAssertEqual(refill.oneTimePreKeys.count, 93)
        XCTAssertEqual(refill.pqOneTimePreKeys.count, 0)
        XCTAssertEqual(refill.signedPreKey, initial.signedPreKey, "a fresh signed prekey was rotated")
        XCTAssertEqual(refill.pqLastResortPreKey, initial.pqLastResortPreKey)
        XCTAssertEqual(refill.identityKey, initial.identityKey)
        for key in refill.oneTimePreKeys {
            XCTAssertGreaterThan(key.keyId, initialMax, "refill id \(key.keyId) is not above the initial batch")
        }
        XCTAssertEqual(try ProtocolFixture.rows(party.database, "SELECT count(*) FROM pre_keys"), 193)
    }

    func testTenOfEachLeftUploadsNothingButRecordsTheCheck() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)
        server.on(ProtocolFixture.getCount, ProtocolFixture.count(oneTime: 10, pqOneTime: 10))
        let clock = TestClock()
        let manager = ProtocolFixture.manager(party, server, clock: clock)
        try await manager.generateInitialBatch()
        XCTAssertEqual(server.requests(ProtocolFixture.putKeys).count, 1)

        clock.advance(hours: 1)
        try await manager.rotateIfNeeded()

        XCTAssertEqual(server.requests(ProtocolFixture.getCount).count, 1)
        XCTAssertEqual(server.requests(ProtocolFixture.putKeys).count, 1, "10/10 must not upload")
        XCTAssertEqual(try party.store.preKeyState().lastCountCheckAt, clock.milliseconds)
    }

    func testAKyberPoolBelowTenIsRefilledWithSignedKyberKeys() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)
        server.on(ProtocolFixture.getCount, ProtocolFixture.count(oneTime: 50, pqOneTime: 0))
        let clock = TestClock()
        let manager = ProtocolFixture.manager(party, server, clock: clock)
        try await manager.generateInitialBatch()

        clock.advance(hours: 1)
        try await manager.rotateIfNeeded()

        let refill = try XCTUnwrap(ProtocolFixture.uploads(server).last)
        XCTAssertEqual(refill.oneTimePreKeys.count, 0)
        XCTAssertEqual(refill.pqOneTimePreKeys.count, 100)
        for kyber in refill.pqOneTimePreKeys {
            XCTAssertEqual(kyber.publicKey.count, 1568)
            XCTAssertTrue(try party.identity.publicKey.verifySignature(
                message: Data([0x08]) + kyber.publicKey,
                signature: kyber.signature
            ))
        }
    }

    func testTheDeficitRule() {
        XCTAssertEqual(PreKeyManager.deficit(0), 100)
        XCTAssertEqual(PreKeyManager.deficit(7), 93)
        XCTAssertEqual(PreKeyManager.deficit(9), 91)
        XCTAssertEqual(PreKeyManager.deficit(10), 0)
        XCTAssertEqual(PreKeyManager.deficit(100), 0)
    }
}
