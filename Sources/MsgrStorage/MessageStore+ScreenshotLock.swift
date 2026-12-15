import Foundation
import GRDB
import LibSignalClient

/// One chat whose lock state this device has not yet told the peer (MSGR-33.16-IOS).
public struct ScreenshotLockReport: Equatable, Sendable {
    /// The direct conversation.
    public let conversationID: String
    /// The peer's aci (lowercased): the only recipient of the report.
    public let peerAci: String
    /// This device's lock state for the chat now: what the report says.
    public let locked: Bool
    /// The timestamp of the last report this device sent for the chat, 0 when none: the next one is later.
    public let lastSentAt: Int64

    public init(conversationID: String, peerAci: String, locked: Bool, lastSentAt: Int64) {
        self.conversationID = conversationID
        self.peerAci = peerAci
        self.locked = locked
        self.lastSentAt = lastSentAt
    }
}

/// Lock feedback of a 1:1 chat (MSGR-33.16-IOS, docs/content-schema.md "Lock feedback").
///
/// Invariants:
/// - This file is the ONLY writer of `screenshot_lock_reports` (the newest report received from each peer DEVICE) and
///   `screenshot_lock_sent` (the last state this device sent per chat).
/// - Per chat and per device the newest `timestamp` wins: an equal or older report changes nothing, so a late
///   `locked: false` cannot undo a newer `locked: true` and one device cannot clear another's.
/// - A report writes no message row, unread count, conversation, request or notification; one from an aci with no
///   conversation here records only its guid.
/// - Only an accepted, unblocked, DIRECT chat is ever reported (never a group, never Note to Self), and a chat with no
///   `screenshot_lock_sent` row counts as last sent "not locked", so the first evaluation after install reports only a
///   chat that is already locked.
/// - A report row is removed only by the conversation's cascade or by `forgetScreenshotLockReport`, when a send learns
///   the device is gone (MSGR-11.268-IOS). Nothing time-based clears it, so a device unlinked while this device never
///   sends to the peer again keeps the banner until the next send.
public extension MessageStore {
    // MARK: - Receive

    /// Applies a peer device's `screenshotLock` inside the envelope's protocol transaction (`context`): records `guid`,
    /// then keeps `(locked, timestamp)` for `deviceId` of the direct conversation with `peerAci` when `timestamp` is
    /// strictly newer than that device's stored one. A duplicate guid is `.duplicate`.
    @discardableResult
    // swiftlint:disable:next function_parameter_count
    func applyScreenshotLockReport(
        peerAci: String,
        deviceId: UInt32,
        locked: Bool,
        timestamp: Int64,
        guid: String,
        receivedAt: Int64,
        context: StoreContext = NullContext()
    ) throws(MsgrStorageError) -> IncomingApplyOutcome {
        do {
            return try database.withProtocolDatabase(context: context) { db in
                try db.execute(
                    sql: "INSERT OR IGNORE INTO processed_envelopes (guid, processed_at) VALUES (?, ?)",
                    arguments: [guid, receivedAt]
                )
                guard db.changesCount > 0 else { return .duplicate }
                guard let aci = UUID(uuidString: peerAci).map({ $0.uuidString.lowercased() }),
                      let conversationID = try Self.directConversation(db, of: aci)
                else { return .screenshotLockApplied }
                try db.execute(
                    sql: """
                    INSERT INTO screenshot_lock_reports (conversation_id, device_id, locked, timestamp)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT (conversation_id, device_id) DO UPDATE
                    SET locked = excluded.locked, timestamp = excluded.timestamp
                    WHERE excluded.timestamp > screenshot_lock_reports.timestamp
                    """,
                    arguments: [conversationID, Int64(deviceId), locked, timestamp]
                )
                return .screenshotLockApplied
            }
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .writeFailed
        }
    }

    /// Drops the stored report of `peerAci`'s device `deviceId` (MSGR-11.268-IOS), so a device that is gone no longer
    /// holds the banner. Called only when the relay reports that device as extra (409) or stale (410) on a send, that
    /// is unlinked or re-registered. A later report from a live device with that id still follows newest-wins. A
    /// non-UUID aci, an aci with no direct conversation and a device with no stored report are no-ops.
    func forgetScreenshotLockReport(peerAci: String, deviceId: UInt32) throws(MsgrStorageError) {
        guard let aci = UUID(uuidString: peerAci).map({ $0.uuidString.lowercased() }) else { return }
        try write { db in
            guard let conversationID = try Self.directConversation(db, of: aci) else { return }
            try db.execute(
                sql: "DELETE FROM screenshot_lock_reports WHERE conversation_id = ? AND device_id = ?",
                arguments: [conversationID, Int64(deviceId)]
            )
        }
    }

    /// Whether any device of `conversationID`'s peer last reported itself locked (false for an unknown conversation).
    /// A report is dropped only by `forgetScreenshotLockReport` (see the file's invariants), never by age.
    func peerReportsScreenshotLock(conversationID: String) throws(MsgrStorageError) -> Bool {
        try read { db in
            try Bool.fetchOne(
                db,
                sql: """
                SELECT EXISTS (
                    SELECT 1 FROM screenshot_lock_reports WHERE conversation_id = ? AND locked = 1
                )
                """,
                arguments: [conversationID]
            ) ?? false
        }
    }

    // MARK: - Send

    /// The chats whose current lock state differs from the last one this device sent (a chat never reported counts as
    /// "not locked"): accepted, unblocked, direct chats only.
    func pendingScreenshotLockReports() throws(MsgrStorageError) -> [ScreenshotLockReport] {
        try read { db in try Self.fetchPendingScreenshotLockReports(db) }
    }

    /// Records that this device sent `locked` for `conversationID` at `timestamp`, only when `timestamp` is newer than
    /// the stored one. Called only after the peer's devices accepted the report.
    func recordScreenshotLockSent(
        conversationID: String,
        locked: Bool,
        timestamp: Int64
    ) throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: """
                INSERT INTO screenshot_lock_sent (conversation_id, locked, timestamp) VALUES (?, ?, ?)
                ON CONFLICT (conversation_id) DO UPDATE SET locked = excluded.locked, timestamp = excluded.timestamp
                WHERE excluded.timestamp > screenshot_lock_sent.timestamp
                """,
                arguments: [conversationID, locked, timestamp]
            )
        }
    }

    /// `pendingScreenshotLockReports()` now and after every committed change to what it reads (a peer's requirement,
    /// the Block screenshots preference, a chat's acceptance or block, a recorded send), duplicates removed. The first
    /// value is the first evaluation after install. The stream ends if a read fails; cancelling its consumer stops it.
    func screenshotLockReportUpdates() -> AsyncStream<[ScreenshotLockReport]> {
        let observation = ValueObservation
            .tracking { db in try Self.fetchPendingScreenshotLockReports(db) }
            .removeDuplicates()
        let queue = database.queue
        let scheduler = observationQueue
        return AsyncStream { continuation in
            let cancellable = observation.start(
                in: queue,
                scheduling: .async(onQueue: scheduler),
                onError: { _ in continuation.finish() },
                onChange: { reports in continuation.yield(reports) }
            )
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }
}

extension MessageStore {
    /// SQL for "some device of the peer of direct conversation `c` last reported itself locked". Reading the table in
    /// the conversation snapshot also makes the live observation track it. Rows of a device the relay reports gone are
    /// removed by `forgetScreenshotLockReport` (MSGR-11.268-IOS); no age cutoff applies here.
    static let peerReportsScreenshotLockSQL = """
    (c.kind = 'direct' AND EXISTS (
        SELECT 1 FROM screenshot_lock_reports r WHERE r.conversation_id = c.id AND r.locked = 1
    ))
    """

    fileprivate static func fetchPendingScreenshotLockReports(_ db: Database) throws -> [ScreenshotLockReport] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT c.id AS id, c.recipient_aci AS aci, \(screenshotLockedSQL) AS locked,
                COALESCE(s.timestamp, 0) AS last_sent_at
            FROM conversations c LEFT JOIN screenshot_lock_sent s ON s.conversation_id = c.id
            WHERE c.kind = 'direct' AND c.request_state = 'accepted' AND c.blocked = 0
                AND c.recipient_aci IS NOT NULL
                AND \(screenshotLockedSQL) <> COALESCE(s.locked, 0)
            ORDER BY c.id
            """
        )
        return rows.map { row in
            ScreenshotLockReport(
                conversationID: row["id"],
                peerAci: row["aci"],
                locked: row["locked"] as Bool? ?? false,
                lastSentAt: row["last_sent_at"]
            )
        }
    }
}
