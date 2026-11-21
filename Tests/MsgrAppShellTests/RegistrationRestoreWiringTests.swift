import CryptoKit
import Foundation
import GRDB
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-9.6-IOS AC3 / AC4 / AC6 through the PRODUCTION registration restore path: `AppEnvironment
/// .makeRegistrationRestore` → `LiveBackupRestoring` → `BackupRestorer`, over a stub that verifies every X-Backup
/// signature itself.
///
/// - The committed Android-shape fixture, with the key typed as 16 mixed-case groups with stray spaces (and a refused
///   character), restores conversations, messages, reactions, pins and the pointer; info and the archive download were
///   signed; nothing of the
///   protocol material exists; and registration continues with the registered credential (the shell then installs the
///   prekey setup, which makes this device's keys new).
/// - A wrong key shows the wrong-key failure, imports nothing and does not continue registration.
/// - A paid archive and its media made by the production coordinator (`makeBackupRunning`, which always installs the
///   paid provider) come back byte for byte through the same restore factory.
/// - A FREE archive made by the same production coordinator restores its rows through `makeBackupRestoring`, and its
///   media pass fetches the relay-held pointer with the factory's device credential and marks the expired one failed.
@MainActor
final class RegistrationRestoreWiringTests: XCTestCase {
    private static let localAci = "7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d"
    private static let credential = DeviceCredential(aci: localAci, deviceId: 1, password: "restored")
    private static var vectorKey: RecoveryKey {
        guard let key = RecoveryKey(bytes: Data((0 ..< 40).map(UInt8.init))) else { preconditionFailure("vector") }
        return key
    }

    private static func fixture(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name)")
    }

    private struct Rig {
        let database: MsgrDatabase
        let environment: AppEnvironment
        let files: EncryptedAttachmentStore
    }

    private func rig(
        _ server: BackupRestoreStub.Server,
        keychain: InMemoryKeychain = InMemoryKeychain()
    ) throws -> Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("restore-wiring-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let database = try MsgrDatabase.open(at: root.appendingPathComponent(MsgrDatabase.fileName), keychain: keychain)
        let launch = LaunchDatabase { () throws(MsgrStorageError) in database }
        let files = EncryptedAttachmentStore(root: root.appendingPathComponent("attachments"))
        var environment = AppEnvironment(
            baseURL: server.baseURL, keychain: keychain, database: launch,
            preferences: PrivacyPreferencesCache(database: launch),
            profiles: ProfileHub(database: launch, baseURL: server.baseURL),
            attachmentStore: files, attachmentTransport: server.transport
        )
        environment.backupAPI = server.client
        return Rig(database: database, environment: environment, files: files)
    }

    private func count(_ database: MsgrDatabase, _ table: String) throws -> Int {
        try database.queue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 }
    }

    /// The vector key's 16 groups, typed in mixed case with stray spaces; group 0 first gets a refused `l`.
    private func type(_ key: RecoveryKey, into model: RegistrationRestoreModel) {
        model.setGroup(0, "l")
        XCTAssertEqual(model.groups[0], "", "a character outside the alphabet must be refused")
        for (index, group) in key.groups.enumerated() {
            let typed = index.isMultiple(of: 2) ? group.uppercased() : " " + group + " "
            model.setGroup(index, typed)
            XCTAssertEqual(model.focusedGroup, min(index + 1, 15), "a full group must move focus on")
        }
    }

    func testTheAndroidFixtureRestoresThroughTheRegistrationPathAndRegistrationContinues() async throws {
        let server = BackupRestoreStub.Server()
        try server.register(keys: BackupKeys(recoveryKey: Self.vectorKey))
        try server.store("/archive", Data(contentsOf: Self.fixture("backup-archive-android-v1.bin")))
        let rig = try rig(server)
        var continued: [DeviceCredential] = []
        let model = rig.environment.makeRegistrationRestore(credential: Self.credential) { continued.append($0) }
        model.chooseRestore()
        type(Self.vectorKey, into: model)
        XCTAssertTrue(model.canRestore)

        await model.restore()

        XCTAssertNil(model.failure)
        XCTAssertEqual(model.phase, .restored)
        XCTAssertEqual(model.groups, Array(repeating: "", count: 16), "the typed key must not outlive the restore")
        XCTAssertEqual(server.verifiedSignedRequests, ["GET /v1/backups/info", "GET /archive"])
        XCTAssertEqual(try Self.androidRows(rig.database), [
            "conversation:c1", "conversation:g1", "group:g1>g1", "muted:g1",
            "message:incoming:", "message:outgoing:Yes, reading it now.",
            "reaction:👍", "pin:c1", "pointer:5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c:pending",
        ])
        for table in ["sessions", "pre_keys", "signed_pre_keys", "kyber_pre_keys", "identity_keys"] {
            XCTAssertEqual(try count(rig.database, table), 0, "\(table) must be made new, never restored")
        }
        XCTAssertTrue(continued.isEmpty, "registration continues only when the user does")
        model.continueAfterRestore()
        model.continueAfterRestore()
        XCTAssertEqual(continued, [Self.credential], "registration must continue exactly once")
    }

    func testAWrongKeySaysSoImportsNothingAndKeepsRegistrationOnTheStep() async throws {
        let server = BackupRestoreStub.Server()
        guard let other = RecoveryKey(bytes: Data((0 ..< 40).map { UInt8(200 - $0) })) else { return XCTFail("key") }
        // The server files the backup under the typed key's id; the archive was sealed under another key.
        try server.register(keys: BackupKeys(recoveryKey: other))
        try server.store("/archive", Data(contentsOf: Self.fixture("backup-archive-android-v1.bin")))
        let rig = try rig(server)
        var continued = false
        let model = rig.environment.makeRegistrationRestore(credential: Self.credential) { _ in continued = true }
        model.chooseRestore()
        type(other, into: model)

        await model.restore()

        XCTAssertEqual(model.failure, .wrongKey)
        XCTAssertEqual(
            try RegistrationRestorePresenter.message(XCTUnwrap(model.failure)),
            "That key doesn't open a backup"
        )
        XCTAssertEqual(model.phase, .entering)
        XCTAssertFalse(continued)
        XCTAssertEqual(try count(rig.database, "messages"), 0)
        XCTAssertEqual(try count(rig.database, "conversations"), 0)
    }

    func testSkipContinuesRegistrationWithoutAnyRequest() throws {
        let server = BackupRestoreStub.Server()
        let rig = try rig(server)
        var continued: [DeviceCredential] = []
        let model = rig.environment.makeRegistrationRestore(credential: Self.credential) { continued.append($0) }
        model.skip()
        XCTAssertEqual(continued, [Self.credential])
        XCTAssertTrue(server.requests.isEmpty)
    }

    /// A paste spreads over the empty groups; a character inserted into a full group never overwrites the next one.
    func testAPastedKeySpreadsOverTheGroupsButAnInsertionNeverOverwritesTheNext() throws {
        let rig = try rig(BackupRestoreStub.Server())
        let model = rig.environment.makeRegistrationRestore(credential: Self.credential) { _ in }
        model.chooseRestore()
        model.setGroup(0, Self.vectorKey.grouped.uppercased())
        XCTAssertEqual(model.groups, Self.vectorKey.groups)
        XCTAssertEqual(model.key, Self.vectorKey)
        let groups = Self.vectorKey.groups
        model.setGroup(3, "a" + groups[3])
        XCTAssertEqual(model.groups[3], String(("a" + groups[3]).prefix(4)))
        XCTAssertEqual(Array(model.groups[4...]), Array(groups[4...]), "a following group was overwritten")
    }

    func testThePaidCoordinatorsBackupRestoresItsMediaThroughTheRegistrationFactory() async throws {
        let server = BackupRestoreStub.Server()
        let keys = try BackupKeys(recoveryKey: Self.vectorKey)
        server.register(keys: keys)
        let sourceKeychain = InMemoryKeychain()
        let source = try rig(server, keychain: sourceKeychain)
        let plaintexts = [Data("restored-paid-first".utf8), Data([9, 8, 7, 0, 255])]
        let ids = ["5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c", "6c1f5d2b-3a4e-4f7b-8c9d-8e2f1a3b4c5d"]
        try ConversationStore(database: source.database).ensureNoteToSelf()
        for (index, id) in ids.enumerated() {
            try MessageStore(database: source.database).insertOutgoingAttachment(
                conversationID: ConversationStore.noteToSelfID, body: nil, attachments: [NewAttachment(
                    remoteID: id, contentType: "application/octet-stream", size: Int64(plaintexts[index].count),
                    digest: Data(count: 32), localFile: source.files.storeOutgoing(plaintext: plaintexts[index]),
                    state: .stored
                )], timestamp: 1_700_000_000_000 + Int64(index)
            )
        }
        try sourceKeychain.set(keys.backupId, for: .backupId)
        try sourceKeychain.set(keys.authKeyBytes, for: .backupAuthKey)
        try sourceKeychain.set(keys.archiveKey, for: .backupArchiveKey)
        try PreferencesStore(database: source.database).writeBackupSetup(
            StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .paid, activeTier: .paid)
        )
        _ = try await source.environment.makeBackupRunning(localAci: Self.localAci).runCoordinator()

        let restored = try rig(server)
        let restoring = restored.environment.makeBackupRestoring(credential: Self.credential)
        let pass = try await restoring.restore(Self.vectorKey)
        let media = try XCTUnwrap(pass, "a restore with pointers must hand back its media pass")
        let report = await media.run()
        XCTAssertEqual(report, BackupMediaRestoreReport(restored: 2))
        let files = try Self.storedFiles(restored.database)
        XCTAssertEqual(try files.map { try restored.files.read($0) }, plaintexts)
    }

    func testTheFreeCoordinatorsBackupRestoresItsRowsAndRelayMediaThroughTheRegistrationFactory() async throws {
        let server = BackupRestoreStub.Server()
        let keys = try BackupKeys(recoveryKey: Self.vectorKey)
        server.register(keys: keys)
        // The production relay client is built on the shared session; route it to the stub for this test only.
        URLProtocol.registerClass(BackupRestoreStub.self)
        addTeardownBlock { URLProtocol.unregisterClass(BackupRestoreStub.self) }
        let sourceKeychain = InMemoryKeychain()
        let source = try rig(server, keychain: sourceKeychain)
        let plaintexts = [Data("free-relay-held".utf8), Data("free-relay-expired".utf8)]
        let ids = ["7d2a6e3c-4b5f-4a8c-9d0e-1f2a3b4c5d6e", "8e3b7f4d-5c6a-4b9d-8e1f-2a3b4c5d6e7f"]
        try ConversationStore(database: source.database).ensureNoteToSelf()
        for (index, id) in ids.enumerated() {
            let key = AttachmentCipher.generateKey()
            let nonce = AttachmentCipher.generateNonce()
            let ciphertext = try AttachmentCipher.seal(plaintexts[index], key: key, nonce: nonce)
            if index == 0 {
                server.store("/relay/" + id, ciphertext)
            }
            try MessageStore(database: source.database).insertOutgoingAttachment(
                conversationID: ConversationStore.noteToSelfID, body: "free \(index)", attachments: [NewAttachment(
                    remoteID: id, contentType: "application/octet-stream", size: Int64(plaintexts[index].count),
                    digest: Data(SHA256.hash(data: ciphertext)), transportKey: key, transportNonce: nonce,
                    localFile: source.files.storeOutgoing(plaintext: plaintexts[index]), state: .stored
                )], timestamp: 1_700_000_000_000 + Int64(index)
            )
        }
        try sourceKeychain.set(keys.backupId, for: .backupId)
        try sourceKeychain.set(keys.authKeyBytes, for: .backupAuthKey)
        try sourceKeychain.set(keys.archiveKey, for: .backupArchiveKey)
        try PreferencesStore(database: source.database).writeBackupSetup(
            StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .free, activeTier: .free)
        )
        _ = try await source.environment.makeBackupRunning(localAci: Self.localAci).runCoordinator()
        XCTAssertNotNil(server.object("/archive"), "the free coordinator uploaded no archive")
        XCTAssertNil(server.object("/media/" + ids[0]), "the free tier must upload no media")

        let restored = try rig(server)
        let restoring = restored.environment.makeBackupRestoring(credential: Self.credential)
        let pass = try await restoring.restore(Self.vectorKey)
        XCTAssertEqual(server.verifiedSignedRequests.suffix(2), ["GET /v1/backups/info", "GET /archive"])
        let media = try XCTUnwrap(pass, "a restore with pointers must hand back its media pass")
        XCTAssertEqual(try Self.messageRows(restored.database), ["outgoing:free 0", "outgoing:free 1"])
        for table in ["sessions", "pre_keys", "signed_pre_keys", "kyber_pre_keys", "identity_keys"] {
            XCTAssertEqual(try count(restored.database, table), 0, "\(table) must be made new, never restored")
        }
        let report = await media.run()
        XCTAssertEqual(report, BackupMediaRestoreReport(restored: 1, unavailable: 1))
        let states = try Self.attachmentStates(restored.database)
        XCTAssertEqual(states.map(\.state), ["stored", "failed"], "a relay 404 is unavailable media, never lost text")
        let held = try XCTUnwrap(states.first?.file)
        XCTAssertEqual(try restored.files.read(held), plaintexts[0])
    }

    private nonisolated static func messageRows(_ database: MsgrDatabase) throws -> [String] {
        try database.queue.read { db in
            try String.fetchAll(
                db, sql: "SELECT direction || ':' || COALESCE(body, '') FROM messages ORDER BY timestamp"
            )
        }
    }

    private nonisolated static func attachmentStates(
        _ database: MsgrDatabase
    ) throws -> [(state: String, file: AttachmentLocalFile?)] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: """
            SELECT a.state, a.local_file, a.file_key, a.file_nonce FROM attachments a
            JOIN messages m ON m.id = a.message_id ORDER BY m.timestamp
            """).map { row in
                let fileID: String? = row["local_file"]
                let file = fileID.map {
                    AttachmentLocalFile(fileID: $0, key: row["file_key"], nonce: row["file_nonce"])
                }
                return (row["state"], file)
            }
        }
    }

    private nonisolated static func storedFiles(_ database: MsgrDatabase) throws -> [AttachmentLocalFile] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: """
            SELECT a.local_file, a.file_key, a.file_nonce FROM attachments a JOIN messages m ON m.id = a.message_id
            ORDER BY m.timestamp
            """).map { AttachmentLocalFile(fileID: $0["local_file"], key: $0["file_key"], nonce: $0["file_nonce"]) }
        }
    }

    /// What the Android fixture's restore wrote, read synchronously on the queue.
    private nonisolated static func androidRows(_ database: MsgrDatabase) throws -> [String] {
        try database.queue.read { db in
            var rows = try String.fetchAll(db, sql: "SELECT 'conversation:' || id FROM conversations ORDER BY id")
            rows += try String.fetchAll(db, sql: "SELECT 'group:' || id || '>' || conversation_id FROM groups")
            rows += try String.fetchAll(db, sql: "SELECT 'muted:' || id FROM conversations WHERE muted = 1")
            rows += try String.fetchAll(
                db, sql: "SELECT 'message:' || direction || ':' || COALESCE(body, '') FROM messages"
            ).sorted()
            rows += try String.fetchAll(db, sql: "SELECT 'reaction:' || emoji FROM reactions")
            rows += try String.fetchAll(db, sql: "SELECT 'pin:' || conversation_id FROM pins")
            rows += try String.fetchAll(db, sql: "SELECT 'pointer:' || remote_id || ':' || state FROM attachments")
            return rows
        }
    }
}
