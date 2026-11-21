import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import MsgrStorage
import XCTest

/// MSGR-9.6-IOS AC1 / AC2 / AC4: the restore coordinator over a stub that verifies every X-Backup signature itself.
///
/// - A fresh store restored from the seeded store's production archive re-archives to EXACTLY the seed's archive lines
///   (row for row through the same read adapters), holds no protocol material, and `GET /backups/info` AND the archive
///   download were signed with the derived auth key (a stub registered with another key refuses them, and refuses an
///   unsigned archive GET: the verification is live).
/// - A wrong key, corruption, an invalid or unplaceable later record, a failed download and a cancellation each end in
///   their own case and leave a preexisting store's every table exactly as it was.
@MainActor
final class BackupRestorerTests: XCTestCase {
    private struct Rig {
        let root: URL
        let database: MsgrDatabase
        let server: BackupRestoreStub.Server
        let restorer: BackupRestorer
    }

    private func rig(preexisting: Bool = false, object: Data? = nil) throws -> Rig {
        let root = try BackupRestoreFixture.directory(self)
        let database = try preexisting
            ? BackupRestoreFixture.preexisting(in: root.appendingPathComponent("store"))
            : BackupRestoreFixture.database(in: root.appendingPathComponent("store"))
        let server = BackupRestoreStub.Server()
        try server.register(keys: BackupKeys(recoveryKey: BackupRestoreFixture.vectorKey))
        try server.store("/archive", object ?? Data(contentsOf: BackupRestoreFixture.fixture("backup-archive-v1.bin")))
        return Rig(
            root: root, database: database, server: server,
            restorer: BackupRestoreFixture.restorer(database, server: server, directory: root)
        )
    }

    private func restore(_ rig: Rig, key: RecoveryKey = BackupRestoreFixture.vectorKey) async -> BackupRestoreFailure? {
        do {
            _ = try await rig.restorer.restore(recoveryKey: key, localAci: BackupArchiveSeed.localAci)
            return nil
        } catch {
            return error
        }
    }

    private func assertImportsNothing(
        _ rig: Rig, key: RecoveryKey = BackupRestoreFixture.vectorKey, expect failure: BackupRestoreFailure,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let before = try BackupRestoreFixture.dump(rig.database)
        let result = await restore(rig, key: key)
        XCTAssertEqual(result, failure, file: file, line: line)
        XCTAssertEqual(try BackupRestoreFixture.dump(rig.database), before, "the store changed", file: file, line: line)
        let work = rig.root.appendingPathComponent("work")
        XCTAssertEqual(
            (try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? [],
            [],
            "the run directory survived",
            file: file,
            line: line
        )
    }

    func testAFreshStoreRestoresTheSeedRowForRowWithoutProtocolMaterial() async throws {
        let rig = try rig()
        let outcome = try await rig.restorer.restore(
            recoveryKey: BackupRestoreFixture.vectorKey, localAci: BackupArchiveSeed.localAci
        )
        XCTAssertEqual(outcome.tier, .free)
        XCTAssertEqual(outcome.conversations, BackupArchiveSeed.conversations.count)
        XCTAssertEqual(outcome.messages, BackupArchiveSeed.archivedMessages)
        XCTAssertEqual(outcome.pointers, BackupArchiveSeed.pointerIDs.count)
        let expected = try String(contentsOf: BackupRestoreFixture.fixture("backup-archive-v1.jsonl"), encoding: .utf8)
        XCTAssertEqual(try BackupRestoreFixture.archivedLines(rig.database), expected)
        XCTAssertEqual(try BackupRestoreFixture.protocolRowCount(rig.database), 0)
    }

    func testInfoAndTheArchiveDownloadAreSignedWithTheDerivedAuthKeyAndCarryNoCredential() async throws {
        let rig = try rig()
        _ = try await rig.restorer.restore(
            recoveryKey: BackupRestoreFixture.vectorKey, localAci: BackupArchiveSeed.localAci
        )
        XCTAssertEqual(rig.server.verifiedSignedRequests, ["GET /v1/backups/info", "GET /archive"])
        let archive = try XCTUnwrap(rig.server.requests.last)
        XCTAssertEqual(archive.url?.query(), "signed=get", "the presigned URL must be fetched unchanged")
        let paths = rig.server.requests.map { "\($0.httpMethod ?? "") \($0.url?.path() ?? "")" }
        XCTAssertEqual(paths, ["GET /v1/backups/info", "GET /archive"])
        for request in rig.server.requests {
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }
    }

    func testAServerHoldingAnotherKeyRefusesTheSignatureAndNothingIsImported() async throws {
        let rig = try rig(preexisting: true)
        try rig.server.register(keys: BackupKeys(recoveryKey: BackupRestoreFixture.otherKey))
        try await assertImportsNothing(rig, expect: .noBackupForKey)
        XCTAssertTrue(rig.server.verifiedSignedRequests.isEmpty)
    }

    func testAWrongKeyFailsAtTheFirstChunkAndImportsNothing() async throws {
        let rig = try rig(preexisting: true)
        // The server files this backup under the other key's id, but the archive is sealed under the vector key.
        try rig.server.register(keys: BackupKeys(recoveryKey: BackupRestoreFixture.otherKey))
        try await assertImportsNothing(rig, key: BackupRestoreFixture.otherKey, expect: .wrongKey)
    }

    func testCorruptionInTheFinalChunkImportsNothing() async throws {
        var object = try BackupRestoreFixture.seal(BackupRestoreFixture.multiChunkLines())
        object[object.count - 3] ^= 0x10
        try await assertImportsNothing(rig(preexisting: true, object: object), expect: .corrupted)
    }

    func testAnInvalidLaterRecordImportsNothing() async throws {
        var lines = BackupRestoreFixture.multiChunkLines()
        lines.append(#"{"t":"message","conversationId":"c1","senderAci":"a","timestamp":1,"status":"lost"}"#)
        try await assertImportsNothing(
            rig(preexisting: true, object: BackupRestoreFixture.seal(lines)),
            expect: .invalidArchive
        )
    }

    func testALaterRecordThatNamesNothingInTheArchiveRollsTheImportBack() async throws {
        var lines = BackupRestoreFixture.multiChunkLines()
        lines.append(BackupArchiveRecord.pin(.init(
            conversationId: "c1", targetTimestamp: 42, targetAuthorAci: BackupArchiveSeed.ana
        )).line)
        try await assertImportsNothing(
            rig(preexisting: true, object: BackupRestoreFixture.seal(lines)),
            expect: .invalidArchive
        )
    }

    func testADownloadFailureIsNotADecryptFailure() async throws {
        let failed = try rig(preexisting: true)
        failed.server.fail("/archive", status: 503)
        try await assertImportsNothing(failed, expect: .downloadFailed)
        let dropped = try rig(preexisting: true)
        dropped.server.drop("/v1/backups/info")
        try await assertImportsNothing(dropped, expect: .downloadFailed)
    }

    func testABackupWithoutAnArchiveSaysSo() async throws {
        let rig = try rig(preexisting: true)
        rig.server.remove("/archive")
        try await assertImportsNothing(rig, expect: .noArchive)
    }

    func testCancellingDuringTheDownloadImportsNothing() async throws {
        let rig = try rig(preexisting: true)
        let before = try BackupRestoreFixture.dump(rig.database)
        let arrived = expectation(description: "the archive GET reached the server and is held there")
        rig.server.hold("/archive") { arrived.fulfill() }
        let restorer = rig.restorer
        let task = Task {
            try await restorer.restore(
                recoveryKey: BackupRestoreFixture.vectorKey,
                localAci: BackupArchiveSeed.localAci
            )
        }
        await fulfillment(of: [arrived], timeout: 10)
        task.cancel()
        rig.server.release("/archive")
        do {
            _ = try await task.value
            XCTFail("a cancelled restore completed")
        } catch {
            XCTAssertEqual(error as? BackupRestoreFailure, .cancelled)
        }
        XCTAssertEqual(try BackupRestoreFixture.dump(rig.database), before)
    }

    func testOneRestoreAtATime() async throws {
        let rig = try rig()
        let arrived = expectation(description: "the first restore's archive GET is held")
        rig.server.hold("/archive") { arrived.fulfill() }
        let restorer = rig.restorer
        let first = Task {
            try await restorer.restore(
                recoveryKey: BackupRestoreFixture.vectorKey,
                localAci: BackupArchiveSeed.localAci
            )
        }
        await fulfillment(of: [arrived], timeout: 10)
        let second = await restore(rig)
        XCTAssertEqual(second, .busy)
        rig.server.release("/archive")
        _ = try await first.value
    }
}
