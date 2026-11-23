import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import MsgrStorage
import XCTest

/// MSGR-9.6-IOS: a restore killed mid-stage leaves its `restore-*` run directory — staged PLAINTEXT archive lines —
/// behind, because its `defer` never ran. The next restore sweeps every abandoned `restore-*` / `backup-*` directory
/// while it holds `BackupOperationOwnership`, before it downloads anything, so even a failed restore cleans up; a
/// restore refused as `.busy` sweeps nothing, so a live run's directory is never touched.
@MainActor
final class BackupRestoreSweepTests: XCTestCase {
    private struct Rig {
        let work: URL
        let server: BackupRestoreStub.Server
        let restorer: BackupRestorer
    }

    private func rig() throws -> Rig {
        let root = try BackupRestoreFixture.directory(self)
        let database = try BackupRestoreFixture.database(in: root.appendingPathComponent("store"))
        let server = BackupRestoreStub.Server()
        try server.register(keys: BackupKeys(recoveryKey: BackupRestoreFixture.vectorKey))
        try server.store("/archive", Data(contentsOf: BackupRestoreFixture.fixture("backup-archive-v1.bin")))
        let work = root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        for name in ["restore-stale", "backup-stale"] {
            let stale = work.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
            try Data("{\"t\":\"message\"}\n".utf8).write(to: stale.appendingPathComponent("records"))
        }
        try Data([0x02]).write(to: work.appendingPathComponent("keep-me"))
        return Rig(
            work: work, server: server,
            restorer: BackupRestoreFixture.restorer(database, server: server, directory: root)
        )
    }

    private func leftovers(_ rig: Rig) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: rig.work.path).sorted()
    }

    private func restore(_ rig: Rig, key: RecoveryKey) async -> BackupRestoreFailure? {
        do {
            _ = try await rig.restorer.restore(recoveryKey: key, localAci: BackupArchiveSeed.localAci)
            return nil
        } catch {
            return error
        }
    }

    func testASuccessfulRestoreSweepsTheRunDirectoriesAKilledEarlierRunLeftBehind() async throws {
        let rig = try rig()
        let result = await restore(rig, key: BackupRestoreFixture.vectorKey)
        XCTAssertNil(result)
        XCTAssertEqual(try leftovers(rig), ["keep-me"], "abandoned run directories must be swept, nothing else")
    }

    func testAWrongKeyRestoreStillSweepsTheAbandonedRunDirectories() async throws {
        let rig = try rig()
        try rig.server.register(keys: BackupKeys(recoveryKey: BackupRestoreFixture.otherKey))
        let result = await restore(rig, key: BackupRestoreFixture.otherKey)
        XCTAssertEqual(result, .wrongKey)
        XCTAssertEqual(try leftovers(rig), ["keep-me"], "abandoned run directories must be swept, nothing else")
    }

    func testARestoreRefusedAsBusySweepsNothing() async throws {
        let rig = try rig()
        XCTAssertTrue(BackupOperationOwnership.acquire(), "another operation holds the ownership")
        let result = await restore(rig, key: BackupRestoreFixture.vectorKey)
        BackupOperationOwnership.release()
        XCTAssertEqual(result, .busy)
        XCTAssertEqual(try leftovers(rig), ["backup-stale", "keep-me", "restore-stale"], "a live run's dir was touched")
        XCTAssertTrue(rig.server.requests.isEmpty)
    }
}
