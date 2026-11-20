import Foundation
import GRDB
import MsgrAPI
import MsgrProtocol
@testable import MsgrStorage
import XCTest

@MainActor
final class BackupPaidPagingTests: XCTestCase {
    private func fixture() throws -> BackupPaidFixture {
        let fixture = try BackupPaidFixture()
        let root = fixture.root
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return fixture
    }

    func testPaidPointerAndAccountingReadsAreBatchedPerPage() async throws {
        let fixture = try fixture()
        let store = MessageStore(database: fixture.database)
        let repeatedMessages = 60
        // Duplicate references have no source of their own. Even before accounting exists, the first page must
        // upload each object once and reuse it within the page and across the 100-file inventory boundary.
        for index in 0 ..< repeatedMessages {
            try store.insertOutgoingAttachment(
                conversationID: ConversationStore.noteToSelfID, body: nil,
                attachments: [1, 0].map { offset in
                    NewAttachment(
                        remoteID: BackupPaidFixture.ids[offset], contentType: "application/octet-stream",
                        size: Int64(BackupPaidFixture.plaintexts[offset].count), digest: Data(count: 32), state: .stored
                    )
                }, timestamp: Int64(10 + index)
            )
        }
        try await fixture.runner().run()
        XCTAssertEqual(fixture.server.mediaPuts.count, 2)

        let pageSize = BackupArchiveWriter.defaultPageSize
        for pageCount in 1 ... 3 {
            if pageCount > 1 {
                for index in 0 ..< pageSize {
                    try store.insertOutgoing(
                        conversationID: ConversationStore.noteToSelfID, body: "text only", quote: nil,
                        timestamp: Int64(pageCount * pageSize + index)
                    )
                }
            }
            let reads = try await mediaReadsDuringRun(fixture)
            XCTAssertEqual(
                reads, 3 + pageCount,
                "three inventory reads (including EOF) plus one pointer/accounting read per archive page"
            )
            XCTAssertEqual(fixture.server.mediaPuts.count, 2, "unchanged objects must remain reusable")
            let archive = try XCTUnwrap(fixture.server.uploaded["/archive"])
            let messages = try BackupArchive.lines(ofObject: archive, key: fixture.keys.archiveKey)
                .compactMap { line -> BackupArchiveRecord.Message? in
                    guard case let .message(message) = BackupArchiveRecord(line: line) else { return nil }
                    return message
                }
            XCTAssertEqual(messages.count, 2 + repeatedMessages + (pageCount - 1) * pageSize)
            XCTAssertEqual(messages.flatMap(\.attachments).count, 2 + repeatedMessages * 2)
            for message in messages where message.timestamp >= 10 && message.timestamp < Int64(10 + repeatedMessages) {
                XCTAssertEqual(
                    message.attachments.map(\.attachmentId), [BackupPaidFixture.ids[1], BackupPaidFixture.ids[0]]
                )
            }
            XCTAssertTrue(messages.filter { $0.body == "text only" }.allSatisfy(\.attachments.isEmpty))
        }
    }

    func testPaidPageRejectsMissingAndMismatchedCompletions() throws {
        let fixture = try fixture()
        let store = BackupMediaStore(database: fixture.database)
        let ids = try store.eligible().map(\.messageID)
        let keys = fixture.keys
        let provider = BackupPaidMediaProvider(
            database: fixture.database, attachments: fixture.attachments, client: fixture.server.client,
            transport: URLSessionAttachmentTransport(session: fixture.server.session)
        )
        let writer = BackupArchiveWriter(
            store: MessageStore(database: fixture.database), localAci: BackupPaidFixture.localAci, pageSize: 1,
            attachmentResolver: { try provider.pointers(messageIDs: $0, keys: keys) }
        )
        for (index, id) in BackupPaidFixture.ids.enumerated() {
            let length = Int64(BackupPaidFixture.plaintexts[index].count) + (index == 0 ? 0 : 1)
            try store.record(BackupMediaCompletion(
                nonce: Data(count: 12), digest: Data(count: 32), sealedLength: length + 28,
                plaintextLength: length, completedAt: 42
            ), backupID: keys.backupId, attachmentID: id)
            // First the second completion is absent, then it exists with the wrong length. Neither may vanish
            // through the join, or fall back to the archive's ordinary relay pointers.
            XCTAssertThrowsError(try provider.pointers(messageIDs: ids, keys: keys)) {
                XCTAssertEqual($0 as? BackupPaidMediaFailure, .accountingFailed)
            }
            XCTAssertThrowsError(try writer.write(createdAt: 42, tier: .paid) { _ in }) {
                XCTAssertEqual($0 as? BackupArchiveError, .storeUnreadable)
            }
        }
    }

    private func mediaReadsDuringRun(_ fixture: BackupPaidFixture) async throws -> Int {
        let recorder = PaidMediaReadRecorder()
        fixture.database.queue.inDatabase { db in
            db.trace { event in
                if case let .statement(statement) = event {
                    recorder.record(statement.sql)
                }
            }
        }
        defer { fixture.database.queue.inDatabase { db in db.trace(nil) } }
        try await fixture.runner().run()
        return recorder.count
    }
}

/// Counts real inventory and completion SELECTs, including the former per-message/per-attachment reads.
private final class PaidMediaReadRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0

    var count: Int {
        lock.withLock { reads }
    }

    func record(_ sql: String) {
        let statement = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        let readsMedia = statement.contains("FROM attachments a") || statement.contains("FROM backup_media_uploads")
        if statement.hasPrefix("SELECT"), readsMedia {
            lock.withLock { reads += 1 }
        }
    }
}
