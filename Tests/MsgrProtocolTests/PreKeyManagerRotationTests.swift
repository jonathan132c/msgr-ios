import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// AC2: a signed prekey older than 48 hours is rotated (with the last-resort Kyber record); the old record is kept.
final class PreKeyManagerRotationTests: XCTestCase {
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

    func testASignedPreKey49HoursOldIsRotatedAndTheOldRecordKept() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)
        server.on(ProtocolFixture.getCount, ProtocolFixture.count(oneTime: 100, pqOneTime: 100))
        let clock = TestClock()
        let manager = ProtocolFixture.manager(party, server, clock: clock)
        try await manager.generateInitialBatch()
        let before = try party.store.preKeyState()
        let oldSigned = try XCTUnwrap(before.currentSignedPreKeyId)
        let oldLastResort = try XCTUnwrap(before.currentLastResortKyberId)

        clock.advance(hours: 49)
        try await manager.rotateIfNeeded()

        let after = try party.store.preKeyState()
        let newSigned = try XCTUnwrap(after.currentSignedPreKeyId)
        let newLastResort = try XCTUnwrap(after.currentLastResortKyberId)
        XCTAssertNotEqual(newSigned, oldSigned)
        XCTAssertGreaterThan(newSigned, oldSigned)
        XCTAssertGreaterThan(newLastResort, oldLastResort)
        XCTAssertEqual(after.uploadedSignedPreKeyId, newSigned)
        XCTAssertEqual(after.uploadedLastResortKyberId, newLastResort)
        XCTAssertEqual(after.lastRotationAt, clock.milliseconds)

        let uploads = try ProtocolFixture.uploads(server)
        XCTAssertEqual(uploads.count, 2)
        let rotation = try XCTUnwrap(uploads.last)
        XCTAssertEqual(rotation.signedPreKey.keyId, Int(newSigned))
        XCTAssertEqual(rotation.pqLastResortPreKey.keyId, Int(newLastResort))
        XCTAssertEqual(rotation.oneTimePreKeys.count, 0)
        XCTAssertEqual(rotation.pqOneTimePreKeys.count, 0)
        let identity = party.identity.publicKey
        XCTAssertTrue(try identity.verifySignature(
            message: rotation.signedPreKey.publicKey,
            signature: rotation.signedPreKey.signature
        ))
        XCTAssertTrue(try identity.verifySignature(
            message: Data([0x08]) + rotation.pqLastResortPreKey.publicKey,
            signature: rotation.pqLastResortPreKey.signature
        ))

        XCTAssertNoThrow(try party.store.loadSignedPreKey(id: oldSigned, context: context), "the old record is gone")
        XCTAssertNoThrow(try party.store.loadKyberPreKey(id: oldLastResort, context: context))
        XCTAssertEqual(
            try party.store.loadSignedPreKey(id: newSigned, context: context).timestamp,
            UInt64(clock.milliseconds)
        )
    }

    func testASignedPreKey47HoursOldIsKeptAndNothingIsUploaded() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)
        server.on(ProtocolFixture.getCount, ProtocolFixture.count(oneTime: 100, pqOneTime: 100))
        let clock = TestClock()
        let manager = ProtocolFixture.manager(party, server, clock: clock)
        try await manager.generateInitialBatch()
        let before = try party.store.preKeyState()

        clock.advance(hours: 47)
        try await manager.rotateIfNeeded()

        let after = try party.store.preKeyState()
        XCTAssertEqual(after.currentSignedPreKeyId, before.currentSignedPreKeyId)
        XCTAssertEqual(after.currentLastResortKyberId, before.currentLastResortKyberId)
        XCTAssertEqual(server.requests(ProtocolFixture.putKeys).count, 1, "an unchanged state was uploaded again")
        XCTAssertEqual(server.requests(ProtocolFixture.getCount).count, 1)
    }

    func testARotationWhoseUploadNeverLandedIsUploadedOnTheNextRun() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)
        server.on(ProtocolFixture.getCount, ProtocolFixture.count(oneTime: 100, pqOneTime: 100))
        let clock = TestClock()
        try await ProtocolFixture.manager(party, server, clock: clock).generateInitialBatch()

        // The rotation's PUT fails and the task is cancelled during the backoff (the app went to the background).
        // A second stub host scripts "500, then 204" from a clean queue.
        let flaky = ProtocolFixture.server()
        flaky.on(ProtocolFixture.putKeys, RouteResponse(status: 500), ProtocolFixture.accepted)
        flaky.on(ProtocolFixture.getCount, ProtocolFixture.count(oneTime: 100, pqOneTime: 100))
        clock.advance(hours: 49)
        let interrupted = ProtocolFixture.manager(party, flaky, clock: clock, sleeper: RecordingSleeper(cancelAfter: 1))
        do throws(PreKeyFailure) {
            try await interrupted.rotateIfNeeded()
            XCTFail("expected the cancelled backoff to end the run")
        } catch {
            XCTAssertEqual(error, .cancelled)
        }
        let stranded = try party.store.preKeyState()
        XCTAssertNotEqual(stranded.currentSignedPreKeyId, stranded.uploadedSignedPreKeyId)
        XCTAssertEqual(flaky.requests(ProtocolFixture.putKeys).count, 1)

        // An hour later the new signed prekey is not stale, but it never reached the server.
        clock.advance(hours: 1)
        try await ProtocolFixture.manager(party, flaky, clock: clock).rotateIfNeeded()

        let state = try party.store.preKeyState()
        XCTAssertEqual(state.currentSignedPreKeyId, stranded.currentSignedPreKeyId, "it rotated a second time")
        XCTAssertEqual(state.uploadedSignedPreKeyId, state.currentSignedPreKeyId)
        XCTAssertEqual(state.uploadedLastResortKyberId, state.currentLastResortKyberId)
        XCTAssertEqual(flaky.requests(ProtocolFixture.putKeys).count, 2, "the stranded rotation was not re-uploaded")
        let last = try XCTUnwrap(ProtocolFixture.uploads(flaky).last)
        XCTAssertEqual(last.signedPreKey.keyId, state.currentSignedPreKeyId.map(Int.init))
        XCTAssertEqual(last.pqLastResortPreKey.keyId, state.currentLastResortKyberId.map(Int.init))
    }

    func testStaleNonCurrentSignedAndLastResortRecordsArePrunedAfter30Days() async throws {
        let party = try ProtocolFixture.party(in: XCTUnwrap(directory))
        let server = ProtocolFixture.server()
        server.on(ProtocolFixture.putKeys, ProtocolFixture.accepted)
        server.on(ProtocolFixture.getCount, ProtocolFixture.count(oneTime: 100, pqOneTime: 100))
        let clock = TestClock()
        let manager = ProtocolFixture.manager(party, server, clock: clock)
        try await manager.generateInitialBatch()
        let first = try party.store.preKeyState()
        let firstSigned = try XCTUnwrap(first.currentSignedPreKeyId)
        let firstLastResort = try XCTUnwrap(first.currentLastResortKyberId)

        clock.advance(hours: 49)
        try await manager.rotateIfNeeded()
        XCTAssertNoThrow(try party.store.loadSignedPreKey(id: firstSigned, context: context))

        clock.advance(hours: 31 * 24)
        try await manager.rotateIfNeeded()

        let current = try party.store.preKeyState()
        XCTAssertThrowsError(try party.store.loadSignedPreKey(id: firstSigned, context: context))
        XCTAssertThrowsError(try party.store.loadKyberPreKey(id: firstLastResort, context: context))
        XCTAssertNoThrow(try party.store.loadSignedPreKey(
            id: XCTUnwrap(current.currentSignedPreKeyId),
            context: context
        ))
        XCTAssertNoThrow(
            try party.store.loadKyberPreKey(id: XCTUnwrap(current.currentLastResortKyberId), context: context)
        )
        XCTAssertEqual(
            try ProtocolFixture.rows(party.database, "SELECT count(*) FROM kyber_pre_keys WHERE last_resort = 0"),
            100,
            "a one-time Kyber record was pruned"
        )
        XCTAssertEqual(try ProtocolFixture.rows(party.database, "SELECT count(*) FROM pre_keys"), 100)
    }
}
