import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import MsgrSecurity
@testable import MsgrSettingsFeature
@testable import MsgrStorage
import XCTest

/// MSGR-9.7-IOS AC1 / AC3 / AC5 through the production `app.msgr.backup` handler over the production coordinator
/// wiring (`LiveBackupRunning`, the one Back up now uses), a real encrypted database and a route-stubbed server, with
/// the path and clock injected:
/// - Wi-Fi and a 21 h old backup → exactly one upload, then one re-submission for 03:00 local next day; cellular →
///   nothing uploaded, still re-submitted;
/// - a manual Back up now racing the scheduled run → one upload, the loser refused;
/// - a paid tier uploads its media; a paid tier without its provider and unreadable keys are failures (never a
///   successful no-op), and every outcome re-submits.
@MainActor
final class BackupTaskHandlerTests: XCTestCase {
    private static let localAci = "7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d"
    private nonisolated static let nowMillis: Int64 = 1_760_000_000_000 // 2025-10-09 08:53:20 UTC
    private nonisolated static let nextThreeAM = Date(timeIntervalSince1970: 1_760_065_200) // 2025-10-10 03:00 UTC
    private static let uploadRoute = "POST /v1/backups/upload-url"
    private static let putRoute = "PUT /objects/archive"

    /// Records every submitted request.
    final class Submissions: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [BackupSchedule.Request] = []

        var all: [BackupSchedule.Request] {
            lock.withLock { recorded }
        }

        func record(_ request: BackupSchedule.Request) {
            lock.withLock { recorded.append(request) }
        }
    }

    /// A Keychain whose reads fail, as on a locked phone (the backup keys are WhenUnlockedThisDeviceOnly).
    struct LockedKeychain: KeychainStoring {
        func set(_: Data, account _: String) throws(KeychainError) {
            throw .unexpectedStatus(-25308)
        }

        func get(account _: String) throws(KeychainError) -> Data? {
            throw .unexpectedStatus(-25308)
        }

        func delete(account _: String) throws(KeychainError) {
            throw .unexpectedStatus(-25308)
        }
    }

    private struct Harness {
        let server: RouteStubURLProtocol.Server
        let database: MsgrDatabase
        let running: LiveBackupRunning
        let submissions = Submissions()

        var preferences: PreferencesStore {
            PreferencesStore(database: database)
        }

        func handler(path: BackupPathStatus) -> BackupTaskHandler {
            let submissions = submissions
            return BackupTaskHandler(
                running: running,
                readPath: { path },
                submit: { submissions.record($0) },
                now: { Date(timeIntervalSince1970: TimeInterval(BackupTaskHandlerTests.nowMillis) / 1000) },
                calendar: BackupScheduleTests.utc
            )
        }
    }

    private func makeHarness(
        lastSuccessAgo: Int64? = 21 * 3_600_000,
        tierIntent: BackupTier = .free,
        activeTier: BackupTier? = .free,
        keychain override: (any KeychainStoring)? = nil
    ) throws -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupTaskHandler-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let keychain = InMemoryKeychain()
        let database = try MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName, isDirectory: false), keychain: keychain
        )
        try ConversationStore(database: database).ensureNoteToSelf()
        let keys = try BackupKeys(recoveryKey: PrivacySettingsFixture.recoveryKey)
        try keychain.set(keys.backupId, for: .backupId)
        try keychain.set(keys.authKeyBytes, for: .backupAuthKey)
        try keychain.set(keys.archiveKey, for: .backupArchiveKey)
        let preferences = PreferencesStore(database: database)
        try preferences.writeBackupSetup(StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .free))
        if let lastSuccessAgo {
            try preferences.recordBackupSuccess(at: Self.nowMillis - lastSuccessAgo)
        }
        try preferences.writeBackupSetup(StoredBackupSetup(
            state: lastSuccessAgo == nil ? .pendingFirstBackup : .on, tierIntent: tierIntent, activeTier: activeTier
        ))
        let server = RouteStubURLProtocol.makeServer()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteStubURLProtocol.self]
        let launch = LaunchDatabase { () throws(MsgrStorageError) in database }
        let running = LiveBackupRunning(
            database: launch,
            keychain: override ?? keychain,
            client: server.client,
            transport: URLSessionAttachmentTransport(session: URLSession(configuration: configuration)),
            localAci: Self.localAci,
            workDirectory: root.appendingPathComponent("work", isDirectory: true),
            now: { Self.nowMillis }
        )
        return Harness(server: server, database: database, running: running)
    }

    private func scriptUpload(_ harness: Harness) {
        harness.server.on(
            Self.uploadRoute,
            .json(200, #"{"uploadUrl":"https://\#(harness.server.host)/objects/archive","uploadHeaders":{}}"#)
        )
        harness.server.on(Self.putRoute, RouteResponse(status: 200, body: Data()))
    }

    private func assertResubmittedOnce(_ harness: Harness, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(harness.submissions.all, [BackupSchedule.Request(
            identifier: "app.msgr.backup", earliestBeginDate: Self.nextThreeAM,
            requiresNetworkConnectivity: true, requiresExternalPower: false
        )], file: file, line: line)
    }

    func testWifiAndA21HourOldBackupUploadsOnceThenResubmits() async throws {
        let harness = try makeHarness()
        scriptUpload(harness)

        let outcome = await harness.handler(path: .wifi).handle()

        XCTAssertEqual(outcome, .uploaded(Self.nowMillis))
        XCTAssertTrue(outcome.completedSuccessfully)
        XCTAssertEqual(
            harness.server.requests.map(RouteStubURLProtocol.route(of:)), [Self.uploadRoute, Self.putRoute],
            "exactly one upload"
        )
        XCTAssertEqual(try harness.preferences.readBackupLastSuccess(), Self.nowMillis)
        assertResubmittedOnce(harness)
    }

    func testCellularUploadsNothingAndStillResubmits() async throws {
        for path in [BackupPathStatus.cellular, .constrained, .offline] {
            let harness = try makeHarness()
            scriptUpload(harness)

            let outcome = await harness.handler(path: path).handle()

            XCTAssertEqual(outcome, .deferred(.deferForPath))
            XCTAssertTrue(outcome.completedSuccessfully, "a deferral is not a failure")
            XCTAssertEqual(harness.server.requests.count, 0, "nothing may be uploaded off Wi-Fi")
            XCTAssertEqual(try harness.preferences.readBackupLastSuccess(), Self.nowMillis - 21 * 3_600_000)
            assertResubmittedOnce(harness)
        }
    }

    func testABackupYoungerThan20HoursIsDeferredAndResubmitted() async throws {
        let harness = try makeHarness(lastSuccessAgo: 20 * 3_600_000 - 60000)
        scriptUpload(harness)
        let outcome = await harness.handler(path: .wifi).handle()
        XCTAssertEqual(outcome, .deferred(.deferRecent))
        XCTAssertEqual(harness.server.requests.count, 0)
        assertResubmittedOnce(harness)
    }

    func testAConcurrentBackUpNowAndScheduledRunUploadOnce() async throws {
        let harness = try makeHarness()
        scriptUpload(harness)
        let parked = expectation(description: "the scheduled run's upload-url request is in flight")
        harness.server.hold(Self.uploadRoute) { parked.fulfill() }
        let handler = harness.handler(path: .wifi)
        let scheduled = Task { await handler.handle() }
        await fulfillment(of: [parked], timeout: 10)

        do {
            _ = try await harness.running.runBackup()
            XCTFail("Back up now must not start a second upload while the scheduled one runs")
        } catch {
            XCTAssertEqual(error, .failed)
        }
        harness.server.release(Self.uploadRoute)
        let outcome = await scheduled.value

        XCTAssertEqual(outcome, .uploaded(Self.nowMillis))
        XCTAssertEqual(harness.server.requests(Self.uploadRoute).count, 1)
        XCTAssertEqual(harness.server.requests(Self.putRoute).count, 1)
        assertResubmittedOnce(harness)
    }

    func testAPaidTierWithoutItsProviderIsAFailureNotANoOp() async throws {
        let harness = try makeHarness(tierIntent: .paid, activeTier: nil)
        scriptUpload(harness)
        let outcome = await harness.handler(path: .wifi).handle()
        XCTAssertEqual(outcome, .failed(.paidTierNotActive))
        XCTAssertFalse(outcome.completedSuccessfully)
        XCTAssertEqual(harness.server.requests.count, 0)
        assertResubmittedOnce(harness)
    }

    func testUnreadableKeysAreAFailureNotASuccess() async throws {
        let harness = try makeHarness(keychain: LockedKeychain())
        scriptUpload(harness)
        let outcome = await harness.handler(path: .wifi).handle()
        XCTAssertEqual(outcome, .failed(.keysUnavailable))
        XCTAssertFalse(outcome.completedSuccessfully)
        XCTAssertEqual(harness.server.requests.count, 0)
        XCTAssertEqual(try harness.preferences.readBackupLastSuccess(), Self.nowMillis - 21 * 3_600_000)
        assertResubmittedOnce(harness)
    }

    func testAPaidScheduledRunUploadsItsMediaThroughTheProductionCoordinator() async throws {
        let fixture = try BackupPaidFixture()
        addTeardownBlock { try? FileManager.default.removeItem(at: fixture.root) }
        let database = fixture.database
        let submissions = Submissions()
        let handler = BackupTaskHandler(
            running: LiveBackupRunning(
                database: LaunchDatabase { () throws(MsgrStorageError) in database },
                keychain: fixture.keychain,
                client: fixture.server.client,
                transport: URLSessionAttachmentTransport(session: fixture.server.session),
                localAci: BackupPaidFixture.localAci,
                workDirectory: fixture.root.appendingPathComponent("work"),
                attachments: fixture.attachments
            ),
            readPath: { .wifi },
            submit: { submissions.record($0) }
        )

        let outcome = await handler.handle()

        guard case .uploaded = outcome else { return XCTFail("the paid run did not upload: \(outcome)") }
        XCTAssertEqual(fixture.server.mediaPuts.count, BackupPaidFixture.ids.count, "a paid run includes its media")
        XCTAssertEqual(submissions.all.count, 1)
    }
}
