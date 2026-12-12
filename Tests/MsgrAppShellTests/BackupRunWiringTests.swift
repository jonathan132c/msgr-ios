import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import MsgrSecurity
@testable import MsgrSettingsFeature
@testable import MsgrStorage
import XCTest

/// MSGR-9.4-IOS AC3 / AC5 through the production wiring: Back up now's `LiveBackupRunning` over the real encrypted
/// database (migrated to head), the Keychain seam holding the derived keys, an unauthenticated client and the
/// URLSession object transport, all against a route-stubbed server. A success records its time (and On) only after
/// the PUT; a refused request or a failed PUT surfaces an error and leaves the PRIOR last success unchanged; a paid
/// intent sends nothing; the run's protected temp directory is empty afterwards in every case.
@MainActor
final class BackupRunWiringTests: XCTestCase {
    private static let localAci = "7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d"
    private static let prior: Int64 = 1_700_000_000_000
    private nonisolated static let now: Int64 = 1_760_000_000_000
    private static let uploadRoute = "POST /v1/backups/upload-url"
    private static let putRoute = "PUT /objects/archive"

    private struct Harness {
        let server: RouteStubURLProtocol.Server
        let database: MsgrDatabase
        let work: URL
        let running: LiveBackupRunning

        var preferences: PreferencesStore {
            PreferencesStore(database: database)
        }

        func leftovers() throws -> [String] {
            guard FileManager.default.fileExists(atPath: work.path) else { return [] }
            return try FileManager.default.contentsOfDirectory(atPath: work.path)
        }
    }

    private func makeHarness(tier: BackupTier = .free) throws -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupRunWiring-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let keychain = InMemoryKeychain()
        let database = try MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName, isDirectory: false),
            keychain: keychain
        )
        let conversations = ConversationStore(database: database)
        try conversations.insertConversation(NewConversation(
            id: "c1", kind: .direct, title: "Ana", recipientAci: "2a1f6c0e-8d4b-4c3a-9e7f-5b6a1d2c3e4f", timerSeconds: 0
        ))
        try conversations.insertMessage(NewMessage(
            id: "m1",
            conversationID: "c1",
            timestamp: 1000,
            body: "hello",
            senderAci: "2a1f6c0e-8d4b-4c3a-9e7f-5b6a1d2c3e4f"
        ))
        let keys = try BackupKeys(recoveryKey: PrivacySettingsFixture.recoveryKey)
        try keychain.set(keys.backupId, for: .backupId)
        try keychain.set(keys.authKeyBytes, for: .backupAuthKey)
        try keychain.set(keys.archiveKey, for: .backupArchiveKey)
        let preferences = PreferencesStore(database: database)
        // A non-nil prior success, then the state this test starts from.
        try preferences.writeBackupSetup(StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .free))
        try preferences.recordBackupSuccess(at: Self.prior)
        try preferences.writeBackupSetup(StoredBackupSetup(
            state: .pendingFirstBackup, tierIntent: tier, activeTier: tier == .free ? .free : nil
        ))

        let server = RouteStubURLProtocol.makeServer()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteStubURLProtocol.self]
        let work = root.appendingPathComponent("work", isDirectory: true)
        let launch = LaunchDatabase { () throws(MsgrStorageError) in database }
        let running = LiveBackupRunning(
            database: launch,
            keychain: keychain,
            client: server.client,
            transport: URLSessionAttachmentTransport(session: URLSession(configuration: configuration)),
            localAci: Self.localAci,
            workDirectory: work,
            now: { Self.now }
        )
        return Harness(server: server, database: database, work: work, running: running)
    }

    private func scriptUploadURL(_ harness: Harness) {
        harness.server.on(
            Self.uploadRoute,
            .json(200, #"{"uploadUrl":"https://\#(harness.server.host)/objects/archive","uploadHeaders":{}}"#)
        )
    }

    func testASuccessfulUploadRecordsItsTimeAndCleansUp() async throws {
        let harness = try makeHarness()
        scriptUploadURL(harness)
        harness.server.on(Self.putRoute, RouteResponse(status: 200, body: Data()))
        let before = await harness.running.lastSuccess()
        XCTAssertEqual(before, LiveBackupRunning.date(Self.prior))

        let recorded = try await harness.running.runBackup()

        XCTAssertEqual(recorded, LiveBackupRunning.date(Self.now))
        XCTAssertEqual(
            harness.server.requests.map(RouteStubURLProtocol.route(of:)),
            [Self.uploadRoute, Self.putRoute],
            "one signed request, one PUT of the archive, nothing else"
        )
        XCTAssertTrue(harness.server.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        let put = try XCTUnwrap(harness.server.requests(Self.putRoute).first)
        XCTAssertGreaterThan(put.httpBody?.count ?? 0, 12, "the PUT carried the sealed archive")
        XCTAssertEqual(try harness.preferences.readBackupLastSuccess(), Self.now)
        XCTAssertEqual(try harness.preferences.readBackupSetup().state, .on)
        let after = await harness.running.lastSuccess()
        XCTAssertEqual(after, LiveBackupRunning.date(Self.now))
        XCTAssertEqual(try harness.leftovers(), [], "the protected temp files were not cleaned")
    }

    func testARefusedRequestOrAFailedPutReportsTheErrorAndKeepsThePriorSuccess() async throws {
        let refused = try makeHarness()
        refused.server.on(Self.uploadRoute, .json(500, "{}"))
        do {
            _ = try await refused.running.runBackup()
            XCTFail("a refused upload-url must fail")
        } catch {
            XCTAssertEqual(error, .failed)
        }
        XCTAssertEqual(try refused.preferences.readBackupLastSuccess(), Self.prior)
        XCTAssertEqual(try refused.preferences.readBackupSetup().state, .pendingFirstBackup)
        XCTAssertEqual(try refused.leftovers(), [])

        let dropped = try makeHarness()
        scriptUploadURL(dropped)
        dropped.server.on(Self.putRoute, RouteResponse(status: 503, body: Data()))
        do {
            _ = try await dropped.running.runBackup()
            XCTFail("a failed PUT must fail")
        } catch {
            XCTAssertEqual(error, .failed)
        }
        XCTAssertEqual(dropped.server.requests(Self.putRoute).count, 1)
        XCTAssertEqual(try dropped.preferences.readBackupLastSuccess(), Self.prior, "recorded before the upload")
        XCTAssertEqual(try dropped.preferences.readBackupSetup().state, .pendingFirstBackup)
        XCTAssertEqual(try dropped.leftovers(), [])
    }

    func testAPaidIntentSendsNothingAndRecordsNothing() async throws {
        let harness = try makeHarness(tier: .paid)
        scriptUploadURL(harness)
        do {
            _ = try await harness.running.runBackup()
            XCTFail("a paid intent must not upload")
        } catch {
            XCTAssertEqual(error, .paidTierNotActive)
        }
        XCTAssertEqual(harness.server.requests.count, 0)
        XCTAssertEqual(try harness.preferences.readBackupLastSuccess(), Self.prior)
        XCTAssertEqual(try harness.leftovers(), [])
    }

    func testTheConfiguredScreenGetsBackUpNowOnlyForARegisteredAccount() throws {
        let harness = try makeHarness()
        let database = harness.database
        let launch = LaunchDatabase { () throws(MsgrStorageError) in database }
        let baseURL = harness.server.client.baseURL
        let environment = AppEnvironment(
            baseURL: baseURL,
            keychain: InMemoryKeychain(),
            database: launch,
            preferences: PrivacyPreferencesCache(database: launch),
            profiles: ProfileHub(database: launch, baseURL: baseURL),
            attachmentStore: EncryptedAttachmentStore(root: harness.work),
            attachmentTransport: URLSessionAttachmentTransport()
        )
        let privacy = PrivacySettingsModel(
            accountMode: .phone,
            store: PrivacyPreferencesCache(database: launch),
            registrationLock: ClientRegistrationLock(client: harness.server.client),
            appLock: nil,
            account: AccountSummary(username: nil, linkedDevices: nil, backupState: .off)
        )
        XCTAssertNotNil(environment.makeBackupSetup(privacy: privacy, localAci: Self.localAci).backupNow)
        XCTAssertNil(environment.makeBackupSetup(privacy: privacy).backupNow)
    }
}
