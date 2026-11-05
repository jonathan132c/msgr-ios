import Foundation
import GRDB
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-9.4-IOS AC1: a free backup of the seeded store (50 messages, five excluded, two attachment pointers) built
/// through the production path (`BackupArchiveWriter` over the store adapters → gzip → nonce-prefixed chunked AEAD)
/// decrypts to exactly 45 message records and every eligible conversation, reaction and pin; every line passes the
/// strict schema; nothing but the five record kinds is present, and the excluded message's text appears nowhere.
final class BackupArchiveEligibilityTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupArchiveEligibility-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        directory = root
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Builds the seeded store's sealed archive file and returns its bytes.
    private func sealedArchive() throws -> Data {
        let root = try XCTUnwrap(directory)
        let database = try BackupArchiveSeed.database(in: root)
        let destination = root.appendingPathComponent("out/archive", isDirectory: false)
        let size = try BackupArchive.build(
            writer: BackupArchiveWriter(store: MessageStore(database: database), localAci: BackupArchiveSeed.localAci),
            createdAt: BackupArchiveSeed.createdAt,
            tier: .free,
            sealing: BackupArchiveSeed.sealing,
            to: destination
        )
        let object = try Data(contentsOf: destination)
        XCTAssertEqual(Int64(object.count), size)
        return object
    }

    /// An archive's records by kind.
    private struct Sorted {
        var headers = 0
        var conversations: [BackupArchiveRecord.Conversation] = []
        var messages: [BackupArchiveRecord.Message] = []
        var reactions: [BackupArchiveRecord.Reaction] = []
        var pins: [BackupArchiveRecord.Pin] = []

        init(_ records: [BackupArchiveRecord]) {
            for record in records {
                switch record {
                case .header: headers += 1
                case let .conversation(value): conversations.append(value)
                case let .message(value): messages.append(value)
                case let .reaction(value): reactions.append(value)
                case let .pin(value): pins.append(value)
                }
            }
        }
    }

    func testTheSeededStoreArchivesExactlyTheEligibleRecords() throws {
        let object = try sealedArchive()
        XCTAssertEqual(object.prefix(12), BackupArchiveSeed.nonce, "the base nonce is the object's first 12 bytes")

        let lines = try BackupArchive.lines(ofObject: object, key: BackupArchiveSeed.archiveKey)
        let records = try lines.map { line in
            try XCTUnwrap(BackupArchiveRecord(line: line), "a line failed the schema: \(line)")
        }

        XCTAssertEqual(records.first, .header(createdAt: BackupArchiveSeed.createdAt, tier: .free))
        let sorted = Sorted(records)
        XCTAssertEqual(sorted.headers, 1, "exactly one header")
        let conversations = sorted.conversations
        let messages = sorted.messages
        let reactions = sorted.reactions
        let pins = sorted.pins
        XCTAssertEqual(
            1 + conversations.count + messages.count + reactions.count + pins.count,
            records.count,
            "only the five record kinds"
        )

        XCTAssertEqual(messages.count, BackupArchiveSeed.archivedMessages)
        XCTAssertEqual(BackupArchiveSeed.seeded - BackupArchiveSeed.excluded, messages.count)
        XCTAssertEqual(conversations.map(\.id), BackupArchiveSeed.conversations)
        XCTAssertEqual(conversations.map(\.kind), ["direct", "direct", "group", "self"])
        XCTAssertEqual(messages.filter { $0.conversationId == "c-ana" }.count, 26)
        XCTAssertEqual(messages.filter { $0.conversationId == "c-team" }.count, 15)
        XCTAssertEqual(messages.filter { $0.conversationId == ConversationStore.noteToSelfID }.count, 4)
        XCTAssertEqual(messages.filter { $0.conversationId == "c-short" }.count, 0, "the chat timer is under a day")

        let pointers = messages.flatMap(\.attachments)
        XCTAssertEqual(pointers.map(\.attachmentId), BackupArchiveSeed.pointerIDs)
        XCTAssertFalse(pointers.contains(where: \.viewOnce))

        let ana = BackupArchiveSeed.base
        XCTAssertEqual(reactions.map(\.targetTimestamp), [ana, ana + 1000])
        XCTAssertEqual(reactions.map(\.targetAuthorAci), [BackupArchiveSeed.ana, BackupArchiveSeed.localAci])
        XCTAssertEqual(pins.map(\.targetTimestamp), [ana + 2000])
        XCTAssertEqual(pins.map(\.targetAuthorAci), [BackupArchiveSeed.ana])

        let quoted = try XCTUnwrap(messages.first { $0.timestamp == ana + 8000 }?.quote)
        XCTAssertEqual(quoted, .init(timestamp: ana + 5000, authorAci: BackupArchiveSeed.ana, text: ""))
        let kept = try XCTUnwrap(messages.first { $0.timestamp == ana + 3000 }?.quote)
        XCTAssertEqual(kept.text, "Ana says 2", "a quote of an archived message keeps its text")
    }

    func testNoExcludedTextSettingSessionOrPrekeyReachesTheArchive() throws {
        let object = try sealedArchive()
        let plaintext = try GzipStream.decompress(BackupArchive.open(object, key: BackupArchiveSeed.archiveKey))
        let text = try XCTUnwrap(String(data: plaintext, encoding: .utf8))
        XCTAssertFalse(text.contains(BackupArchiveSeed.secret), "an excluded message's text leaked")
        XCTAssertFalse(text.contains("brief 6"))
        XCTAssertFalse(text.contains("gone soon"))
        for word in ["read_receipts", "registration_lock", "session", "prekey", "pre_key", "identity", "dbKey"] {
            XCTAssertFalse(text.lowercased().contains(word.lowercased()), "\(word) reached the archive")
        }
        XCTAssertNil(object.range(of: Data(BackupArchiveSeed.secret.utf8)), "the sealed bytes are not plaintext")
    }

    func testATamperedObjectFailsAuthenticationDistinctFromAnUnreadableStore() throws {
        var object = try sealedArchive()
        object[object.count - 3] ^= 0x01
        XCTAssertThrowsError(try BackupArchive.lines(ofObject: object, key: BackupArchiveSeed.archiveKey)) { error in
            XCTAssertEqual(error as? AttachmentCipherError, .authenticationFailed)
        }

        let root = try XCTUnwrap(directory)
        // An unreadable store: a table the conversation read joins is gone (a damaged database).
        let database = try BackupArchiveSeed.database(in: root.appendingPathComponent("damaged", isDirectory: true))
        try database.queue.write { db in try db.execute(sql: "DROP TABLE group_members; DROP TABLE groups") }
        XCTAssertThrowsError(try BackupArchive.build(
            writer: BackupArchiveWriter(store: MessageStore(database: database), localAci: BackupArchiveSeed.localAci),
            createdAt: 1,
            tier: .free,
            sealing: BackupArchiveSeed.sealing,
            to: root.appendingPathComponent("unreadable/archive", isDirectory: false)
        )) { error in
            XCTAssertEqual(error as? BackupArchiveError, .storeUnreadable)
        }
    }
}
