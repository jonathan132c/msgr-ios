import Foundation
import MsgrAPI
import MsgrCore
import MsgrProtocol
import MsgrSecurity
import MsgrStorage

/// Real encrypted files and SQLCipher database, with derived keys and a signature-verifying HTTP/object stub.
struct BackupPaidFixture: Sendable {
    static let ids = ["5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c", "6c1f5d2b-3a4e-4f7b-8c9d-8e2f1a3b4c5d"]
    static let localAci = "7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d"
    static let plaintexts = [Data("paid-media-first-sentinel-abcdefghijklmnopqrstuvwxyz".utf8), Data([0, 1, 2, 3, 255])]
    let root: URL
    let keychain: InMemoryKeychain
    let database: MsgrDatabase
    let attachments: EncryptedAttachmentStore
    let server: BackupPaidVerifyingStub.Server
    let keys: BackupKeys

    init(configured: Bool = true) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("paid-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        keychain = InMemoryKeychain()
        database = try MsgrDatabase.open(at: root.appendingPathComponent(MsgrDatabase.fileName), keychain: keychain)
        attachments = EncryptedAttachmentStore(root: root.appendingPathComponent("attachments"))
        guard let recoveryKey = RecoveryKey(bytes: Data((0 ..< 40).map(UInt8.init))) else {
            throw BackupKeyError.invalidKey
        }
        keys = try BackupKeys(recoveryKey: recoveryKey)
        server = BackupPaidVerifyingStub.Server()
        try ConversationStore(database: database).ensureNoteToSelf()
        let store = MessageStore(database: database)
        for (index, id) in Self.ids.enumerated() {
            let local = try attachments.storeOutgoing(plaintext: Self.plaintexts[index])
            try store.insertOutgoingAttachment(
                conversationID: ConversationStore.noteToSelfID, body: nil, attachments: [NewAttachment(
                    remoteID: id, contentType: "application/octet-stream", fileName: "proof-\(index).bin",
                    size: Int64(Self.plaintexts[index].count), digest: Data(count: 32), localFile: local, state: .stored
                )], timestamp: Int64(index)
            )
        }
        if configured {
            try keychain.set(keys.backupId, for: .backupId)
            try keychain.set(keys.authKeyBytes, for: .backupAuthKey)
            try keychain.set(keys.archiveKey, for: .backupArchiveKey)
            try PreferencesStore(database: database).writeBackupSetup(
                StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .paid, activeTier: .paid)
            )
            server.register(keys: keys)
        }
    }

    func runner(
        database reopened: MsgrDatabase? = nil,
        attachmentClient: MsgrClient? = nil,
        mediaTransport: (any AttachmentObjectTransport)? = nil
    ) -> BackupRunner {
        let db = reopened ?? database
        let transport = URLSessionAttachmentTransport(session: server.session)
        return BackupRunner(
            database: db, keychain: keychain, client: server.client, transport: transport, localAci: Self.localAci,
            workDirectory: root.appendingPathComponent("work"), paidProvider: BackupPaidMediaProvider(
                database: db, attachments: attachments, client: server.client, attachmentClient: attachmentClient,
                transport: mediaTransport ?? transport
            )
        )
    }
}
