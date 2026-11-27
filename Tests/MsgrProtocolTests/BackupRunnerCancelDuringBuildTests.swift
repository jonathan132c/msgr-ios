import Foundation
@testable import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-11.169-IOS (review nit 3 of MSGR-9.7-IOS): a stop or a cancellation that lands while the archive is being
/// built ends the build at its next page boundary instead of waiting out the whole synchronous build, so the scheduled
/// task's expiry (`run.cancel()`) and Turn off (`BackupRunGate.stop()`) settle promptly. The two triggers are separate
/// cases: the expiry cancels the task awaiting `run()`, Turn off stops the gate.
///
/// Pre-fix red (recorded in the lane journal): the writer had no checkpoint, so the build ran to completion after the
/// stop / cancel (`completedBuilds == 1`) and only the upload checkpoint ended the run.
final class BackupRunnerCancelDuringBuildTests: XCTestCase {
    /// Parks the run inside its build (the base nonce is drawn as the build starts) until the test releases it, and
    /// counts the builds that ran to completion (`measuredSize` sees every finished free-tier archive).
    private final class BuildPause: @unchecked Sendable {
        let reached: XCTestExpectation
        private let release = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var finished = 0

        init(reached: XCTestExpectation) {
            self.reached = reached
        }

        var completedBuilds: Int {
            lock.withLock { finished }
        }

        func nonce() -> Data {
            reached.fulfill()
            _ = release.wait(timeout: .now() + 10)
            return Data(repeating: 0x5A, count: 12)
        }

        func resume() {
            release.signal()
        }

        func measured(_ size: Int64) -> Int64 {
            lock.withLock { finished += 1 }
            return size
        }
    }

    private struct Harness {
        let server: RouteStubURLProtocol.Server
        let keychain: InMemoryKeychain
        let database: MsgrDatabase
        let work: URL
        let gate = BackupRunGate()

        func runner(transport: any AttachmentObjectTransport, pause: BuildPause) -> BackupRunner {
            BackupRunner(
                database: database, keychain: keychain, client: server.client, transport: transport,
                localAci: BackupArchiveSeed.localAci, workDirectory: work, now: { 1_760_000_000_000 },
                makeNonce: { pause.nonce() }, measuredSize: { pause.measured($0) }, gate: gate
            )
        }
    }

    private func makeHarness() throws -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupRunnerCancelDuringBuild-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let keychain = InMemoryKeychain()
        let database = try BackupArchiveSeed.database(in: root.appendingPathComponent("db"), keychain: keychain)
        let keys = try BackupKeys(recoveryKey: BackupKeysVectorTests.vectorKey())
        try keychain.set(keys.backupId, for: .backupId)
        try keychain.set(keys.authKeyBytes, for: .backupAuthKey)
        try keychain.set(keys.archiveKey, for: .backupArchiveKey)
        try PreferencesStore(database: database).writeBackupSetup(
            StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .free, activeTier: .free)
        )
        return Harness(
            server: RouteStubURLProtocol.makeServer(),
            keychain: keychain,
            database: database,
            work: root.appendingPathComponent("work", isDirectory: true)
        )
    }

    private static func failure(of runner: BackupRunner) async -> BackupRunFailure? {
        do {
            _ = try await runner.run()
            return nil
        } catch {
            return error
        }
    }

    /// The BGTask expiry path: its handler cancels the task awaiting the run.
    func testCancellingTheAwaitingTaskEndsTheArchiveBuildEarly() async throws {
        let harness = try makeHarness()
        let pause = BuildPause(reached: expectation(description: "the archive build started"))
        let transport = BackupRunnerCancelTests.ParkedTransport(
            arrived: XCTestExpectation(description: "a PUT"), blocks: false
        )
        let run = Task {
            await BackupRunnerCancelDuringBuildTests.failure(of: harness.runner(transport: transport, pause: pause))
        }
        await fulfillment(of: [pause.reached], timeout: 10)

        run.cancel()
        pause.resume()
        let failure = await run.value

        XCTAssertEqual(failure, .uploadFailed, "a cancelled run must end before the upload")
        XCTAssertEqual(pause.completedBuilds, 0, "the archive build ran to completion after the run was cancelled")
        XCTAssertEqual(transport.puts, 0)
        XCTAssertEqual(harness.server.requests.count, 0, "a cancelled run sent a request")
        XCTAssertNil(try PreferencesStore(database: harness.database).readBackupLastSuccess())
        XCTAssertEqual(harness.gate.runningCount, 0)
    }

    /// Turn off's path: `stop()` stops the gate (and cancels the run) while the archive is being built.
    func testStoppingTheGateEndsTheArchiveBuildEarly() async throws {
        let harness = try makeHarness()
        let stopped = expectation(description: "stop() cancelled the registered runs")
        let probe = try XCTUnwrap(harness.gate.begin { stopped.fulfill() })
        let pause = BuildPause(reached: expectation(description: "the archive build started"))
        let transport = BackupRunnerCancelTests.ParkedTransport(
            arrived: XCTestExpectation(description: "a PUT"), blocks: false
        )
        let run = Task {
            await BackupRunnerCancelDuringBuildTests.failure(of: harness.runner(transport: transport, pause: pause))
        }
        await fulfillment(of: [pause.reached], timeout: 10)

        let stopping = Task { await harness.gate.stop() }
        await fulfillment(of: [stopped], timeout: 10)
        XCTAssertTrue(harness.gate.isStopped)
        pause.resume()
        let failure = await run.value
        harness.gate.end(probe)
        await stopping.value

        XCTAssertEqual(failure, .uploadFailed, "a stopped run must end before the upload")
        XCTAssertEqual(pause.completedBuilds, 0, "the archive build ran to completion after Turn off stopped it")
        XCTAssertEqual(transport.puts, 0)
        XCTAssertEqual(harness.server.requests.count, 0, "a stopped run sent a request")
        XCTAssertNil(try PreferencesStore(database: harness.database).readBackupLastSuccess())
        XCTAssertEqual(harness.gate.runningCount, 0)
    }
}
