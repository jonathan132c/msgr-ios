import Foundation
import GRDB
import MsgrCore

/// Removes the files of an expired message's attachments (MSGR-5.3-IOS; the live remover is the shell's
/// `EncryptedAttachmentFileRemover`, MSGR-5.5-IOS). Called once per deleted message that had stored files, after the
/// deleting transaction committed, so a failed delete never loses a file whose row survives. The file ids are read
/// inside that transaction, BEFORE the delete: the `attachments` rows naming them go with the message
/// (`ON DELETE CASCADE`). A file that cannot be removed then is no longer in `referencedLocalFileIDs()`, which is
/// how the shell's orphan sweep finds and retries it (MSGR-11.25-IOS).
public protocol AttachmentFileRemoving: Sendable {
    /// Deletes `fileIDs`, the local files `messageID`'s attachments were stored in.
    func removeAttachmentFiles(messageID: String, fileIDs: [String])
}

/// No files to remove: stores that never delete expired messages, and tests that do not exercise attachments.
public struct NoAttachmentFiles: AttachmentFileRemoving {
    public init() {}

    public func removeAttachmentFiles(messageID _: String, fileIDs _: [String]) {}
}

/// Disappearing messages (MSGR-5.3-IOS): the conversation timer, the timer-change system rows, the read-time countdown
/// and the deletion of expired messages.
///
/// Invariants:
/// - `conversations.timer_seconds` NULL is Off; a timer is stored normalized (`DisappearingTimer.normalized`).
/// - A timer change always inserts its system row in the SAME transaction that set the timer, so every device that
///   applied the change also shows it.
/// - `deleteExpired` removes every row whose `expires_at` is at or before `now`, scrubs the quote of every row that
///   quoted one, and only then (after commit) removes their attachment files, whose ids it read before the delete.
///   Nothing here logs a body.
extension MessageStore {
    /// SQL for the timer a NEW conversation starts with: the Privacy screen's default (`preferences`), NULL when Off.
    static let defaultTimerSQL = "(SELECT NULLIF(default_timer_seconds, 0) FROM preferences WHERE id = 1)"

    // MARK: - Timer

    /// `conversationID`'s disappearing-message timer in seconds, or nil when Off. Throws `.conversationNotFound` for an
    /// unknown id.
    public func timerSeconds(conversationID: String) throws(MsgrStorageError) -> Int? {
        let row: Row? = try readRow { db in
            try Row.fetchOne(
                db,
                sql: "SELECT timer_seconds FROM conversations WHERE id = ?",
                arguments: [conversationID]
            )
        }
        guard let row else { throw .conversationNotFound }
        let seconds: Int? = row["timer_seconds"]
        return DisappearingTimer.isOn(seconds) ? seconds : nil
    }

    /// This device changed `conversationID`'s timer to `seconds` (0 = Off) at `timestamp` (ms-epoch): stores it and
    /// inserts the outgoing system row "You set disappearing messages to …" / "You turned off disappearing messages",
    /// in one transaction. Returns the system row's id.
    @discardableResult
    public func setLocalTimer(
        conversationID: String,
        seconds: Int,
        timestamp: Int64
    ) throws(MsgrStorageError) -> String {
        let id = UUID().uuidString.lowercased()
        try writeRow { db in
            guard try Self.conversationExists(db, conversationID) else { throw MsgrStorageError.conversationNotFound }
            try Self.storeTimer(db, conversationID: conversationID, seconds: seconds)
            // MSGR-7.5-IOS: stamped, so an older timer change synced from another own device never undoes this one.
            try AccountStateVersions.accept(
                db,
                key: AccountStateVersions.timerKey(conversationID: conversationID),
                timestamp: timestamp,
                value: String(DisappearingTimer.normalized(seconds))
            )
            try Self.insert(
                db,
                NewMessage(
                    id: id,
                    conversationID: conversationID,
                    timestamp: timestamp,
                    body: DisappearingTimer.localChangeText(seconds: seconds),
                    kind: .system,
                    direction: .outgoing,
                    status: .sent
                )
            )
        }
        return id
    }

    /// Applies the peer's timer change inside `apply`'s transaction: stores the timer on the sender's direct
    /// conversation (created when absent) and inserts "<Name> set disappearing messages to …" — the conversation's
    /// title, or "Unknown" (never an aci or a number).
    static func applyTimerUpdate(
        timestamp: Int64,
        seconds: Int,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        let conversationID = try directConversation(db, creatingFor: source.aci)
        try storeTimer(db, conversationID: conversationID, seconds: seconds)
        let title = try String.fetchOne(
            db,
            sql: "SELECT title FROM conversations WHERE id = ?",
            arguments: [conversationID]
        )
        let name = title.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let id = UUID().uuidString.lowercased()
        try insert(
            db,
            NewMessage(
                id: id,
                conversationID: conversationID,
                timestamp: timestamp,
                body: DisappearingTimer.remoteChangeText(name: name ?? "Unknown", seconds: seconds),
                kind: .system,
                senderAci: source.aci,
                direction: .incoming,
                guid: source.guid
            ),
            senderDeviceId: source.deviceId
        )
        return .timerApplied(messageID: id, conversationID: conversationID)
    }

    // MARK: - Expiry

    /// The earliest `expires_at` of any message, or nil when nothing is counting down: when the expiry job next needs
    /// to run.
    public func nextExpiry() throws(MsgrStorageError) -> Date? {
        let earliest: Int64? = try readRow { db in
            try Int64.fetchOne(db, sql: "SELECT MIN(expires_at) FROM messages WHERE expires_at IS NOT NULL")
        }
        return earliest.map(Self.date)
    }

    /// `nextExpiry()` now and after every committed change to it (GRDB `ValueObservation`, duplicates removed), from
    /// any writer: a send, a read that started a countdown, a sweep. The expiry job arms its timer from this. The
    /// stream ends with `.readFailed` if a read fails; cancelling the consuming task stops it.
    public func nextExpiries() -> AsyncThrowingStream<Date?, any Error> {
        let observation = ValueObservation
            .tracking { db in
                try Int64.fetchOne(db, sql: "SELECT MIN(expires_at) FROM messages WHERE expires_at IS NOT NULL")
            }
            .removeDuplicates()
        let queue = database.queue
        let scheduler = observationQueue
        return AsyncThrowingStream { continuation in
            let cancellable = observation.start(
                in: queue,
                scheduling: .async(onQueue: scheduler),
                onError: { _ in continuation.finish(throwing: MsgrStorageError.readFailed) },
                onChange: { earliest in continuation.yield(earliest.map(Self.date)) }
            )
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }

    /// Deletes every message whose `expires_at` is at or before `now`, scrubs the quote (text, timestamp, author) of
    /// every row in the same conversation that quoted one of them, then removes their attachment files. Returns the
    /// deleted ids, oldest first. The chat list's preview falls back to the newest surviving message on its own.
    @discardableResult
    public func deleteExpired(now: Date) throws(MsgrStorageError) -> [String] {
        let cutoff = Self.milliseconds(now)
        let deleted: (ids: [String], files: [(messageID: String, fileIDs: [String])]) = try writeRow { db in
            let ids = try String.fetchAll(
                db,
                sql: """
                SELECT id FROM messages
                WHERE expires_at IS NOT NULL AND expires_at <= ?
                ORDER BY expires_at, rowid
                """,
                arguments: [cutoff]
            )
            guard !ids.isEmpty else { return ([], []) }
            try Self.scrubQuotesOfExpired(cutoff: cutoff, db: db)
            // Read before the delete: the cascade takes the rows that name the files.
            let files = try Self.localFiles(of: ids, db: db)
            try AccountStateVersions.prune(db, messageIDs: ids)
            try db.execute(
                sql: "DELETE FROM messages WHERE id IN (\(Self.placeholders(ids.count)))",
                arguments: StatementArguments(ids)
            )
            return (ids, files)
        }
        for entry in deleted.files {
            attachmentFiles.removeAttachmentFiles(messageID: entry.messageID, fileIDs: entry.fileIDs)
        }
        return deleted.ids
    }

    /// Every attachment file id a row still names (`attachments.local_file`), lowercased (MSGR-11.25-IOS). The shell's
    /// orphan sweep keeps exactly these: a file `deleteExpired` could not remove after its commit has no row left
    /// naming it, so it is not in this set and the next sweep removes it.
    public func referencedLocalFileIDs() throws(MsgrStorageError) -> Set<String> {
        let ids: [String] = try readRow { db in
            try String.fetchAll(db, sql: "SELECT local_file FROM attachments WHERE local_file IS NOT NULL")
        }
        return Set(ids.map { $0.lowercased() })
    }

    /// The local file ids of `messageIDs`' attachments, grouped per message in `messageIDs` order (messages without a
    /// stored file are left out). Shared with Delete for me and Report (MSGR-5.7-IOS), which delete rows the same way.
    static func localFiles(
        of messageIDs: [String],
        db: Database
    ) throws -> [(messageID: String, fileIDs: [String])] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT message_id, local_file FROM attachments
            WHERE message_id IN (\(placeholders(messageIDs.count))) AND local_file IS NOT NULL
            ORDER BY message_id, position
            """,
            arguments: StatementArguments(messageIDs)
        )
        var byMessage: [String: [String]] = [:]
        for row in rows {
            byMessage[row["message_id"], default: []].append(row["local_file"])
        }
        return messageIDs.compactMap { id in byMessage[id].map { (id, $0) } }
    }

    /// Clears, in ONE statement however many messages expired (MSGR-11.25-IOS), the quote of every row that quotes a
    /// message expiring at or before `cutoff`: another row of the same conversation with the quoted timestamp, whose
    /// quoted author is the expiring message's sender (an incoming one: `COALESCE(sender_aci, recipient_aci)`; a NULL
    /// author never matches) or is not the peer (one this device sent: NULL or any other aci).
    private static func scrubQuotesOfExpired(cutoff: Int64, db: Database) throws {
        try db.execute(
            sql: """
            UPDATE messages SET quote_text = NULL, quote_timestamp = NULL, quote_author_aci = NULL
            WHERE quote_timestamp IS NOT NULL AND EXISTS (
                SELECT 1 FROM messages d JOIN conversations c ON c.id = d.conversation_id
                WHERE d.expires_at IS NOT NULL AND d.expires_at <= ?
                    AND d.conversation_id = messages.conversation_id
                    AND d.id != messages.id
                    AND d.timestamp = messages.quote_timestamp
                    AND CASE d.direction
                        WHEN 'incoming' THEN messages.quote_author_aci = COALESCE(d.sender_aci, c.recipient_aci)
                        ELSE (messages.quote_author_aci IS NULL OR messages.quote_author_aci IS NOT c.recipient_aci)
                    END
            )
            """,
            arguments: [cutoff]
        )
    }

    /// Starts the read-time countdown of `messageIDs` (incoming rows carrying the sender's timer and no expiry yet).
    static func startCountdowns(
        _ db: Database,
        conversationID: String,
        messageIDs: [String],
        readAt: Int64
    ) throws {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT id, expire_timer_seconds FROM messages
            WHERE conversation_id = ? AND direction = 'incoming' AND expires_at IS NULL
                AND expire_timer_seconds IS NOT NULL AND id IN (\(placeholders(messageIDs.count)))
            """,
            arguments: StatementArguments([conversationID] + messageIDs)
        )
        for row in rows {
            let timer: Int? = row["expire_timer_seconds"]
            guard let expiry = ExpiryRule.incomingExpiry(readAt: date(readAt), timerSeconds: timer) else { continue }
            try db.execute(
                sql: "UPDATE messages SET expires_at = ? WHERE id = ?",
                arguments: [milliseconds(expiry), row["id"] as String]
            )
        }
    }

    // MARK: - Helpers

    /// `conversationID`'s timer, or nil when Off or the conversation is unknown.
    static func timerSeconds(_ db: Database, _ conversationID: String) throws -> Int? {
        let seconds = try Int.fetchOne(
            db,
            sql: "SELECT timer_seconds FROM conversations WHERE id = ?",
            arguments: [conversationID]
        )
        return DisappearingTimer.isOn(seconds) ? seconds : nil
    }

    static func storeTimer(_ db: Database, conversationID: String, seconds: Int) throws {
        let value = DisappearingTimer.normalized(seconds)
        try db.execute(
            sql: "UPDATE conversations SET timer_seconds = ? WHERE id = ?",
            arguments: [value > 0 ? value : nil, conversationID]
        )
    }

    /// ms-epoch as a date.
    static func date(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }

    /// A date as ms-epoch (rounded to the nearest millisecond).
    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private func readRow<T>(_ body: (Database) throws -> T) throws(MsgrStorageError) -> T {
        do {
            return try database.queue.read(body)
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .readFailed
        }
    }

    private func writeRow<T>(_ body: (Database) throws -> T) throws(MsgrStorageError) -> T {
        do {
            return try database.queue.write(body)
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .writeFailed
        }
    }
}
