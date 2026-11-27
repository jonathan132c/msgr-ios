import Foundation
@testable import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-9.7-IOS AC4 at the protocol layer: Turn off cancels the in-flight run and waits for it to settle BEFORE the
/// signed `DELETE /v1/backups` (no device credential), deletes the three derived Keychain items and stores Off only
/// after the server deleted the backup (204, or 404 for one already gone), and on a failed DELETE changes nothing.
final class BackupDisablerTests: XCTestCase {
    private static let uploadRoute = "POST /v1/backups/upload-url"
    private static let deleteRoute = "DELETE /v1/backups"

    private struct Harness {
        let server: RouteStubURLProtocol.Server
        let keychain: InMemoryKeychain
        let database: MsgrDatabase
        let work: URL
        let gate = BackupRunGate()

        var preferences: PreferencesStore {
            PreferencesStore(database: database)
        }

        var disabler: BackupDisabler {
            BackupDisabler(
                database: database, keychain: keychain, client: server.client, gate: gate, now: { 1_760_000_000_000 }
            )
        }

        func storedItems() throws -> [KeychainItem] {
            try BackupEnroller.items.filter { try keychain.get($0) != nil }
        }
    }

    private func makeHarness() throws -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupDisabler-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let keychain = InMemoryKeychain()
        let database = try BackupArchiveSeed.database(in: root.appendingPathComponent("db"), keychain: keychain)
        let keys = try BackupKeys(recoveryKey: BackupKeysVectorTests.vectorKey())
        try keychain.set(keys.backupId, for: .backupId)
        try keychain.set(keys.authKeyBytes, for: .backupAuthKey)
        try keychain.set(keys.archiveKey, for: .backupArchiveKey)
        let preferences = PreferencesStore(database: database)
        try preferences.writeBackupSetup(StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .free))
        try preferences.recordBackupSuccess(at: 1_700_000_000_000)
        try preferences.writeBackupSetup(StoredBackupSetup(state: .on, tierIntent: .free, activeTier: .free))
        return Harness(
            server: RouteStubURLProtocol.makeServer(), keychain: keychain, database: database,
            work: root.appendingPathComponent("work", isDirectory: true)
        )
    }

    private static func failure(of disabler: BackupDisabler) async -> BackupDisableFailure? {
        do {
            try await disabler.turnOff()
            return nil
        } catch {
            return error
        }
    }

    func testTurnOffSettlesTheRunningBackupBeforeDeletingThenClearsKeysAndState() async throws {
        let harness = try makeHarness()
        harness.server.on(Self.uploadRoute, .json(200, #"{"uploadUrl":"https://objects.test/a","uploadHeaders":{}}"#))
        harness.server.on(Self.deleteRoute, RouteResponse(status: 204, body: Data()))
        let requested = expectation(description: "the run's upload-url request is in flight")
        harness.server.hold(Self.uploadRoute) { requested.fulfill() }
        let gate = harness.gate
        let runsAtDelete = LockedBox<Int?>(nil)
        let deleting = expectation(description: "the DELETE arrived")
        harness.server.hold(Self.deleteRoute) {
            runsAtDelete.set(gate.runningCount)
            deleting.fulfill()
        }
        let runner = BackupRunner(
            database: harness.database, keychain: harness.keychain, client: harness.server.client,
            transport: BackupRunnerTests.RecordingTransport(), localAci: BackupArchiveSeed.localAci,
            workDirectory: harness.work, gate: gate
        )
        let run = Task { () async -> Bool in await (try? runner.run()) != nil }
        await fulfillment(of: [requested], timeout: 10)

        let disabler = harness.disabler
        let turnOff = Task { await BackupDisablerTests.failure(of: disabler) }
        await fulfillment(of: [deleting], timeout: 10)
        XCTAssertEqual(runsAtDelete.value, 0, "DELETE was sent while a backup run was still registered")
        XCTAssertEqual(try harness.storedItems().count, 3, "keys were deleted before the server answered")
        harness.server.release(Self.deleteRoute)
        let failure = await turnOff.value
        let ranToCompletion = await run.value

        XCTAssertNil(failure)
        XCTAssertFalse(ranToCompletion, "the cancelled run completed")
        XCTAssertEqual(
            harness.server.requests.map(RouteStubURLProtocol.route(of:)), [Self.uploadRoute, Self.deleteRoute]
        )
        let delete = try XCTUnwrap(harness.server.requests(Self.deleteRoute).first)
        XCTAssertNil(delete.value(forHTTPHeaderField: "Authorization"))
        for header in [BackupHeader.id, BackupHeader.timestamp, BackupHeader.signature] {
            XCTAssertNotNil(delete.value(forHTTPHeaderField: header), "\(header) missing")
        }
        XCTAssertEqual(try harness.storedItems(), [])
        XCTAssertEqual(try harness.preferences.readBackupSetup(), StoredBackupSetup(state: .off, tierIntent: nil))
        XCTAssertFalse(gate.isStopped, "Turn off must resume the gate")
    }

    func testAFailedDeleteKeepsKeysAndStateAndSaysNotDeleted() async throws {
        for response in [RouteResponse.json(500, "{}"), .transportFailure, .json(401, "{}")] {
            let harness = try makeHarness()
            harness.server.on(Self.deleteRoute, response)
            do {
                try await harness.disabler.turnOff()
                XCTFail("a failed DELETE must not report success")
            } catch {
                XCTAssertEqual(error, .notDeleted)
            }
            XCTAssertEqual(try harness.storedItems().count, 3)
            XCTAssertEqual(try harness.preferences.readBackupSetup().state, .on)
            XCTAssertEqual(try harness.preferences.readBackupLastSuccess(), 1_700_000_000_000)
            XCTAssertFalse(harness.gate.isStopped)
        }
    }

    func testABackupTheServerNoLongerHasCountsAsDeleted() async throws {
        let harness = try makeHarness()
        harness.server.on(Self.deleteRoute, .json(404, #"{"error":{"code":"NOT_FOUND"}}"#))
        try await harness.disabler.turnOff()
        XCTAssertEqual(try harness.storedItems(), [])
        XCTAssertEqual(try harness.preferences.readBackupSetup().state, .off)
    }

    /// A Turn off whose DELETE succeeded but whose Keychain cleanup stopped part-way (Off stored, one item gone) is
    /// finished by the retry: no false "still on", nothing sent, and the remaining derived keys removed.
    func testRetryAfterAPartialCleanupFinishesIt() async throws {
        let harness = try makeHarness()
        try harness.preferences.writeBackupSetup(StoredBackupSetup(state: .off, tierIntent: nil, activeTier: nil))
        try harness.keychain.delete(.backupId)

        try await harness.disabler.turnOff()

        XCTAssertEqual(harness.server.requests.count, 0, "the server copy is already gone")
        XCTAssertEqual(try harness.storedItems(), [])
        XCTAssertEqual(try harness.preferences.readBackupSetup().state, .off)
    }

    /// One Keychain delete failing does not leave the other derived keys behind.
    func testEveryKeyDeleteIsAttemptedEvenAfterOneFails() async throws {
        let harness = try makeHarness()
        harness.server.on(Self.deleteRoute, RouteResponse(status: 204, body: Data()))
        let keychain = RefusingDeleteKeychain(base: harness.keychain, refused: .backupId)
        let disabler = BackupDisabler(
            database: harness.database, keychain: keychain, client: harness.server.client, gate: harness.gate,
            now: { 1_760_000_000_000 }
        )
        do {
            try await disabler.turnOff()
            XCTFail("a refused delete must not report success")
        } catch {
            XCTAssertEqual(error, .cleanupIncomplete)
        }
        XCTAssertEqual(try harness.storedItems(), [.backupId])

        keychain.refuses = false
        try await disabler.turnOff()
        XCTAssertEqual(try harness.storedItems(), [])
        XCTAssertEqual(harness.server.requests(Self.deleteRoute).count, 1, "the retry must not DELETE again")
    }

    /// Setup's availability check finishes a cleanup left behind once Off is stored (the Turn off button is gone by
    /// then), and never touches the keys of backups that are still on.
    func testAnInterruptedCleanupIsFinishedOnlyOnceOffIsStored() throws {
        let harness = try makeHarness()
        XCTAssertTrue(BackupDisabler.finishInterruptedCleanup(database: harness.database, keychain: harness.keychain))
        XCTAssertEqual(try harness.storedItems().count, 3, "keys of backups that are on were deleted")

        try harness.preferences.writeBackupSetup(StoredBackupSetup(state: .off, tierIntent: nil, activeTier: nil))
        XCTAssertTrue(BackupDisabler.finishInterruptedCleanup(database: harness.database, keychain: harness.keychain))
        XCTAssertEqual(try harness.storedItems(), [])
        XCTAssertEqual(harness.server.requests.count, 0)
    }

    /// A Keychain whose delete of one item fails while `refuses` is set.
    private final class RefusingDeleteKeychain: KeychainStoring, @unchecked Sendable {
        private let base: InMemoryKeychain
        private let refused: KeychainItem
        private let lock = NSLock()
        private var refusing = true

        init(base: InMemoryKeychain, refused: KeychainItem) {
            self.base = base
            self.refused = refused
        }

        var refuses: Bool {
            get { lock.withLock { refusing } }
            set { lock.withLock { refusing = newValue } }
        }

        func set(_ data: Data, account: String) throws(KeychainError) {
            try base.set(data, account: account)
        }

        func get(account: String) throws(KeychainError) -> Data? {
            try base.get(account: account)
        }

        func delete(account: String) throws(KeychainError) {
            if refuses, account == refused.rawValue {
                throw .unexpectedStatus(-25300)
            }
            try base.delete(account: account)
        }
    }

    func testNoStoredKeysSendsNothing() async throws {
        let harness = try makeHarness()
        for item in BackupEnroller.items {
            try harness.keychain.delete(item)
        }
        do {
            try await harness.disabler.turnOff()
            XCTFail("without keys nothing can be deleted")
        } catch {
            XCTAssertEqual(error, .notDeleted)
        }
        XCTAssertEqual(harness.server.requests.count, 0)
        XCTAssertEqual(try harness.preferences.readBackupSetup().state, .on)
    }
}

/// A lock-protected value a `@Sendable` callback writes and the test reads.
final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        lock.withLock { stored }
    }

    func set(_ value: Value) {
        lock.withLock { stored = value }
    }
}
