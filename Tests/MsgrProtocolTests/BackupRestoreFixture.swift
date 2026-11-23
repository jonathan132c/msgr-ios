import Foundation
import GRDB
import MsgrAPI
import MsgrCore
import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// One restored attachment row with its message's body, as the restore suites measure it.
struct RestoredAttachmentRow: Equatable, Sendable {
    let state: String
    let body: String?
    let file: AttachmentLocalFile?

    /// Every attachment row of `database`, oldest message first (read synchronously on the queue).
    static func all(_ database: MsgrDatabase) throws -> [RestoredAttachmentRow] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: """
            SELECT a.local_file, a.file_key, a.file_nonce, a.state, m.body FROM attachments a
            JOIN messages m ON m.id = a.message_id ORDER BY m.timestamp, a.position
            """).map { row in
                let file: AttachmentLocalFile? = if let id: String = row["local_file"] {
                    AttachmentLocalFile(fileID: id, key: row["file_key"], nonce: row["file_nonce"])
                } else {
                    nil
                }
                return RestoredAttachmentRow(state: row["state"], body: row["body"], file: file)
            }
        }
    }
}

/// Shared pieces of the MSGR-9.6-IOS restore suites: the contract's vector recovery key (bytes 0x00…0x27, whose
/// archive key is `BackupArchiveSeed.archiveKey`), fresh encrypted stores, archives sealed by the PRODUCTION path
/// (`BackupArchive.build` over the seeded store, or `BackupArchive.seal` of gzipped lines) and a logical dump of every
/// table, so "imports nothing" is a row-for-row comparison.
enum BackupRestoreFixture {
    static var vectorKey: RecoveryKey {
        guard let key = RecoveryKey(bytes: Data((0 ..< 40).map(UInt8.init))) else { preconditionFailure("vector key") }
        return key
    }

    static var otherKey: RecoveryKey {
        guard let key = RecoveryKey(bytes: Data((0 ..< 40).map { UInt8(200 - $0) })) else {
            preconditionFailure("other key")
        }
        return key
    }

    static var repository: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func fixture(_ name: String) -> URL {
        repository.appendingPathComponent("Tests/Fixtures/\(name)", isDirectory: false)
    }

    /// A temporary directory removed after the test.
    static func directory(_ test: XCTestCase) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupRestore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    /// A fresh encrypted store in `directory`.
    static func database(in directory: URL) throws -> MsgrDatabase {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
    }

    /// The seeded store's archive, sealed by the production pipeline under the vector archive key.
    static func seedArchive(in directory: URL, tier: BackupTier = .free) throws -> (object: Data, lines: String) {
        let database = try BackupArchiveSeed.database(in: directory.appendingPathComponent("seed"))
        let writer = BackupArchiveWriter(store: MessageStore(database: database), localAci: BackupArchiveSeed.localAci)
        var lines = ""
        try writer.write(createdAt: BackupArchiveSeed.createdAt, tier: tier) { lines += $0 }
        let file = directory.appendingPathComponent("seed-archive")
        _ = try BackupArchive.build(
            writer: writer, createdAt: BackupArchiveSeed.createdAt, tier: tier, sealing: BackupArchiveSeed.sealing,
            to: file
        )
        return try (Data(contentsOf: file), lines)
    }

    /// `lines` (each without its newline) gzipped and sealed as an uploaded object under `key`.
    static func seal(_ lines: [String], key: Data = BackupArchiveSeed.archiveKey) throws -> Data {
        let plaintext = Data((lines.joined(separator: "\n") + "\n").utf8)
        return try BackupArchive.seal(GzipStream.compress(plaintext), key: key, nonce: AttachmentCipher.generateNonce())
    }

    /// Messages in `multiChunkLines`.
    static let multiChunkMessages = 450

    /// An archive whose gzip spans at least three 1 MiB chunks: random, incompressible 10 KiB message bodies.
    static func multiChunkLines() -> [String] {
        var lines = [
            BackupArchiveRecord.header(createdAt: 1_760_000_000_000, tier: .free).line,
            BackupArchiveRecord.conversation(.init(
                id: "c1", kind: "direct", peerAci: BackupArchiveSeed.ana, groupId: nil, title: "Ana", pinned: false,
                muted: false, timerSeconds: 0
            )).line,
        ]
        for index in 0 ..< multiChunkMessages {
            let body = (0 ..< 10240).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement() ?? "a" }
            lines.append(BackupArchiveRecord.message(.init(
                conversationId: "c1", senderAci: BackupArchiveSeed.ana, timestamp: 1_700_000_000_000 + Int64(index),
                body: String(body), quote: nil, status: "read", expireTimerSeconds: nil, attachments: []
            )).line)
        }
        return lines
    }

    /// The sealed chunk boundaries of an object: (offset, length) after the 12-byte nonce.
    static func chunks(of object: Data) -> [(offset: Int, length: Int)] {
        var result: [(Int, Int)] = []
        var offset = AttachmentCipher.nonceSize
        while offset < object.count {
            let length = min(AttachmentCipher.sealedChunkSize, object.count - offset)
            result.append((offset, length))
            offset += length
        }
        return result
    }

    /// Every user table's rows, in a stable order: what "the store is logically unchanged" compares.
    static func dump(_ database: MsgrDatabase) throws -> [String: [String]] {
        try database.queue.read { db in
            let tables = try String.fetchAll(
                db,
                sql: """
                SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
                    AND name NOT LIKE 'grdb_%' ORDER BY name
                """
            )
            var dump: [String: [String]] = [:]
            for table in tables {
                dump[table] = try Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\"").map(\.description).sorted()
            }
            return dump
        }
    }

    /// The protocol material a restore must never write.
    static func protocolRowCount(_ database: MsgrDatabase) throws -> Int {
        try database.queue.read { db in
            try ["sessions", "pre_keys", "signed_pre_keys", "kyber_pre_keys", "identity_keys"].reduce(0) {
                try $0 + (Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($1)") ?? 0)
            }
        }
    }

    /// A store holding something already: what a failed restore must leave exactly as it was.
    static func preexisting(in directory: URL) throws -> MsgrDatabase {
        let database = try database(in: directory)
        let conversations = ConversationStore(database: database)
        try conversations.ensureNoteToSelf()
        try conversations.insertConversation(NewConversation(
            id: "c-existing", kind: .direct, title: "Existing", recipientAci: BackupArchiveSeed.cy, timerSeconds: 0
        ))
        try conversations.insertMessage(NewMessage(
            id: "existing-1", conversationID: "c-existing", timestamp: 1_600_000_000_000, body: "already here",
            senderAci: BackupArchiveSeed.cy, direction: .incoming, status: .read
        ))
        return database
    }

    /// The restorer over `server`, with its work directory under `directory`.
    static func restorer(
        _ database: MsgrDatabase,
        server: BackupRestoreStub.Server,
        directory: URL,
        attachments: EncryptedAttachmentStore? = nil,
        relayClient: MsgrClient? = nil
    ) -> BackupRestorer {
        BackupRestorer(
            database: database,
            client: server.client,
            transport: server.transport,
            attachments: attachments ?? EncryptedAttachmentStore(root: directory.appendingPathComponent("attachments")),
            relayClient: relayClient,
            workDirectory: directory.appendingPathComponent("work")
        )
    }

    /// The re-archived lines of `database` (the archive writer reading the restored store back).
    static func archivedLines(_ database: MsgrDatabase, tier: BackupTier = .free) throws -> String {
        var lines = ""
        try BackupArchiveWriter(store: MessageStore(database: database), localAci: BackupArchiveSeed.localAci)
            .write(createdAt: BackupArchiveSeed.createdAt, tier: tier) { lines += $0 }
        return lines
    }
}
