import Foundation
@testable import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-9.7-IOS AC4 at the coordinator: Turn off's `BackupRunGate.stop()` cancels an in-flight run and returns only
/// once it settled, so no PUT is sent after it and a PUT that was already on the wire never records success (no late
/// completion recreates the backup or reports On). A stopped gate refuses a new run before any request.
///
/// Pre-fix red (recorded in the lane journal): against the runner without gate checkpoints `stop()` returned at once,
/// the released upload-url answer led to a PUT and `recordBackupSuccess`, and both first tests failed.
final class BackupRunnerCancelTests: XCTestCase {
    private static let route = "POST /v1/backups/upload-url"
    private static let uploadResponse = #"{"uploadUrl":"https://objects.test/backups/archive","uploadHeaders":{}}"#

    /// A PUT that parks until the test releases it or the run is cancelled, then answers 2xx either way — the worst
    /// case: the object reached the store, and only the runner's own checkpoint keeps success unrecorded.
    final class ParkedTransport: AttachmentObjectTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Void, Never>?
        private var released = false
        private var count = 0
        let arrived: XCTestExpectation
        let blocks: Bool

        init(arrived: XCTestExpectation, blocks: Bool = true) {
            self.arrived = arrived
            self.blocks = blocks
        }

        var puts: Int {
            lock.withLock { count }
        }

        func release() {
            let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
                released = true
                defer { waiting = nil }
                return waiting
            }
            continuation?.resume()
        }

        func put(fileAt _: URL, to _: URL, headers _: [String: String]) async throws(MsgrAPIError) {
            lock.withLock { count += 1 }
            arrived.fulfill()
            guard blocks else { return }
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    let resumeNow: Bool = lock.withLock {
                        guard !released else { return true }
                        waiting = continuation
                        return false
                    }
                    if resumeNow {
                        continuation.resume()
                    }
                }
            } onCancel: {
                self.release()
            }
        }

        func get(from _: URL) async throws(MsgrAPIError) -> URL {
            throw .transport(URLError(.unsupportedURL))
        }
    }

    private struct Harness {
        let server: RouteStubURLProtocol.Server
        let keychain: InMemoryKeychain
        let database: MsgrDatabase
        let work: URL
        let gate = BackupRunGate()

        var preferences: PreferencesStore {
            PreferencesStore(database: database)
        }

        func runner(transport: any AttachmentObjectTransport) -> BackupRunner {
            BackupRunner(
                database: database, keychain: keychain, client: server.client, transport: transport,
                localAci: BackupArchiveSeed.localAci, workDirectory: work, now: { 1_760_000_000_000 },
                makeNonce: { Data(repeating: 0x5A, count: 12) }, gate: gate
            )
        }
    }

    private func makeHarness() throws -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupRunnerCancel-\(UUID().uuidString)", isDirectory: true)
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

    /// The run's failure, or nil when it succeeded.
    private static func failure(of runner: BackupRunner) async -> BackupRunFailure? {
        do {
            _ = try await runner.run()
            return nil
        } catch {
            return error
        }
    }

    func testTurnOffCancelsAnInFlightUpload() async throws {
        let harness = try makeHarness()
        harness.server.on(Self.route, .json(200, Self.uploadResponse))
        let requested = expectation(description: "the upload-url request reached the server")
        harness.server.hold(Self.route) { requested.fulfill() }
        let transport = ParkedTransport(arrived: expectation(description: "no PUT"), blocks: false)
        transport.arrived.isInverted = true
        let runner = harness.runner(transport: transport)
        let run = Task { await BackupRunnerCancelTests.failure(of: runner) }
        await fulfillment(of: [requested], timeout: 10)

        await harness.gate.stop()
        XCTAssertEqual(harness.gate.runningCount, 0, "stop() returned before the run settled")
        harness.server.release(Self.route)
        let failure = await run.value

        XCTAssertEqual(failure, .uploadFailed, "a stopped run must not complete")
        await fulfillment(of: [transport.arrived], timeout: 0.5)
        XCTAssertEqual(transport.puts, 0, "a PUT was sent after Turn off")
        XCTAssertNil(try harness.preferences.readBackupLastSuccess())
        XCTAssertEqual(try harness.preferences.readBackupSetup().state, .pendingFirstBackup)
    }

    /// The scheduled task's expiry cancels the task awaiting `run()`; that cancel must reach the gated work, so the run
    /// ends before the PUT instead of uploading and recording success past the OS deadline.
    func testCancellingTheAwaitingTaskCancelsTheRun() async throws {
        let harness = try makeHarness()
        harness.server.on(Self.route, .json(200, Self.uploadResponse))
        let requested = expectation(description: "the upload-url request reached the server")
        harness.server.hold(Self.route) { requested.fulfill() }
        let transport = ParkedTransport(arrived: expectation(description: "no PUT"), blocks: false)
        transport.arrived.isInverted = true
        let runner = harness.runner(transport: transport)
        let run = Task { await BackupRunnerCancelTests.failure(of: runner) }
        await fulfillment(of: [requested], timeout: 10)

        run.cancel()
        harness.server.release(Self.route)
        let failure = await run.value

        XCTAssertEqual(failure, .uploadFailed, "a cancelled run must not complete")
        await fulfillment(of: [transport.arrived], timeout: 0.5)
        XCTAssertEqual(transport.puts, 0, "a PUT was sent after the run was cancelled")
        XCTAssertNil(try harness.preferences.readBackupLastSuccess())
        XCTAssertEqual(harness.gate.runningCount, 0)
    }

    func testAPutOnTheWireWhenTurnedOffNeverRecordsSuccess() async throws {
        let harness = try makeHarness()
        harness.server.on(Self.route, .json(200, Self.uploadResponse))
        let transport = ParkedTransport(arrived: expectation(description: "the PUT started"))
        let runner = harness.runner(transport: transport)
        let run = Task { await BackupRunnerCancelTests.failure(of: runner) }
        await fulfillment(of: [transport.arrived], timeout: 10)

        await harness.gate.stop()
        transport.release()
        let failure = await run.value

        XCTAssertEqual(failure, .recordFailed, "a PUT that answered after Turn off must not record success")
        XCTAssertNil(try harness.preferences.readBackupLastSuccess(), "a late completion recorded success")
        XCTAssertEqual(try harness.preferences.readBackupSetup().state, .pendingFirstBackup)
    }

    func testAStoppedGateRefusesANewRunBeforeAnyRequestAndResumeAcceptsAgain() async throws {
        let harness = try makeHarness()
        harness.server.on(Self.route, .json(200, Self.uploadResponse))
        let transport = ParkedTransport(arrived: expectation(description: "one PUT after resume"), blocks: false)
        let runner = harness.runner(transport: transport)

        await harness.gate.stop()
        do {
            _ = try await runner.run()
            XCTFail("a stopped gate must refuse the run")
        } catch {
            XCTAssertEqual(error, .busy)
        }
        XCTAssertEqual(harness.server.requests.count, 0)

        harness.gate.resume()
        _ = try await runner.run()
        await fulfillment(of: [transport.arrived], timeout: 10)
        XCTAssertEqual(harness.server.requests(Self.route).count, 1)
        XCTAssertEqual(try harness.preferences.readBackupSetup().state, .on)
    }
}
