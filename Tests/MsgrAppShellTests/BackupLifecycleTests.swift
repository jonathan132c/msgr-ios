import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import MsgrSecurity
@testable import MsgrSettingsFeature
@testable import MsgrStorage
import XCTest

/// MSGR-9.7-IOS AC3 / AC4 through the production shell wiring: the configured Secure backups screen's Turn off
/// (`makeBackupSetup` → `LiveBackupLifecycle` → `BackupDisabler`) and the Privacy row's `GET /backups/info`
/// (`LiveBackupInfo`), over a real encrypted database, the Keychain seam and a route-stubbed server.
@MainActor
final class BackupLifecycleTests: XCTestCase {
    private static let localAci = "7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d"
    private static let deleteRoute = "DELETE /v1/backups"
    private static let infoRoute = "GET /v1/backups/info"
    /// 2026-10-12 09:00 UTC.
    private nonisolated static let verified = Date(timeIntervalSince1970: 1_791_795_600)

    private struct Harness {
        let server: RouteStubURLProtocol.Server
        let database: MsgrDatabase
        let keychain: InMemoryKeychain
        let environment: AppEnvironment

        var preferences: PreferencesStore {
            PreferencesStore(database: database)
        }

        func storedItems() throws -> [KeychainItem] {
            try BackupEnroller.items.filter { try keychain.get($0) != nil }
        }

        @MainActor
        func privacy(backupState: BackupState = .on, info: (any BackupInfoReading)? = nil) -> PrivacySettingsModel {
            let launch = environment.database
            return PrivacySettingsModel(
                accountMode: .phone,
                store: PrivacyPreferencesCache(database: launch),
                registrationLock: ClientRegistrationLock(client: server.client),
                appLock: nil,
                account: AccountSummary(username: nil, linkedDevices: nil, backupState: backupState),
                backupInfo: info,
                now: { BackupLifecycleTests.verified.addingTimeInterval(2 * 3600 + 59) }
            )
        }
    }

    private func makeHarness() throws -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupLifecycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let keychain = InMemoryKeychain()
        let database = try MsgrDatabase.open(at: root.appendingPathComponent(MsgrDatabase.fileName), keychain: keychain)
        let keys = try BackupKeys(recoveryKey: PrivacySettingsFixture.recoveryKey)
        try keychain.set(keys.backupId, for: .backupId)
        try keychain.set(keys.authKeyBytes, for: .backupAuthKey)
        try keychain.set(keys.archiveKey, for: .backupArchiveKey)
        let preferences = PreferencesStore(database: database)
        try preferences.writeBackupSetup(StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .free))
        try preferences.recordBackupSuccess(at: 1_700_000_000_000)
        try preferences.writeBackupSetup(StoredBackupSetup(state: .on, tierIntent: .free, activeTier: .free))
        let server = RouteStubURLProtocol.makeServer()
        let launch = LaunchDatabase { () throws(MsgrStorageError) in database }
        var environment = AppEnvironment(
            baseURL: server.client.baseURL,
            keychain: keychain,
            database: launch,
            preferences: PrivacyPreferencesCache(database: launch),
            profiles: ProfileHub(database: launch, baseURL: server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(root: root.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
        environment.backupAPI = server.client
        return Harness(server: server, database: database, keychain: keychain, environment: environment)
    }

    func testConfirmedTurnOffDeletesTheBackupThenTheKeysAndThePrivacyRowReadsOff() async throws {
        let harness = try makeHarness()
        harness.server.on(Self.deleteRoute, RouteResponse(status: 204, body: Data()))
        let privacy = harness.privacy()
        let setup = harness.environment.makeBackupSetup(privacy: privacy, localAci: Self.localAci)
        let off = try XCTUnwrap(setup.backupOff)
        XCTAssertTrue(setup.showsTurnOff)

        off.requestTurnOff()
        XCTAssertTrue(off.isConfirming)
        XCTAssertEqual(harness.server.requests.count, 0, "nothing is sent before the confirmation")
        let succeeded = await off.confirmTurnOff()

        XCTAssertTrue(succeeded)
        XCTAssertEqual(harness.server.requests.map(RouteStubURLProtocol.route(of:)), [Self.deleteRoute])
        XCTAssertNil(harness.server.requests.first?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(try harness.storedItems(), [], "the derived keys must be gone")
        XCTAssertEqual(try harness.preferences.readBackupSetup().state, .off)
        XCTAssertEqual(privacy.account.backupState, .off)
        XCTAssertEqual(setup.step, .explain)
        XCTAssertTrue(setup.turnedOff)
        XCTAssertFalse(setup.showsTurnOff)
    }

    func testAFailedDeleteIsReportedAndNothingClaimsTheBackupWasDeleted() async throws {
        let harness = try makeHarness()
        harness.server.on(Self.deleteRoute, .json(503, "{}"))
        let privacy = harness.privacy()
        let setup = harness.environment.makeBackupSetup(privacy: privacy, localAci: Self.localAci)
        let off = try XCTUnwrap(setup.backupOff)

        off.requestTurnOff()
        let succeeded = await off.confirmTurnOff()

        XCTAssertFalse(succeeded)
        XCTAssertEqual(off.failure, .notDeleted)
        let message = BackupSetupPresenter.turnOffFailure(.notDeleted)
        XCTAssertTrue(message.contains("Couldn't delete"))
        XCTAssertFalse(message.contains("was deleted"))
        XCTAssertEqual(try harness.storedItems().count, 3)
        XCTAssertEqual(try harness.preferences.readBackupSetup().state, .on)
        XCTAssertEqual(privacy.account.backupState, .on)
        XCTAssertEqual(setup.step, .done)
        XCTAssertFalse(setup.turnedOff)
        XCTAssertTrue(setup.showsTurnOff, "Turn off can be retried")
    }

    func testThePrivacyRowShowsTheServerVerifiedLastBackup() async throws {
        let harness = try makeHarness()
        harness.server.on(Self.infoRoute, .json(
            200,
            #"{"tier":"free","createdAt":"2026-10-01T08:00:00.000Z","#
                + #""lastUsedAt":"2026-10-12T09:00:00.000Z","archiveBytes":4096,"#
                + #""archiveUpdatedAt":"2026-10-12T09:00:00.000Z","mediaCount":0,"mediaBytes":0}"#
        ))
        let privacy = harness.privacy(info: harness.environment.makeBackupInfo())

        await privacy.refreshBackupInfo()

        let row = privacy.sections.flatMap(\.rows).first { $0.kind == .secureBackups }
        XCTAssertEqual(row?.valueText, "On · last backup 2 hours ago")
        let request = try XCTUnwrap(harness.server.requests(Self.infoRoute).first)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNotNil(request.value(forHTTPHeaderField: BackupHeader.signature))
    }

    func testTheServerTimeNeverTurnsAPendingRowOn() async throws {
        let harness = try makeHarness()
        harness.server.on(Self.infoRoute, .json(
            200,
            #"{"tier":"free","createdAt":"2026-10-01T08:00:00.000Z","#
                + #""lastUsedAt":"2026-10-12T09:00:00.000Z","archiveUpdatedAt":"2026-10-12T09:00:00.000Z","#
                + #""mediaCount":0,"mediaBytes":0}"#
        ))
        let privacy = harness.privacy(backupState: .pendingFirstBackup, info: harness.environment.makeBackupInfo())

        await privacy.refreshBackupInfo()

        let row = privacy.sections.flatMap(\.rows).first { $0.kind == .secureBackups }
        XCTAssertEqual(row?.valueText, "Pending first backup")
        XCTAssertEqual(harness.server.requests.count, 0, "no info request while backups are not On")
    }
}
