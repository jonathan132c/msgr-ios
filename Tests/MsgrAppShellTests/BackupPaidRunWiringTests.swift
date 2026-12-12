import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import MsgrSecurity
import MsgrSettingsFeature
import MsgrStorage
import XCTest

@MainActor
final class BackupPaidRunWiringTests: XCTestCase {
    private func environment(_ fixture: BackupPaidFixture) -> AppEnvironment {
        let database = fixture.database
        let launch = LaunchDatabase { () throws(MsgrStorageError) in database }
        let baseURL = fixture.server.client.baseURL
        return AppEnvironment(
            baseURL: baseURL, keychain: fixture.keychain, database: launch,
            preferences: PrivacyPreferencesCache(database: launch),
            profiles: ProfileHub(database: launch, baseURL: baseURL),
            attachmentStore: fixture.attachments,
            attachmentTransport: URLSessionAttachmentTransport(session: fixture.server.session)
        )
    }

    private func privacy(_ environment: AppEnvironment) -> PrivacySettingsModel {
        PrivacySettingsModel(
            accountMode: .phone,
            store: environment.preferences,
            registrationLock: ClientRegistrationLock(client: environment.registrationClient),
            appLock: nil, account: AccountSummary(username: nil, linkedDevices: nil, backupState: .off)
        )
    }

    func testSetupPaidSelectionReachesRegisteredCoordinator() async throws {
        let fixture = try BackupPaidFixture(configured: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let environment = environment(fixture)
        let model = environment.makeBackupSetup(
            privacy: privacy(environment), localAci: BackupPaidFixture.localAci, backupClient: fixture.server.client
        )
        model.beginSaveKey()
        let recoveryKey = try XCTUnwrap(model.recoveryKey)
        let keys = try BackupKeys(recoveryKey: recoveryKey)
        model.tier = .paid
        model.acknowledged = true
        model.continueToConfirmation()
        model.confirmationEntries = model.confirmationIndexes.map { recoveryKey.groups[$0] }
        let enrolled = await model.confirm()
        XCTAssertTrue(enrolled)
        XCTAssertEqual(model.activeTier, .paid)
        let preferences = PreferencesStore(database: fixture.database)
        XCTAssertEqual(try preferences.readBackupSetup().activeTier, .paid)
        XCTAssertEqual(try preferences.readBackupSetup().state, .pendingFirstBackup)
        XCTAssertNil(try preferences.readBackupLastSuccess())
        XCTAssertEqual(fixture.server.requests.map { $0.url?.path() }, ["/v1/backups/auth", "/v1/backups/tier"])
        let running = try XCTUnwrap(model.backupNow)
        let succeeded = await running.backUpNow()
        XCTAssertTrue(succeeded, "production Back up now did not invoke the registered paid provider")
        XCTAssertEqual(fixture.server.mediaPuts.count, 2)
        let archive = try XCTUnwrap(fixture.server.uploaded["/archive"])
        let records = try BackupArchive.lines(ofObject: archive, key: keys.archiveKey)
            .compactMap(BackupArchiveRecord.init(line:))
        XCTAssertEqual(records.first, try .header(createdAt: headerTime(records), tier: .paid))
        XCTAssertEqual(try preferences.readBackupSetup().state, .on)
        XCTAssertNotNil(running.lastSuccess)
        XCTAssertEqual(model.configuredState, .on)
        let pointers = records.flatMap { record -> [ContentDocument.Attachment] in
            if case let .message(message) = record {
                return message.attachments
            }
            return []
        }
        XCTAssertEqual(pointers.count, 2)
        for pointer in pointers {
            let index = try XCTUnwrap(BackupPaidFixture.ids.firstIndex(of: pointer.attachmentId))
            XCTAssertEqual(try BackupPaidMedia.open(
                XCTUnwrap(fixture.server.uploaded["/media/" + pointer.attachmentId]),
                key: pointer.key, nonce: pointer.nonce, digest: pointer.digest
            ), BackupPaidFixture.plaintexts[index])
        }
    }

    private func headerTime(_ records: [BackupArchiveRecord]) throws -> Int64 {
        guard case let .header(time, _) = records.first else { throw BackupRunFailure.archiveFailed }
        return time
    }

    func testIncompatibleCompletionIsNotDisplayedAsSavedMedia() async throws {
        let fixture = try BackupPaidFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try BackupMediaStore(database: fixture.database).record(BackupMediaCompletion(
            nonce: Data(repeating: 0x55, count: 12), digest: Data(count: 32), sealedLength: 100,
            plaintextLength: Int64(BackupPaidFixture.plaintexts[0].count + 1), completedAt: 42
        ), backupID: fixture.keys.backupId, attachmentID: BackupPaidFixture.ids[0])
        let running = environment(fixture).makeBackupNow(
            localAci: BackupPaidFixture.localAci, backupClient: fixture.server.client
        )
        await running.load()
        XCTAssertEqual(running.mediaProgress, BackupMediaProgress(completed: 0, required: 2))
        let succeeded = await running.backUpNow()
        XCTAssertFalse(succeeded)
        XCTAssertEqual(running.mediaProgress, BackupMediaProgress(completed: 0, required: 2))
        XCTAssertNil(running.lastSuccess)
        XCTAssertTrue(fixture.server.requests.isEmpty)
    }

    func testFailedActivationPreservesDisplayedTierAndLastBackupWithoutSubstituteUpload() async throws {
        let fixture = try BackupPaidFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let preferences = PreferencesStore(database: fixture.database)
        try preferences.writeBackupSetup(StoredBackupSetup(state: .on, tierIntent: .free, activeTier: .free))
        try preferences.recordBackupSuccess(at: 42)
        let environment = environment(fixture)
        let model = environment.makeBackupSetup(
            privacy: privacy(environment), localAci: BackupPaidFixture.localAci, backupClient: fixture.server.client
        )
        let running = try XCTUnwrap(model.backupNow)
        await running.load()
        let before = running.lastSuccess
        fixture.server.tier(status: 403)
        model.tier = .paid
        let changed = await model.applyTierSelection()
        XCTAssertFalse(changed)
        XCTAssertEqual(model.tier, .free)
        XCTAssertEqual(model.activeTier, .free)
        XCTAssertEqual(try preferences.readBackupSetup().activeTier, .free)
        XCTAssertEqual(running.lastSuccess, before)
        XCTAssertEqual(try preferences.readBackupLastSuccess(), 42)
        XCTAssertNotNil(model.failure)
        XCTAssertEqual(fixture.server.mediaPuts.count, 0)
        XCTAssertNil(fixture.server.uploaded["/archive"])
    }
}
