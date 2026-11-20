import Foundation
import GRDB

public extension StoryStore {
    /// Local viewed state; no receipts are sent for a story.
    func markViewed(authorAci: String, timestamp: Int64) throws(MsgrStorageError) {
        do {
            try database.queue.write { db in
                try db.execute(
                    sql: "UPDATE stories SET viewed = 1 WHERE authorAci = ? AND timestamp = ?",
                    arguments: [authorAci.lowercased(), timestamp]
                )
            }
        } catch { throw .writeFailed }
    }

    /// Files are deleted only after the row transaction commits. A rollback leaves both intact.
    @discardableResult
    func deleteExpired(now: Int64) throws(MsgrStorageError) -> Int {
        let result: (Int, [String])
        do {
            result = try database.queue.write { db in
                let files = try String.fetchAll(db, sql: """
                SELECT f.fileId FROM story_files f JOIN stories s USING (authorAci, timestamp) WHERE s.expiresAt <= ?
                """, arguments: [now])
                try db.execute(sql: "DELETE FROM stories WHERE expiresAt <= ?", arguments: [now])
                return (db.changesCount, files)
            }
        } catch { throw .writeFailed }
        attachmentFiles.removeAttachmentFiles(messageID: "story", fileIDs: result.1)
        return result.0
    }

    func nextExpiry() throws(MsgrStorageError) -> Int64? {
        try read { try Int64.fetchOne($0, sql: "SELECT MIN(expiresAt) FROM stories") }
    }

    /// All distinct deadlines, so a failed deletion of the oldest cannot prevent later stories expiring on screen.
    func nextExpiries() -> AsyncThrowingStream<[Int64], any Error> {
        let observation = ValueObservation.tracking { db in
            try Int64.fetchAll(db, sql: "SELECT DISTINCT expiresAt FROM stories ORDER BY expiresAt")
        }.removeDuplicates()
        return AsyncThrowingStream { continuation in
            let cancellable = observation.start(
                in: database.queue, scheduling: .async(onQueue: observationQueue),
                onError: { _ in continuation.finish(throwing: MsgrStorageError.readFailed) },
                onChange: { continuation.yield($0) }
            )
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }

    /// The encrypted store generates this file id independently of the remote pointer's attachmentId.
    func associateLocalFile(authorAci: String, timestamp: Int64, fileID: String) throws(MsgrStorageError) {
        guard let file = UUID(uuidString: fileID) else { throw .writeFailed }
        do {
            try database.queue.write { db in
                try db.execute(
                    sql: "INSERT INTO story_files (authorAci, timestamp, fileId) VALUES (?, ?, ?)",
                    arguments: [authorAci.lowercased(), timestamp, file.uuidString.lowercased()]
                )
            }
        } catch { throw .writeFailed }
    }

    func referencedLocalFileIDs() throws(MsgrStorageError) -> Set<String> {
        try Set(read { try String.fetchAll($0, sql: "SELECT fileId FROM story_files") })
    }
}

extension StoryStore {
    /// Used in the preference write, on its existing connection. The caller removes files after commit.
    static func clear(_ db: Database) throws -> [String] {
        let files = try String.fetchAll(db, sql: "SELECT fileId FROM story_files")
        try db.execute(sql: "DELETE FROM stories")
        return files
    }
}
