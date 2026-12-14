import CryptoKit
import Foundation
import GRDB
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-32.14-IOS: a scripted phone for the importer's tests. Archives are built ONLY with the published contract
/// primitives (`HistoryArchiver.partKey`, `AttachmentCipher.seal`, the canonical manifest / index encoders), never with
/// the importer's own code, so a test that passes proves the importer reads the contract, not itself.
enum HistoryImportFixture {
    static let aci = "00000000-0000-4000-8000-000000000001"
    static let peer = "00000000-0000-4000-8000-000000000002"
    static let archiveId = "00000000-0000-4000-8000-0000000000a1"
    static let indexId = "00000000-0000-4000-8000-0000000000b1"
    static let createdAt: Int64 = 1_800_000_000_000
    static let day: Int64 = 86_400_000
    static let archiveKey = Data(repeating: 0x44, count: 32)
    static let binding = HistoryTransferEnvelope.Binding(aci: aci, deviceId: 2, linkCode: "L")
    /// Unique long markers a leak could not be mistaken for anything else.
    static let bodyMarker = "MSGR3214-PLAINTEXT-BODY-\(UUID().uuidString)"
    static let titleMarker = "MSGR3214-PLAINTEXT-TITLE-\(UUID().uuidString)"
    static let mediaMarker = Data(("MSGR3214-PLAINTEXT-MEDIA-" + UUID().uuidString).utf8)
        + Data(repeating: 0x5A, count: 4096)

    static func partId(_ index: UInt32) -> String {
        String(format: "00000000-0000-4000-8000-0000000000c%x", Int(index))
    }

    enum Tamper {
        case none
        /// A ciphertext byte flipped AFTER its digest went into the index: a transport failure.
        case flipWithoutDigest(UInt32)
        /// A ciphertext byte flipped and the digest recomputed: tampering the digest cannot see.
        case flipWithDigest(UInt32)
    }

    /// One phone's archive: its parts by relay id and the decision that names it.
    struct Archive {
        let decision: HistoryImportDecision
        let parts: [String: Data]
        let manifest: HistoryArchiveManifest
    }

    /// The default manifest: one direct chat, an incoming text, an outgoing text with one media entry (part 1).
    static func manifest(
        conversations: [HistoryArchiveManifest.Conversation]? = nil,
        messages: [HistoryArchiveManifest.Message]? = nil,
        media: [HistoryArchiveManifest.Media]? = nil,
        mediaCutoff: Int64? = nil,
        archiveId: String = HistoryImportFixture.archiveId,
        manifestAci: String = HistoryImportFixture.aci,
        deviceId: Int = 2
    ) -> HistoryArchiveManifest {
        HistoryArchiveManifest(
            archiveId: archiveId,
            aci: manifestAci,
            deviceId: deviceId,
            createdAt: createdAt,
            mediaCutoff: mediaCutoff ?? HistoryTransferRules.mediaCutoff(linkSessionStart: createdAt),
            conversations: conversations ?? [.init(id: "c1", kind: "direct", title: titleMarker, peerAci: peer)],
            messages: messages ?? [
                .init(
                    id: "m1", conversationId: "c1", timestamp: createdAt - 5 * day, direction: "incoming",
                    senderAci: peer, body: bodyMarker
                ),
                .init(
                    id: "m2", conversationId: "c1", timestamp: createdAt - 4 * day, direction: "outgoing",
                    senderAci: nil, body: "outgoing " + bodyMarker
                ),
            ],
            media: media ?? [
                .init(
                    part: 1, messageId: "m2", position: 0, contentType: "image/jpeg", fileName: nil, size: 3,
                    durationMs: nil
                ),
            ]
        )
    }

    /// A message with one media entry per part, timestamps as given (the window tests).
    static func mediaMessage(_ id: String, at timestamp: Int64) -> HistoryArchiveManifest.Message {
        .init(
            id: id, conversationId: "c1", timestamp: timestamp, direction: "incoming", senderAci: peer,
            body: "text of \(id)"
        )
    }

    static func mediaEntry(part: UInt32, message: String) -> HistoryArchiveManifest.Media {
        .init(
            part: part, messageId: message, position: 0, contentType: "image/jpeg", fileName: nil, size: 4,
            durationMs: nil
        )
    }

    /// Builds the archive for `manifest`; `plaintexts[i]` is media part `i`'s plaintext (default 0x010203).
    static func archive(
        _ manifest: HistoryArchiveManifest,
        plaintexts: [UInt32: Data] = [:],
        tamper: Tamper = .none
    ) throws -> Archive {
        var ciphertexts: [UInt32: Data] = [:]
        ciphertexts[0] = try seal(manifest.encoded(), index: 0)
        for entry in manifest.media {
            ciphertexts[entry.part] = try seal(plaintexts[entry.part] ?? Data([1, 2, 3]), index: entry.part)
        }
        var digests = ciphertexts.mapValues { Data(SHA256.hash(data: $0)) }
        switch tamper {
        case .none:
            break
        case let .flipWithoutDigest(part):
            ciphertexts[part]?[0] ^= 0xFF
        case let .flipWithDigest(part):
            if var flipped = ciphertexts[part] {
                flipped[flipped.count - 1] ^= 0xFF
                ciphertexts[part] = flipped
                digests[part] = Data(SHA256.hash(data: flipped))
            }
        }
        let index = HistoryArchiveIndex(
            archiveId: manifest.archiveId,
            parts: ciphertexts.keys.sorted().map { part in
                .init(
                    index: part, attachmentId: partId(part), size: Int64(ciphertexts[part]?.count ?? 0),
                    digest: digests[part] ?? Data()
                )
            }
        )
        let indexCiphertext = try seal(index.encoded(), index: HistoryArchiver.indexPart)
        var parts = Dictionary(uniqueKeysWithValues: ciphertexts.map { (partId($0.key), $0.value) })
        parts[indexId] = indexCiphertext
        return Archive(
            decision: HistoryImportDecision(
                binding: binding, archiveId: manifest.archiveId, indexAttachmentId: indexId,
                indexDigest: Data(SHA256.hash(data: indexCiphertext)), expiresAt: manifest.expiresAt
            ),
            parts: parts,
            manifest: manifest
        )
    }

    private static func seal(_ plaintext: Data, index: UInt32) throws -> Data {
        try AttachmentCipher.seal(
            plaintext, key: HistoryArchiver.partKey(archiveKey: archiveKey, index: index),
            nonce: HistoryArchiver.partNonce
        )
    }
}

/// The relay as the importer sees it: serves ciphertext by id, records every request, and can fail chosen ids.
final class SpyHistoryFetcher: HistoryArchiveFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [String: Data]
    private var failing: Set<String> = []
    private var asked: [String] = []
    private var written: [URL] = []

    init(_ parts: [String: Data]) {
        self.parts = parts
    }

    var requested: [String] {
        lock.withLock { asked }
    }

    var downloadedFiles: [URL] {
        lock.withLock { written }
    }

    func fail(_ id: String) {
        lock.withLock { _ = failing.insert(id) }
    }

    func download(attachmentId: String) async throws(HistoryFetchFailure) -> URL {
        let data: Data? = lock.withLock {
            asked.append(attachmentId)
            return failing.contains(attachmentId) ? nil : parts[attachmentId]
        }
        guard let data else { throw HistoryFetchFailure() }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-fetch-\(UUID().uuidString.lowercased())")
        do {
            try data.write(to: url)
        } catch {
            throw HistoryFetchFailure()
        }
        lock.withLock { written.append(url) }
        return url
    }
}

/// A throwaway encrypted database (with the `initial-state` marker unless asked not to), an attachment store and the
/// importer over them.
final class HistoryImportEnvironment {
    let directory: URL
    let database: MsgrDatabase
    let attachments: EncryptedAttachmentStore
    let store: HistoryImportStore

    init(initialState: Bool = true) throws {
        directory = try ProtocolFixture.tempDirectory()
        database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        attachments = EncryptedAttachmentStore(root: directory.appendingPathComponent("attachments"))
        store = HistoryImportStore(database: database)
        if initialState {
            try database.queue.write { db in
                try db.execute(
                    sql: "INSERT INTO account_state_versions (key, timestamp, value) VALUES ('initial-state', 1, 's')"
                )
            }
        }
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }

    func importer(
        _ fetcher: any HistoryArchiveFetching,
        now: @escaping @Sendable () -> Int64 = { HistoryImportFixture.createdAt + 1000 },
        linkStartedAt: Int64 = HistoryImportFixture.createdAt
    ) -> HistoryImporter {
        HistoryImporter(
            fetcher: fetcher, attachments: attachments, store: store, now: now, linkStartedAt: linkStartedAt
        )
    }

    func count(_ sql: String) throws -> Int {
        try database.queue.read { db in try Int.fetchOne(db, sql: sql) ?? 0 }
    }

    /// Files directly in the attachment root (sealed files only).
    func sealedFiles() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: attachments.root.path)) ?? []
        return names.filter { attachments.url(for: $0) != nil }.sorted()
    }

    /// One stored attachment row as the tests read it.
    struct StoredAttachment {
        let contentType: String
        let state: String
        let file: AttachmentLocalFile
    }

    /// The one stored attachment row, if any.
    func storedAttachment() throws -> StoredAttachment? {
        try database.queue.read { db in
            try Row.fetchOne(
                db, sql: "SELECT content_type, state, local_file, file_key, file_nonce FROM attachments"
            ).map { row in
                StoredAttachment(
                    contentType: row["content_type"], state: row["state"],
                    file: AttachmentLocalFile(fileID: row["local_file"], key: row["file_key"], nonce: row["file_nonce"])
                )
            }
        }
    }

    /// The `history-import` marker's value (the archive id), if written.
    func importMarker() throws -> String? {
        try database.queue.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM account_state_versions WHERE key = 'history-import'")
        }
    }

    func body(ofMessageAt timestamp: Int64) throws -> String? {
        try database.queue.read { db in
            try String.fetchOne(db, sql: "SELECT body FROM messages WHERE timestamp = ?", arguments: [timestamp])
        }
    }
}
