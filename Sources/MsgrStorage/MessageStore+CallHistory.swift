import Foundation
import GRDB
import MsgrCore

/// How one call ended, as call history keeps it (MSGR-8.8-IOS). Mirrors the `call_history.outcome` CHECK (v13).
public enum CallOutcome: String, Equatable, Sendable, CaseIterable {
    /// An incoming call nobody answered here: stale on arrival, or hung up (or timed out) by the caller while it
    /// rang. The only outcome that also inserts a conversation row.
    case missed
    /// The call connected (media flowed) and then ended.
    case completed
    /// An incoming call this side ended while it rang, before accepting it.
    case declined
    /// An outgoing call that never connected: this side gave up, or the peer's side timed out.
    case unanswered
    /// The peer answered the offer with `busy`.
    case busy
    /// The peer connection failed or could not be created.
    case failed
}

/// One call-history record, the format this ticket owns: callId, peer, direction, media kind, times (ms-epoch) and
/// outcome. It holds no SDP, no ICE candidate and no key material — there is no field (and no column) for them.
public struct CallHistoryRecord: Equatable, Sendable {
    public let callId: String
    public let peerAci: String
    public let direction: CallDirection
    public let video: Bool
    public let startedAt: Int64
    public let connectedAt: Int64?
    public let endedAt: Int64?
    public let outcome: CallOutcome

    public init(
        callId: String,
        peerAci: String,
        direction: CallDirection,
        video: Bool,
        startedAt: Int64,
        connectedAt: Int64? = nil,
        endedAt: Int64? = nil,
        outcome: CallOutcome
    ) {
        self.callId = callId
        self.peerAci = peerAci.lowercased()
        self.direction = direction
        self.video = video
        self.startedAt = startedAt
        self.connectedAt = connectedAt
        self.endedAt = endedAt
        self.outcome = outcome
    }
}

/// What one `MessageStore.recordCall` did.
public enum CallHistoryWrite: Equatable, Sendable {
    /// A new history row (and, for a missed call, its conversation row) was written.
    case recorded
    /// A declined row became missed: the caller had hung up while it rang. Its conversation row was inserted.
    case upgradedToMissed
    /// The callId was already recorded; nothing changed (a replayed callId, or `.ended` after `.missed`).
    case duplicate
    /// The peer has no accepted, unblocked direct conversation here, so no call could have rung: nothing written.
    case noConversation
}

/// One Calls-tab row as the screen shows it. Carries no aci: the name is the conversation title (nil when untitled;
/// the screen shows "Unknown").
public struct CallHistoryEntry: Equatable, Sendable, Identifiable {
    /// The callId.
    public let id: String
    public let conversationID: String
    public let title: String?
    public let direction: CallDirection
    public let video: Bool
    public let startedAt: Int64
    public let connectedAt: Int64?
    public let endedAt: Int64?
    public let outcome: CallOutcome
    /// MSGR-33.7-IOS: the peer's published "allows screenshots" flag (`peer_profiles.screenshots_allowed`), read by the
    /// observed query, so the row's warning dot follows it live.
    public let peerScreenshotsAllowed: Bool

    public init(
        id: String,
        conversationID: String,
        title: String?,
        direction: CallDirection,
        video: Bool,
        startedAt: Int64,
        connectedAt: Int64?,
        endedAt: Int64?,
        outcome: CallOutcome,
        peerScreenshotsAllowed: Bool = false
    ) {
        self.peerScreenshotsAllowed = peerScreenshotsAllowed
        self.id = id
        self.conversationID = conversationID
        self.title = title
        self.direction = direction
        self.video = video
        self.startedAt = startedAt
        self.connectedAt = connectedAt
        self.endedAt = endedAt
        self.outcome = outcome
    }
}

/// Call history (MSGR-8.8-IOS) in the encrypted store.
///
/// Invariants:
/// - ONE transaction per call: the `call_history` row and, for a missed call, the conversation's `missedVoiceCall` /
///   `missedVideoCall` system row commit together or not at all.
/// - Dedup by callId: `call_id` is the primary key, and a missed row is inserted only while the history row names none,
///   so replaying a callId adds nothing to either the Calls tab or the conversation; a record from a peer other than
///   the one that callId was recorded for is a duplicate too, so it can never rewrite another peer's call.
/// - Precedence: missed beats declined (the coordinator publishes `.ended` before the `.missed` of a call the caller
///   hung up while it rang); nothing else ever overwrites a recorded call.
/// - Recorded only for a peer with an accepted, unblocked direct conversation — the only peers a call rings from.
/// - Nothing here logs.
public extension MessageStore {
    /// How many rows the Calls tab reads: the newest ones.
    static let callHistoryWindow = 500

    /// The system-row body of a missed call (also what the chat list previews). Never names the peer.
    static func missedCallBody(video: Bool) -> String {
        video ? "Missed video call" : "Missed voice call"
    }

    /// Records `record` (see the type's invariants).
    @discardableResult
    func recordCall(_ record: CallHistoryRecord) throws(MsgrStorageError) -> CallHistoryWrite {
        try write { db in try Self.recordCall(db, record) }
    }

    /// The newest `callHistoryWindow` calls, newest first.
    func callHistory() throws(MsgrStorageError) -> [CallHistoryEntry] {
        try read { db in try Self.fetchCallHistory(db) }
    }

    /// The Calls tab's rows now and after every committed change to call history or a conversation title (GRDB
    /// `ValueObservation`, duplicates removed). Ends with `.readFailed` if a read fails; cancelling the consuming task
    /// stops it.
    func callHistoryUpdates() -> AsyncThrowingStream<[CallHistoryEntry], any Error> {
        let observation = ValueObservation
            .tracking { db in try Self.fetchCallHistory(db) }
            .removeDuplicates()
        let queue = database.queue
        let scheduler = observationQueue
        return AsyncThrowingStream { continuation in
            let cancellable = observation.start(
                in: queue,
                scheduling: .async(onQueue: scheduler),
                onError: { _ in continuation.finish(throwing: MsgrStorageError.readFailed) },
                onChange: { entries in continuation.yield(entries) }
            )
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }
}

extension MessageStore {
    static func recordCall(_ db: Database, _ record: CallHistoryRecord) throws -> CallHistoryWrite {
        guard let conversationID = try String.fetchOne(
            db,
            sql: """
            SELECT id FROM conversations
            WHERE kind = 'direct' AND recipient_aci = ? AND request_state = 'accepted' AND blocked = 0
            """,
            arguments: [record.peerAci]
        ) else { return .noConversation }
        let existing = try Row.fetchOne(
            db,
            sql: "SELECT outcome, peer_aci FROM call_history WHERE call_id = ?",
            arguments: [record.callId]
        )
        let result: CallHistoryWrite
        if let existing {
            let outcome: String = existing["outcome"]
            let recordedPeer: String = existing["peer_aci"]
            // The callId comes from the remote peer's `call` content: another peer replaying it never touches this
            // call (no upgrade, no re-dating, no missed row in its own conversation).
            guard recordedPeer == record.peerAci,
                  record.outcome == .missed,
                  outcome == CallOutcome.declined.rawValue
            else { return .duplicate }
            // The missed record carries the offer's relay timestamp: the call is dated when it was offered.
            try db.execute(
                sql: "UPDATE call_history SET outcome = 'missed', started_at = ? WHERE call_id = ? AND peer_aci = ?",
                arguments: [record.startedAt, record.callId, record.peerAci]
            )
            result = .upgradedToMissed
        } else {
            try insertHistoryRow(db, record: record, conversationID: conversationID)
            result = .recorded
        }
        if record.outcome == .missed {
            try insertMissedRow(db, record: record, conversationID: conversationID)
        }
        return result
    }

    private static func insertHistoryRow(_ db: Database, record: CallHistoryRecord, conversationID: String) throws {
        try db.execute(
            sql: """
            INSERT INTO call_history (
                call_id, peer_aci, conversation_id, direction, video, started_at, connected_at, ended_at, outcome
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            arguments: [
                record.callId,
                record.peerAci,
                conversationID,
                record.direction.rawValue,
                record.video ? 1 : 0,
                record.startedAt,
                record.connectedAt,
                record.endedAt,
                record.outcome.rawValue,
            ]
        )
    }

    /// The conversation's missed-call row, once per callId (only while the history row names none).
    private static func insertMissedRow(_ db: Database, record: CallHistoryRecord, conversationID: String) throws {
        let named = try String.fetchOne(
            db,
            sql: "SELECT message_id FROM call_history WHERE call_id = ?",
            arguments: [record.callId]
        )
        guard named == nil else { return }
        let id = UUID().uuidString.lowercased()
        try insert(
            db,
            NewMessage(
                id: id,
                conversationID: conversationID,
                timestamp: record.startedAt,
                body: missedCallBody(video: record.video),
                kind: .system,
                senderAci: record.peerAci,
                direction: .incoming,
                systemType: record.video ? .missedVideoCall : .missedVoiceCall
            )
        )
        try db.execute(
            sql: "UPDATE call_history SET message_id = ? WHERE call_id = ?",
            arguments: [id, record.callId]
        )
    }

    static func fetchCallHistory(_ db: Database) throws -> [CallHistoryEntry] {
        try Row.fetchAll(
            db,
            sql: """
            SELECT h.call_id, h.conversation_id, c.title, h.direction, h.video, h.started_at, h.connected_at,
                h.ended_at, h.outcome,
                (SELECT p.screenshots_allowed FROM peer_profiles p WHERE p.aci = h.peer_aci) AS peer_screenshots_allowed
            FROM call_history h JOIN conversations c ON c.id = h.conversation_id
            ORDER BY h.started_at DESC, h.rowid DESC
            LIMIT ?
            """,
            arguments: [callHistoryWindow]
        ).map { row in
            guard let direction = CallDirection(rawValue: row["direction"]),
                  let outcome = CallOutcome(rawValue: row["outcome"])
            else { throw MsgrStorageError.corruptRecord }
            return CallHistoryEntry(
                id: row["call_id"],
                conversationID: row["conversation_id"],
                title: row["title"],
                direction: direction,
                video: row["video"],
                startedAt: row["started_at"],
                connectedAt: row["connected_at"],
                endedAt: row["ended_at"],
                outcome: outcome,
                peerScreenshotsAllowed: row["peer_screenshots_allowed"] as Bool? ?? false
            )
        }
    }
}
