import Foundation
import GRDB

/// MSGR-4.21-IOS: which stored messages the Notification Service Extension already announced in a rewritten
/// notification (`v18_extension_notified`), so the app — draining the same mailbox when it next runs — never posts a
/// duplicate banner for one of them. Only the random local message id is kept; nothing here logs.
///
/// MSGR-4.27-IOS widens the set to "this message already had its ONE presentation": the app marks what its own banner
/// (or, while active, its in-app cue) announced too, so the extension's `newestUnannouncedIncomingMessageID` — the
/// message an alert push's extension announces when the app's wake stored it first — never names one twice.
public extension MessageStore {
    /// MSGR-4.27-IOS: a fresh cross-process lock for the final per-message announcement decision. Hold it from the
    /// notified check through posting and marking an app banner, or through the extension's selection and mark /
    /// replacement. The app's preview and profile lookups run before acquiring it; it never covers an envelope or
    /// receipt send.
    func makeNotificationLock() -> CrossProcessLock {
        CrossProcessLock(url: database.notificationLockURL)
    }

    /// Records `messageIDs` as already notified (by the extension, or since MSGR-4.27-IOS by the app), in one
    /// transaction (an id already recorded stays).
    func markExtensionNotified(messageIDs: [String]) throws(MsgrStorageError) {
        guard !messageIDs.isEmpty else { return }
        try write { db in
            for id in messageIDs {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO extension_notified (message_id) VALUES (?)",
                    arguments: [id.lowercased()]
                )
            }
        }
    }

    /// Whether `messageID` was already announced.
    func wasExtensionNotified(messageID: String) throws(MsgrStorageError) -> Bool {
        try read { db in
            try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM extension_notified WHERE message_id = ?)",
                arguments: [messageID.lowercased()]
            ) ?? false
        }
    }

    /// MSGR-11.86-IOS: deletes, in one write, every marker whose message is no longer stored (expired, deleted for me,
    /// reported, or never stored here), so `extension_notified` — which has no timestamp to age rows by — never grows
    /// past the messages it describes. A marker of a stored message is kept, compared case-insensitively as it is
    /// written. The app calls this before its first drain, after the launch expiry purge. The extension marks only
    /// after its message's transaction committed, so a concurrent marker for a stored message is safe: the delete
    /// sees committed message rows in one write transaction of the WAL database the extension shares.
    func pruneExtensionNotified() throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: """
                DELETE FROM extension_notified
                WHERE message_id NOT IN (SELECT lower(id) FROM messages WHERE id IS NOT NULL)
                """
            )
        }
    }

    /// MSGR-4.27-IOS: the newest message a new-message notification would announce that nobody announced yet — an
    /// INCOMING text (attachment messages included) or Undecryptable / Unsupported / Dropped content row, not read,
    /// not in `extension_notified`, whose envelope this device processed at or after `processedSince` (ms-epoch,
    /// `processed_envelopes.processed_at`) — newest by processing time, then rowid. Nil when there is none. The bound
    /// keeps an old, never-marked row (one stored before this ticket) from ever being announced again.
    func newestUnannouncedIncomingMessageID(processedSince: Int64) throws(MsgrStorageError) -> String? {
        try read { db in
            try String.fetchOne(
                db,
                sql: Self.newestUnannouncedIncomingMessageSQL,
                arguments: [processedSince]
            )
        }
    }

    /// MSGR-4.27-IOS: the committed envelope insertion position before an extension drain starts. A rowid boundary
    /// distinguishes new arrivals from older banners even when processing timestamps tie or the clock moves back.
    func notificationProcessingCheckpoint() throws(MsgrStorageError) -> Int64 {
        try read { db in
            try Int64.fetchOne(db, sql: "SELECT COALESCE(MAX(rowid), 0) FROM processed_envelopes") ?? 0
        }
    }

    /// MSGR-4.27-IOS: the newest incoming message committed after this drain's checkpoint, announced / read or not.
    /// Failure cleanup uses this when GET has not returned: the app may already have posted and marked the message.
    /// The primary-key range bounds the scan to arrivals during this run; no historical banner is selected.
    func newestAnnounceableIncomingMessageID(processedAfter checkpoint: Int64) throws(MsgrStorageError) -> String? {
        try read { db in
            try String.fetchOne(
                db,
                sql: """
                SELECT m.id FROM processed_envelopes p
                CROSS JOIN messages m ON m.guid = p.guid
                WHERE p.rowid > ? AND m.direction = 'incoming'
                    AND (m.kind = 'text' OR m.system_type IN ('undecryptable', 'unsupported', 'droppedContent'))
                ORDER BY p.rowid DESC
                LIMIT 1
                """,
                arguments: [checkpoint]
            )
        }
    }

    /// MSGR-4.27-IOS: whether `messageID` is an incoming message a new-message notification announces (the
    /// same content kinds as `newestUnannouncedIncomingMessageID`, including read rows) whose envelope was processed
    /// at or after `processedSince` — announced or not. The extension checks before replacing a delivered app banner.
    /// Read state does not dismiss a banner; it must still be replaced to avoid a duplicate.
    /// An old or unknown row is never re-presented.
    func isRecentAnnounceableIncomingMessage(
        messageID: String,
        processedSince: Int64
    ) throws(MsgrStorageError) -> Bool {
        try read { db in
            try Bool.fetchOne(
                db,
                sql: """
                SELECT EXISTS (
                    SELECT 1 FROM messages m JOIN processed_envelopes p ON p.guid = m.guid
                    WHERE m.id IN (?, ?, ?) AND m.direction = 'incoming'
                        AND p.processed_at >= ?
                        AND (m.kind = 'text' OR m.system_type IN ('undecryptable', 'unsupported', 'droppedContent'))
                )
                """,
                arguments: [messageID, messageID.lowercased(), messageID.uppercased(), processedSince]
            ) ?? false
        }
    }

    /// Re-runs every live observation of this store's database: the extension (another process) may have stored
    /// messages since (`MsgrDatabase.notifyExternalChanges`).
    func notifyExternalChanges() throws(MsgrStorageError) {
        try database.notifyExternalChanges()
    }
}

extension MessageStore {
    /// MSGR-4.27-IOS: start at the indexed processing-time bound, then probe messages by their unique guid. CROSS
    /// JOIN fixes that access order so a large historical messages table cannot become the outer scan. Only recent
    /// envelopes are examined; equal processing times retain the message rowid tie-break.
    static let newestUnannouncedIncomingMessageSQL = """
    SELECT m.id FROM processed_envelopes p INDEXED BY processed_envelopes_processed_at
    CROSS JOIN messages m ON m.guid = p.guid
    WHERE p.processed_at >= ? AND m.direction = 'incoming' AND m.status IS NOT 'read'
        AND (m.kind = 'text' OR m.system_type IN ('undecryptable', 'unsupported', 'droppedContent'))
        AND NOT EXISTS (SELECT 1 FROM extension_notified n WHERE n.message_id = lower(m.id))
    ORDER BY p.processed_at DESC, m.rowid DESC
    LIMIT 1
    """
}
