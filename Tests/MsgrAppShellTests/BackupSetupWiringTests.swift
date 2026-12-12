import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import MsgrSecurity
@testable import MsgrSettingsFeature
@testable import MsgrStorage
import XCTest

/// MSGR-9.3-IOS AC3/AC6 through the production wiring: the setup flow over `LiveBackupEnrolling` (BackupEnroller, the
/// Keychain seam, the encrypted preferences row) registers the auth key, stores the three derived items and the tier
/// intent, and the Privacy row then reads "Pending first backup"; a refused registration leaves the Keychain empty,
/// the stored state Off and the row Off.
@MainActor
final class BackupSetupWiringTests: XCTestCase {
    private struct Harness {
        let host: String
        let keychain: InMemoryKeychain
        let database: MsgrDatabase
        let enroller: LiveBackupEnrolling
    }

    private func makeHarness(status: Int) throws -> Harness {
        let host = "backup-\(UUID().uuidString.lowercased()).test"
        BackupAuthStub.register(host: host, status: status)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BackupAuthStub.self]
        let keychain = InMemoryKeychain()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("msgr-backup-wiring-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let database = try MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName, isDirectory: false),
            keychain: keychain
        )
        let client = try MsgrClient(
            baseURL: XCTUnwrap(URL(string: "https://\(host)")),
            session: URLSession(configuration: configuration)
        )
        let enroller = LiveBackupEnrolling(
            database: LaunchDatabase { () throws(MsgrStorageError) in database },
            keychain: keychain,
            client: client
        )
        return Harness(host: host, keychain: keychain, database: database, enroller: enroller)
    }

    private func privacyModel() -> PrivacySettingsModel {
        PrivacySettingsModel(
            accountMode: .phone,
            store: MemoryPreferences(),
            registrationLock: NoRegistrationLock(),
            appLock: nil,
            account: AccountSummary(username: nil, linkedDevices: nil, backupState: .off)
        )
    }

    private func runSetup(_ harness: Harness, privacy: PrivacySettingsModel) async -> Bool {
        let model = BackupSetupModel(
            enroller: harness.enroller,
            pasteboard: NullPasteboard(),
            printer: NoRecoveryKeyPrinter(),
            makeKey: { PrivacySettingsFixture.recoveryKey },
            pickGroups: { PrivacySettingsFixture.confirmationGroups },
            onStateChanged: { [weak privacy] state in privacy?.setBackupState(state) }
        )
        model.beginSaveKey()
        model.tier = .paid
        model.acknowledged = true
        model.continueToConfirmation()
        model.confirmationEntries = PrivacySettingsFixture.confirmationGroups.map {
            PrivacySettingsFixture.recoveryKey.groups[$0]
        }
        return await model.confirm()
    }

    private func secureBackupsValue(_ privacy: PrivacySettingsModel) -> String? {
        privacy.sections.flatMap(\.rows).first { $0.kind == .secureBackups }?.valueText
    }

    func testASuccessfulSetupRegistersStoresTheKeysAndReportsPendingFirstBackup() async throws {
        let harness = try makeHarness(status: 204)
        let privacy = privacyModel()

        let succeeded = await runSetup(harness, privacy: privacy)

        XCTAssertTrue(succeeded)
        let requests = BackupAuthStub.requests(host: harness.host)
        XCTAssertEqual(requests.map { "\($0.httpMethod ?? "") \($0.url?.path() ?? "")" }, [
            "PUT /v1/backups/auth", "PUT /v1/backups/tier",
        ])
        XCTAssertNil(requests.first?.value(forHTTPHeaderField: "Authorization"))
        let derived = try BackupKeys(recoveryKey: PrivacySettingsFixture.recoveryKey)
        XCTAssertEqual(try harness.keychain.get(.backupId), derived.backupId)
        XCTAssertEqual(try harness.keychain.get(.backupAuthKey), derived.authKeyBytes)
        XCTAssertEqual(try harness.keychain.get(.backupArchiveKey), derived.archiveKey)
        XCTAssertFalse(harness.keychain.accounts.contains { $0.lowercased().contains("recovery") })
        XCTAssertEqual(
            try PreferencesStore(database: harness.database).readBackupSetup(),
            StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .paid, activeTier: .paid)
        )
        XCTAssertEqual(secureBackupsValue(privacy), "Pending first backup")
    }

    func testARefusedRegistrationLeavesBackupsOffEverywhere() async throws {
        let harness = try makeHarness(status: 409)
        let privacy = privacyModel()
        let keychainBefore = harness.keychain.accounts

        let succeeded = await runSetup(harness, privacy: privacy)

        XCTAssertFalse(succeeded)
        XCTAssertEqual(BackupAuthStub.requests(host: harness.host).count, 1)
        XCTAssertEqual(harness.keychain.accounts, keychainBefore, "no backup item was written")
        XCTAssertEqual(
            try PreferencesStore(database: harness.database).readBackupSetup(),
            StoredBackupSetup(state: .off, tierIntent: nil)
        )
        XCTAssertEqual(secureBackupsValue(privacy), "Off")
    }

    /// The launch read behind the Privacy row: Pending first backup after a setup, Off before one, and Off again when
    /// the Keychain no longer holds the derived keys (a restored database without its ThisDeviceOnly items).
    func testTheLaunchStateIsPendingOnlyWhileTheDerivedKeysAreInTheKeychain() async throws {
        let harness = try makeHarness(status: 204)
        let database = harness.database
        let launch = LaunchDatabase { () throws(MsgrStorageError) in database }
        XCTAssertEqual(AppEnvironment.storedBackupState(database: launch, keychain: harness.keychain), .off)

        let succeeded = await runSetup(harness, privacy: privacyModel())
        XCTAssertTrue(succeeded)
        XCTAssertEqual(
            AppEnvironment.storedBackupState(database: launch, keychain: harness.keychain),
            .pendingFirstBackup
        )

        try harness.keychain.delete(.backupAuthKey)
        XCTAssertEqual(AppEnvironment.storedBackupState(database: launch, keychain: harness.keychain), .off)
    }

    func testReopeningConfiguredBackupsCannotGenerateAnUnrelatedRecoveryKey() async throws {
        let harness = try makeHarness(status: 204)
        let succeeded = await runSetup(harness, privacy: privacyModel())
        XCTAssertTrue(succeeded)
        let database = harness.database
        let launch = LaunchDatabase { () throws(MsgrStorageError) in database }
        let baseURL = harness.enroller.client.baseURL
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let environment = AppEnvironment(
            baseURL: baseURL,
            keychain: harness.keychain,
            database: launch,
            preferences: PrivacyPreferencesCache(database: launch),
            profiles: ProfileHub(
                database: launch,
                baseURL: baseURL
            ),
            attachmentStore: EncryptedAttachmentStore(root: directory),
            attachmentTransport: URLSessionAttachmentTransport()
        )
        for state in [BackupState.pendingFirstBackup, .on] {
            try PreferencesStore(database: database).writeBackupSetup(StoredBackupSetup(
                state: state,
                tierIntent: .paid
            ))
            let privacy = privacyModel()
            let reopened = environment.makeBackupSetup(privacy: privacy)
            reopened.beginSaveKey()
            XCTAssertEqual(reopened.step, .done, "configured backups must show their stored status")
            XCTAssertNil(reopened.recoveryKey, "a new key cannot recover the existing backup")
            XCTAssertFalse(reopened.turnOnEnabled)
            XCTAssertEqual(reopened.configuredState, state)
            if state == .on {
                XCTAssertFalse(BackupSetupPresenter.doneBody(for: state).contains("first backup hasn't run"))
            }
            XCTAssertEqual(secureBackupsValue(privacy), state.displayName)
        }
        XCTAssertEqual(BackupAuthStub.requests(host: harness.host).count, 2)
    }

    private func environment(_ harness: Harness) -> AppEnvironment {
        let database = harness.database
        let launch = LaunchDatabase { () throws(MsgrStorageError) in database }
        let baseURL = harness.enroller.client.baseURL
        return AppEnvironment(
            baseURL: baseURL,
            keychain: harness.keychain,
            database: launch,
            preferences: PrivacyPreferencesCache(database: launch),
            profiles: ProfileHub(
                database: launch,
                baseURL: baseURL
            ),
            attachmentStore: EncryptedAttachmentStore(root: FileManager.default.temporaryDirectory),
            attachmentTransport: URLSessionAttachmentTransport()
        )
    }

    func testAnotherSetupCompletionInvalidatesAnAlreadyDisplayedUnrelatedKey() async throws {
        let harness = try makeHarness(status: 204)
        let privacy = privacyModel()
        let stale = environment(harness).makeBackupSetup(privacy: privacy)
        stale.beginSaveKey()
        XCTAssertNotNil(stale.recoveryKey)
        let succeeded = await runSetup(harness, privacy: privacyModel())
        XCTAssertTrue(succeeded)
        XCTAssertNil(stale.recoveryKey, "a completed setup must invalidate other in-memory keys before any export")
        XCTAssertEqual(stale.step, .done)
        stale.copyKey(); stale.shareToPasswordManager(); stale.printKey()
        XCTAssertFalse(stale.isSharing)
    }

    func testUnreadableConfigurationCannotAuthorizeANewRecoveryKey() throws {
        let harness = try makeHarness(status: 204)
        let valid = environment(harness)
        let unavailable = LaunchDatabase { () throws(MsgrStorageError) -> MsgrDatabase in throw .readFailed }
        let environment = AppEnvironment(
            baseURL: valid.baseURL,
            keychain: valid.keychain,
            database: unavailable,
            preferences: PrivacyPreferencesCache(database: unavailable),
            profiles: ProfileHub(
                database: unavailable,
                baseURL: valid.baseURL
            ),
            attachmentStore: valid.attachmentStore,
            attachmentTransport: valid.attachmentTransport
        )
        let model = environment.makeBackupSetup(privacy: privacyModel())
        model.beginSaveKey()
        XCTAssertNil(model.recoveryKey)
        XCTAssertFalse(model.turnOnEnabled)
        XCTAssertNotNil(model.failure)
    }

    private final class MemoryPreferences: PrivacyPreferencesStoring, @unchecked Sendable {
        private var stored = PrivacyPreferences.defaults

        func load() throws -> PrivacyPreferences {
            stored
        }

        func save(_ preferences: PrivacyPreferences) throws {
            stored = preferences
        }
    }

    private struct NullPasteboard: RecoveryKeyPasteboard {
        func copy(_: String, expiresAfter _: TimeInterval, localOnly _: Bool) {}
    }

    private struct NoRegistrationLock: RegistrationLockSetting {
        func set(pin _: RegistrationLockPin) async throws {}
        func clear() async throws {}
    }
}

/// Answers every request with the status registered for its host and records it (a self-contained stub: the backup
/// wiring needs one route only).
final class BackupAuthStub: URLProtocol {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var statuses: [String: Int] = [:]
    private nonisolated(unsafe) static var recorded: [String: [URLRequest]] = [:]

    static func register(host: String, status: Int) {
        lock.withLock { statuses[host] = status }
    }

    static func requests(host: String) -> [URLRequest] {
        lock.withLock { recorded[host] ?? [] }
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let host = request.url?.host() ?? ""
        let status = Self.lock.withLock {
            Self.recorded[host, default: []].append(request)
            return Self.statuses[host]
        }
        guard let status,
              let url = request.url,
              let response = HTTPURLResponse(
                  url: url, statusCode: url.path().hasSuffix("/tier") && status == 204 ? 200 : status,
                  httpVersion: "HTTP/1.1", headerFields: [:]
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = request.url?.path().hasSuffix("/tier") == true ? #"{"tier":"paid"}"# : "{}"
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
