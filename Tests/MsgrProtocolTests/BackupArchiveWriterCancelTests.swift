import Foundation
@testable import MsgrProtocol
import MsgrStorage
import XCTest

/// MSGR-11.169-IOS: `BackupArchiveWriter`'s `shouldContinue` is asked before the archive and before every message
/// page; the first false ends the write with `.cancelled` and nothing more is read or emitted.
final class BackupArchiveWriterCancelTests: XCTestCase {
    /// Answers true for the first `allowed` asks, false afterwards; counts every ask.
    private final class Budget: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private let allowed: Int

        init(allowed: Int) {
            self.allowed = allowed
        }

        var asks: Int {
            lock.withLock { count }
        }

        func ask() -> Bool {
            lock.withLock {
                count += 1
                return count <= allowed
            }
        }
    }

    private func makeDatabase() throws -> MsgrDatabase {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupArchiveWriterCancel-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try BackupArchiveSeed.database(in: root.appendingPathComponent("db", isDirectory: true))
    }

    func testAFalseAnswerAtAPageBoundaryEndsTheWriteAsCancelled() throws {
        let database = try makeDatabase()
        // The archive's ask, then two message pages of 5; the fourth ask answers false.
        let budget = Budget(allowed: 3)
        let writer = BackupArchiveWriter(
            store: MessageStore(database: database), localAci: BackupArchiveSeed.localAci, pageSize: 5,
            shouldContinue: { budget.ask() }
        )
        var lines: [String] = []

        XCTAssertThrowsError(
            try writer.write(createdAt: BackupArchiveSeed.createdAt, tier: .free) { lines.append($0) }
        ) { error in
            XCTAssertEqual(error as? BackupArchiveError, .cancelled)
        }
        XCTAssertEqual(budget.asks, 4, "the write went on asking after a false answer")
        let messages = lines.filter { $0.hasPrefix(#"{"t":"message""#) }.count
        XCTAssertLessThanOrEqual(messages, 10, "pages were written after the stop")
        XCTAssertLessThan(messages, BackupArchiveSeed.archivedMessages)
    }

    func testAFalseAnswerBeforeTheArchiveEmitsNothing() throws {
        let database = try makeDatabase()
        let budget = Budget(allowed: 0)
        let writer = BackupArchiveWriter(
            store: MessageStore(database: database), localAci: BackupArchiveSeed.localAci,
            shouldContinue: { budget.ask() }
        )
        var lines: [String] = []

        XCTAssertThrowsError(
            try writer.write(createdAt: BackupArchiveSeed.createdAt, tier: .free) { lines.append($0) }
        ) { error in
            XCTAssertEqual(error as? BackupArchiveError, .cancelled)
        }
        XCTAssertEqual(budget.asks, 1)
        XCTAssertTrue(lines.isEmpty, "a cancelled write emitted the header")
    }
}
