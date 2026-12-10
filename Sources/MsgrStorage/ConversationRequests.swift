import Foundation
import GRDB
import LibSignalClient

/// Whether this device may tell a conversation's peer anything about it (MSGR-5.7-IOS): no delivery or read receipt
/// and no typing indicator goes to a pending message request or to a blocked peer.
public struct ConversationAccess: Equatable, Sendable {
    public let requestState: ConversationRequestState
    public let isBlocked: Bool

    public init(requestState: ConversationRequestState, isBlocked: Bool) {
        self.requestState = requestState
        self.isBlocked = isBlocked
    }

    /// True only for an accepted, unblocked conversation.
    public var allowsReceiptsAndTyping: Bool {
        requestState == .accepted && !isBlocked
    }
}

/// A direct conversation's id and title, without its peer's aci (MSGR-8.3-IOS).
public struct DirectConversationSummary: Equatable, Sendable {
    public let id: String
    public let title: String?

    public init(id: String, title: String?) {
        self.id = id
        self.title = title
    }
}

/// The message-request and block reads the protocol layer needs (MSGR-5.7-IOS).
public extension MessageStore {
    /// `conversationID`'s request state and block flag. Throws `.conversationNotFound` for an unknown id.
    func access(conversationID: String) throws(MsgrStorageError) -> ConversationAccess {
        let row = try read { db in
            try Row.fetchOne(
                db,
                sql: "SELECT request_state, blocked FROM conversations WHERE id = ?",
                arguments: [conversationID]
            )
        }
        guard let row else { throw .conversationNotFound }
        guard let state = ConversationRequestState(rawValue: row["request_state"]) else { throw .corruptRecord }
        return ConversationAccess(requestState: state, isBlocked: row["blocked"])
    }

    /// The request state and block flag of `aci`'s direct conversation (any case), nil when there is none.
    /// MSGR-8.3-IOS: a call is placed to, and rings from, only a peer whose conversation is accepted and unblocked.
    func access(aci: String) throws(MsgrStorageError) -> ConversationAccess? {
        let row = try read { db in
            try Row.fetchOne(
                db,
                sql: """
                SELECT request_state, blocked FROM conversations WHERE kind = 'direct' AND recipient_aci = ?
                """,
                arguments: [aci.lowercased()]
            )
        }
        guard let row else { return nil }
        guard let state = ConversationRequestState(rawValue: row["request_state"]) else { throw .corruptRecord }
        return ConversationAccess(requestState: state, isBlocked: row["blocked"])
    }

    /// `aci`'s direct conversation id and display title (MSGR-8.3-IOS: the call screen's peer name and tint), nil when
    /// there is no conversation. A nil title means the caller shows "Unknown" — never the aci.
    func directConversationSummary(aci: String) throws(MsgrStorageError) -> DirectConversationSummary? {
        let row = try read { db in
            try Row.fetchOne(
                db,
                sql: "SELECT id, title FROM conversations WHERE kind = 'direct' AND recipient_aci = ?",
                arguments: [aci.lowercased()]
            )
        }
        guard let row else { return nil }
        return DirectConversationSummary(id: row["id"], title: row["title"])
    }

    /// Whether `aci` (any case) is blocked here: its direct conversation carries the block flag. Inside an envelope's
    /// protocol transaction pass its `context`, so the read reuses that connection instead of re-entering the queue.
    func isBlocked(aci: String, context: StoreContext = NullContext()) throws(MsgrStorageError) -> Bool {
        do {
            return try database.withProtocolDatabase(context: context) { db in
                try Bool.fetchOne(
                    db,
                    sql: """
                    SELECT EXISTS (
                        SELECT 1 FROM conversations WHERE kind = 'direct' AND recipient_aci = ? AND blocked = 1
                    )
                    """,
                    arguments: [aci.lowercased()]
                ) ?? false
            }
        } catch {
            throw .readFailed
        }
    }

    /// Every incoming text in `conversationID` whose delivery receipt was never submitted (status NULL), oldest first:
    /// what Accept owes the sender. Derived from the rows, so a receipt is never held anywhere else and is sent once
    /// (`markIncomingDelivered` moves the row on).
    func undeliveredIncoming(conversationID: String) throws(MsgrStorageError) -> [UnreadIncoming] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT m.id, COALESCE(m.sender_aci, c.recipient_aci) AS sender, m.timestamp
                FROM messages m JOIN conversations c ON c.id = m.conversation_id
                WHERE m.conversation_id = ? AND m.direction = 'incoming' AND m.kind = 'text' AND m.status IS NULL
                ORDER BY m.timestamp, m.rowid
                """,
                arguments: [conversationID]
            ).compactMap { row in
                guard let sender: String = row["sender"] else { return nil }
                return UnreadIncoming(id: row["id"], senderAci: sender, timestamp: row["timestamp"])
            }
        }
    }
}

/// Message requests, blocks and reports on the chat-list side (MSGR-5.7-IOS).
///
/// Invariants: pending requests are listed only by `requests` / `pendingRequests` (never in `chatList`), and a blocked
/// request is in neither; Accept moves a request into the list; the block flag is independent of the request state, so
/// Unblock puts a chat back exactly where it was; a report blocks, deletes the conversation's messages (their
/// reactions, edits and pins cascade) and records `{aci, reported_at}` here only.
public extension ConversationStore {
    /// The pending, unblocked message requests, newest first, read once.
    func pendingRequests() throws(MsgrStorageError) -> [ChatListEntry] {
        do {
            let avatars = database.peerAvatars
            return try database.queue.read { db in try Self.fetchRequests(db, avatars: avatars) }
        } catch {
            throw .readFailed
        }
    }

    /// The pending requests now and after every committed change (GRDB `ValueObservation`, duplicates removed). The
    /// stream ends with `.readFailed` if a read fails; cancelling the consuming task stops it.
    func requests() -> AsyncThrowingStream<[ChatListEntry], any Error> {
        let avatars = database.peerAvatars
        let observation = ValueObservation
            .tracking { db in try Self.fetchRequests(db, avatars: avatars) }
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

    /// Accept: the request joins the chat list. Throws `.conversationNotFound` for an unknown id.
    func acceptRequest(conversationID: String) throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: "UPDATE conversations SET request_state = 'accepted' WHERE id = ?",
                arguments: [conversationID]
            )
            guard db.changesCount == 1 else { throw MsgrStorageError.conversationNotFound }
        }
    }

    /// Sets or clears the block flag of `conversationID`. Throws `.conversationNotFound` for an unknown id.
    /// MSGR-7.5-IOS: the change is stamped at `timestamp` (ms-epoch; now when nil) for the peer's `block:` key, so an
    /// older block change synced from another own device never undoes it.
    func setBlocked(_ blocked: Bool, conversationID: String, at timestamp: Int64? = nil) throws(MsgrStorageError) {
        let stamp = timestamp ?? Self.milliseconds(Date())
        try write { db in
            try db.execute(
                sql: "UPDATE conversations SET blocked = ? WHERE id = ?",
                arguments: [blocked, conversationID]
            )
            guard db.changesCount == 1 else { throw MsgrStorageError.conversationNotFound }
            if let aci = try String.fetchOne(
                db,
                sql: "SELECT recipient_aci FROM conversations WHERE id = ? AND kind = 'direct'",
                arguments: [conversationID]
            ) {
                try AccountStateVersions.accept(
                    db,
                    key: AccountStateVersions.blockKey(aci: aci),
                    timestamp: stamp,
                    value: blocked ? "1" : "0"
                )
            }
        }
    }

    /// Report, in ONE transaction: blocks the direct conversation, deletes its messages and records the peer's aci
    /// with `reportedAt` (ms-epoch) in `reports`. Nothing leaves the device from here. Throws `.conversationNotFound`
    /// for an unknown or peer-less conversation. The deleted messages' stored attachment files (MSGR-5.5-IOS) are read
    /// before the delete and removed through `attachmentFiles` only after the transaction committed.
    func report(
        conversationID: String,
        reportedAt: Int64,
        attachmentFiles: any AttachmentFileRemoving = NoAttachmentFiles()
    ) throws(MsgrStorageError) {
        let files: [(messageID: String, fileIDs: [String])] = try write { db in
            guard let aci = try String.fetchOne(
                db,
                sql: "SELECT recipient_aci FROM conversations WHERE id = ? AND kind = 'direct'",
                arguments: [conversationID]
            ) else { throw MsgrStorageError.conversationNotFound }
            try db.execute(sql: "UPDATE conversations SET blocked = 1, unread_count = 0 WHERE id = ?", arguments: [
                conversationID,
            ])
            let files = try Self.localFiles(conversationID: conversationID, db: db)
            try AccountStateVersions.prune(db, conversationID: conversationID)
            try db.execute(sql: "DELETE FROM messages WHERE conversation_id = ?", arguments: [conversationID])
            try db.execute(
                sql: "DELETE FROM conversation_typing WHERE conversation_id = ?",
                arguments: [conversationID]
            )
            try db.execute(
                sql: "INSERT INTO reports (aci, reported_at) VALUES (?, ?)",
                arguments: [aci, reportedAt]
            )
            return files
        }
        for entry in files {
            attachmentFiles.removeAttachmentFiles(messageID: entry.messageID, fileIDs: entry.fileIDs)
        }
    }

    /// MSGR-11.32-IOS: the stored attachment files of every message in `conversationID`, grouped per message in the
    /// messages' row order and each message's files in attachment position order. One conversation-scoped JOIN with a
    /// single bound argument, so however many messages the chat holds it never approaches SQLite's bound-variable
    /// limit (the per-id `IN (...)` list of `MessageStore.localFiles(of:db:)` did). Runs in the caller's transaction.
    internal static func localFiles(
        conversationID: String,
        db: Database,
        through cutoff: Int64 = Int64.max
    ) throws -> [(messageID: String, fileIDs: [String])] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT a.message_id, a.local_file FROM attachments a JOIN messages m ON m.id = a.message_id
            WHERE m.conversation_id = ? AND m.timestamp <= ? AND a.local_file IS NOT NULL
            ORDER BY m.rowid, a.position
            """,
            arguments: [conversationID, cutoff]
        )
        var files: [(messageID: String, fileIDs: [String])] = []
        for row in rows {
            let messageID: String = row["message_id"]
            let fileID: String = row["local_file"]
            if let last = files.indices.last, files[last].messageID == messageID {
                files[last].fileIDs.append(fileID)
            } else {
                files.append((messageID, [fileID]))
            }
        }
        return files
    }

    /// Makes the local block flags match the server's block list (`GET /accounts/blocks`, run on every launch): every
    /// aci in `blockedAcis` is blocked (a conversation that does not exist yet is created as a hidden, blocked request,
    /// so its envelopes are dropped), every other blocked conversation is unblocked. Acis that are not UUIDs are
    /// skipped. One transaction.
    func reconcileBlocks(_ blockedAcis: [String]) throws(MsgrStorageError) {
        let normalized = Set(blockedAcis.compactMap { UUID(uuidString: $0)?.uuidString.lowercased() })
        try write { db in
            let currentlyBlocked = try String.fetchAll(
                db,
                sql: "SELECT recipient_aci FROM conversations WHERE kind = 'direct' AND blocked = 1"
            )
            for aci in Set(currentlyBlocked).subtracting(normalized) {
                try db.execute(
                    sql: "UPDATE conversations SET blocked = 0 WHERE kind = 'direct' AND recipient_aci = ?",
                    arguments: [aci]
                )
            }
            for aci in normalized {
                try db.execute(
                    sql: """
                    INSERT INTO conversations (id, kind, recipient_aci, request_state, blocked)
                    VALUES (?, 'direct', ?, 'pending', 1)
                    ON CONFLICT (recipient_aci) WHERE kind = 'direct' DO UPDATE SET blocked = 1
                    """,
                    arguments: [UUID().uuidString.lowercased(), aci]
                )
            }
        }
    }

    /// How many reports this device recorded for `aci` (any case).
    func reportCount(aci: String) throws(MsgrStorageError) -> Int {
        do {
            return try database.queue.read { db in
                try Int.fetchOne(db, sql: "SELECT count(*) FROM reports WHERE aci = ?", arguments: [aci.lowercased()])
                    ?? 0
            }
        } catch {
            throw .readFailed
        }
    }
}
