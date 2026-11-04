import Foundation
import GRDB
import LibSignalClient
import MsgrCore

/// The conversation screen's and the message pipeline's reads and writes over the encrypted database (MSGR-4.6-IOS):
/// outgoing rows and their status, the one-transaction apply of a decrypted envelope, read state, and a live
/// `conversation` observation.
///
/// Invariants:
/// - Every read and write goes through the one `MsgrDatabase.queue`; no GRDB type crosses this API, and nothing here
///   calls LibSignalClient. Scoped envelope operations reuse the protocol transaction connection.
/// - `apply` is ONE transaction: the envelope guid goes into `processed_envelopes` first, so a replay finds it taken
///   and the whole transaction rolls back (`.duplicate`) — the message, receipt or typing write and the guid row
///   commit together or not at all.
/// - Status only moves forward (`MessageStatus`): a receipt never lowers a row, and `markSent` only lifts a pending
/// one.
/// - A content document of an unknown kind is stored as an Unsupported system row, never dropped; an envelope that
///   failed to decrypt is stored as an Undecryptable one (MSGR-4.7-IOS): a poison envelope is processed, not retried.
/// - Acis are stored lowercased and never leave through the screen's API (`ConversationSnapshot`); quote authors are
///   resolved to `.me` / `.peer` / `.unknown` in SQL at read time, `.me` only when a local outgoing row of the
///   conversation has the quoted timestamp (a peer cannot make a quote read as ours by naming any other author).
/// - The screen's snapshot is bounded to the newest `conversationWindow` messages.
/// - Nothing here logs; errors are payload-free `MsgrStorageError`s.
public final class MessageStore: Sendable {
    /// How many of a conversation's newest messages `snapshot` and `conversation` carry: the window the screen
    /// observes, so a change never re-reads the whole history. Older messages stay stored; load-older paging is a
    /// follow-up.
    static let conversationWindow = 1000

    let database: MsgrDatabase
    /// Removes a deleted message's attachment files (MSGR-5.3-IOS expiry; MSGR-5.5-IOS fills it; MSGR-5.7-IOS's Delete
    /// for me, and Report through `ConversationRequestActions`, use it too).
    public let attachmentFiles: any AttachmentFileRemoving
    /// Where observation snapshots are delivered; consumers hop to their own actor.
    let observationQueue = DispatchQueue(label: "msgr.storage.conversation-observation")

    public init(database: MsgrDatabase, attachmentFiles: any AttachmentFileRemoving = NoAttachmentFiles()) {
        self.database = database
        self.attachmentFiles = attachmentFiles
    }

    // MARK: - Sending

    /// The peer aci of `conversationID` (a direct conversation), lowercased. Throws `.conversationNotFound` when the
    /// conversation does not exist or has no peer (note to self, a group before group sending lands).
    public func recipientAci(conversationID: String) throws(MsgrStorageError) -> String {
        let aci: String? = try read { db in
            try Row.fetchOne(
                db,
                sql: "SELECT recipient_aci FROM conversations WHERE id = ? AND kind = 'direct'",
                arguments: [conversationID]
            )?["recipient_aci"]
        }
        guard let aci else { throw .conversationNotFound }
        return aci
    }

    /// Inserts a pending outgoing text (status NULL) and returns its id. `timestamp` is the content and batch timestamp
    /// the peer's receipts will name. With a disappearing-message timer on the conversation (MSGR-5.3-IOS) the row
    /// carries it and expires `timer` after `timestamp` (`ExpiryRule.outgoingExpiry`: the countdown starts at send).
    @discardableResult
    public func insertOutgoing(
        conversationID: String,
        body: String,
        quote: QuoteReference?,
        timestamp: Int64
    ) throws(MsgrStorageError) -> String {
        try insertOutgoingText(conversationID: conversationID, body: body, quote: quote, timestamp: timestamp).id
    }

    /// The server accepted `messageID`: a pending row becomes `sent`; a row already further on is left alone.
    public func markSent(messageID: String) throws(MsgrStorageError) {
        try write { db in
            guard try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM messages WHERE id = ?)",
                arguments: [messageID]
            ) ?? false else { throw MsgrStorageError.messageNotFound }
            try db.execute(
                sql: "UPDATE messages SET status = 'sent' WHERE id = ? AND status IS NULL",
                arguments: [messageID]
            )
        }
    }

    /// What a reply quoting `messageID` carries: its timestamp, its author (nil for this device's own message) and
    /// text.
    public func quoteReference(messageID: String) throws(MsgrStorageError) -> QuoteReference {
        let reference: QuoteReference? = try read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                SELECT m.timestamp, m.body, m.direction, COALESCE(m.sender_aci, c.recipient_aci) AS author
                FROM messages m JOIN conversations c ON c.id = m.conversation_id
                WHERE m.id = ?
                """,
                arguments: [messageID]
            ) else { return nil }
            let direction: String = row["direction"]
            return QuoteReference(
                timestamp: row["timestamp"],
                authorAci: direction == MessageDirection.outgoing.rawValue ? nil : row["author"],
                text: row["body"]
            )
        }
        guard let reference else { throw .messageNotFound }
        return reference
    }

    // MARK: - Receiving

    /// Whether the envelope `guid` was already applied (checked BEFORE decrypting: a second decrypt would fail on the
    /// advanced ratchet).
    public func isProcessed(guid: String, context: StoreContext = NullContext()) throws(MsgrStorageError) -> Bool {
        do {
            return try database.withProtocolDatabase(context: context) { db in
                try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS (SELECT 1 FROM processed_envelopes WHERE guid = ?)",
                    arguments: [guid]
                ) ?? false
            }
        } catch {
            throw .readFailed
        }
    }

    /// Applies one decrypted envelope from `sourceAci` in ONE transaction, recording `guid` in `processed_envelopes`:
    /// - `.text`: finds or creates the direct conversation, inserts an incoming row, bumps the unread count and clears
    ///   the peer's typing state;
    /// - `.attachment` (MSGR-5.5-IOS): the same for an attachment message, plus its `pending` file rows
    ///   (`.storedAttachment`); nothing is downloaded here;
    /// - `.receipt`: raises the matching outgoing rows of the sender's conversation, forward only;
    /// - `.typing`: sets (`started`, at `receivedAt`) or clears (`stopped`) the sender's conversation typing state;
    /// - `.unsupported`: inserts an Unsupported system row;
    /// - `.undecryptable`: inserts an Undecryptable system row (no body, no unread bump).
    /// A guid already recorded is `.duplicate` and writes nothing. A receipt or typing indicator from an aci with no
    /// conversation (or a sender that is not a UUID) records only the guid (`.ignored`).
    @discardableResult
    public func apply(
        _ content: IncomingContent,
        guid: String,
        sourceAci: String,
        sourceDeviceId: Int,
        receivedAt: Int64,
        context: StoreContext = NullContext()
    ) throws(MsgrStorageError) -> IncomingApplyOutcome {
        do {
            return try database.withProtocolDatabase(context: context) { db in
                do {
                    try db.execute(
                        sql: "INSERT INTO processed_envelopes (guid, processed_at) VALUES (?, ?)",
                        arguments: [guid, receivedAt]
                    )
                } catch let error as DatabaseError where error.resultCode == .SQLITE_CONSTRAINT {
                    throw DuplicateEnvelope()
                }
                guard let aci = UUID(uuidString: sourceAci).map({ $0.uuidString.lowercased() }) else {
                    return .ignored
                }
                let source = EnvelopeSource(guid: guid, aci: aci, deviceId: sourceDeviceId, receivedAt: receivedAt)
                if case let .accountState(event) = content {
                    // MSGR-7.5-IOS: a synced deletion / edit removes files through this store's remover.
                    return try Self.applyAccountState(event, from: source, db: db, files: attachmentFiles)
                }
                let outcome = try Self.apply(content, from: source, db: db)
                if case let .editApplied(messageID) = outcome, case let .edit(_, body, _) = content {
                    try Self.invalidateLinkPreview(db, messageID: messageID, body: body, files: attachmentFiles)
                }
                return outcome
            }
        } catch is DuplicateEnvelope {
            return .duplicate
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .writeFailed
        }
    }

    /// Records `guid` as processed WITHOUT applying anything: for a poison envelope that can never be applied (its
    /// source cannot form a protocol address, or its type is unknown), so the delivery path can acknowledge it and the
    /// queue moves on. Returns false when the guid was already recorded. Inside an envelope's protocol transaction
    /// (a blocked sender's envelope, MSGR-5.7-IOS) pass its `context`, so the guid commits with the decrypt.
    @discardableResult
    public func markProcessed(
        guid: String,
        receivedAt: Int64,
        context: StoreContext = NullContext()
    ) throws(MsgrStorageError) -> Bool {
        do {
            return try database.withProtocolDatabase(context: context) { db in
                try db.execute(
                    sql: "INSERT OR IGNORE INTO processed_envelopes (guid, processed_at) VALUES (?, ?)",
                    arguments: [guid, receivedAt]
                )
                return db.changesCount > 0
            }
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .writeFailed
        }
    }

    /// The display title of `messageID`'s conversation, for a local new-message notification; nil when the message
    /// is gone or its conversation is untitled. Deliberately returns only the title: never an aci, a number or a body.
    public func notificationTitle(messageID: String) throws(MsgrStorageError) -> String? {
        try read { db in
            try String.fetchOne(
                db,
                sql: """
                SELECT c.title FROM messages m JOIN conversations c ON c.id = m.conversation_id
                WHERE m.id = ?
                """,
                arguments: [messageID]
            )
        }
    }

    /// This device submitted its delivery receipt for these incoming rows: unacknowledged rows become `delivered`.
    public func markIncomingDelivered(messageIDs: [String]) throws(MsgrStorageError) {
        guard !messageIDs.isEmpty else { return }
        try write { db in
            try db.execute(
                sql: """
                UPDATE messages SET status = 'delivered'
                WHERE direction = 'incoming' AND status IS NULL AND id IN (\(Self.placeholders(messageIDs.count)))
                """,
                arguments: StatementArguments(messageIDs)
            )
        }
    }

    /// Every incoming text in `conversationID` not yet marked read, oldest first: what a read receipt names.
    public func unreadIncoming(conversationID: String) throws(MsgrStorageError) -> [UnreadIncoming] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT m.id, COALESCE(m.sender_aci, c.recipient_aci) AS sender, m.timestamp
                FROM messages m JOIN conversations c ON c.id = m.conversation_id
                WHERE m.conversation_id = ? AND m.direction = 'incoming' AND m.kind = 'text'
                    AND m.status IS NOT 'read'
                ORDER BY m.timestamp, m.rowid
                """,
                arguments: [conversationID]
            ).compactMap { row in
                guard let sender: String = row["sender"] else { return nil }
                return UnreadIncoming(id: row["id"], senderAci: sender, timestamp: row["timestamp"])
            }
        }
    }

    /// The user viewed `conversationID` at `readAt` (ms-epoch; now when nil): `messageIDs` become `read` and the
    /// conversation's unread count clears. A row carrying the sender's timer starts its countdown here
    /// (`ExpiryRule.incomingExpiry`, MSGR-5.3-IOS): it expires `timer` after `readAt`; one that already has an expiry
    /// keeps it.
    public func markRead(
        conversationID: String,
        messageIDs: [String],
        readAt: Int64? = nil
    ) throws(MsgrStorageError) {
        let readAt = readAt ?? Self.milliseconds(Date())
        try write { db in
            if !messageIDs.isEmpty {
                try Self.startCountdowns(db, conversationID: conversationID, messageIDs: messageIDs, readAt: readAt)
                try db.execute(
                    sql: """
                    UPDATE messages SET status = 'read'
                    WHERE conversation_id = ? AND direction = 'incoming'
                        AND id IN (\(Self.placeholders(messageIDs.count)))
                    """,
                    arguments: StatementArguments([conversationID] + messageIDs)
                )
            }
            try db.execute(sql: "UPDATE conversations SET unread_count = 0 WHERE id = ?", arguments: [conversationID])
        }
    }

    // MARK: - Reads

    /// The conversation screen's content, read once. Throws `.conversationNotFound` for an unknown id.
    public func snapshot(conversationID: String) throws(MsgrStorageError) -> ConversationSnapshot {
        let avatars = database.peerAvatars
        let snapshot = try read { db in try Self.fetchSnapshot(db, conversationID, avatars: avatars) }
        guard let snapshot else { throw .conversationNotFound }
        return snapshot
    }

    /// The conversation's content now and after every committed change to its messages, typing state or row (GRDB
    /// `ValueObservation`, duplicates removed), from any writer on any thread. The stream ends with `.readFailed` if a
    /// read fails and `.conversationNotFound` if the conversation is gone; cancelling the consuming task stops it.
    public func conversation(_ conversationID: String) -> AsyncThrowingStream<ConversationSnapshot, any Error> {
        let avatars = database.peerAvatars
        let observation = ValueObservation
            .tracking { db in try Self.fetchSnapshot(db, conversationID, avatars: avatars) }
            .removeDuplicates()
        let queue = database.queue
        let scheduler = observationQueue
        return AsyncThrowingStream { continuation in
            let cancellable = observation.start(
                in: queue,
                scheduling: .async(onQueue: scheduler),
                onError: { _ in continuation.finish(throwing: MsgrStorageError.readFailed) },
                onChange: { snapshot in
                    if let snapshot {
                        continuation.yield(snapshot)
                    } else {
                        continuation.finish(throwing: MsgrStorageError.conversationNotFound)
                    }
                }
            )
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }

    /// Runs `body` in one read; a `MsgrStorageError` it throws passes through, anything else is `.readFailed`.
    func read<T>(_ body: (Database) throws -> T) throws(MsgrStorageError) -> T {
        do {
            return try database.queue.read(body)
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .readFailed
        }
    }

    /// Runs `body` in one write transaction; a `MsgrStorageError` it throws passes through, anything else is
    /// `.writeFailed`.
    func write<T>(_ body: (Database) throws -> T) throws(MsgrStorageError) -> T {
        do {
            return try database.queue.write(body)
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .writeFailed
        }
    }
}

public extension MessageStore {
    /// `insertOutgoing`, also returning the timer the row was stored with (MSGR-11.25-IOS): read in the inserting
    /// transaction, so a sender building its document's `expireTimerSeconds` from it sends exactly the timer the row's
    /// expiry and `exclude_from_backup` came from — no second read, no window for the timer to change. MSGR-5.13-IOS:
    /// `linkPreview` (url already checked against `body`) is written in the same transaction. MSGR-4.23-IOS: `status`
    /// is the initial status (nil = pending); Note to Self passes `.sent`, so its row is never committed pending.
    @discardableResult
    func insertOutgoingText(
        conversationID: String,
        body: String,
        quote: QuoteReference?,
        timestamp: Int64,
        linkPreview: NewLinkPreview? = nil,
        status: MessageStatus? = nil
    ) throws(MsgrStorageError) -> OutgoingInsert {
        let id = UUID().uuidString.lowercased()
        let timer: Int? = try write { db in
            guard try Self.conversationExists(db, conversationID) else { throw MsgrStorageError.conversationNotFound }
            let timer = try Self.timerSeconds(db, conversationID)
            try Self.insert(
                db,
                NewMessage(
                    id: id,
                    conversationID: conversationID,
                    timestamp: timestamp,
                    body: body,
                    direction: .outgoing,
                    status: status,
                    quoteTimestamp: quote?.timestamp,
                    quoteAuthorAci: quote?.authorAci?.lowercased(),
                    quoteText: quote?.text,
                    expireTimerSeconds: timer,
                    expiresAt: ExpiryRule.outgoingExpiry(sentAt: Self.date(timestamp), timerSeconds: timer)
                        .map(Self.milliseconds)
                ),
                senderDeviceId: nil,
                conversationTimer: timer
            )
            if let linkPreview {
                try Self.insertLinkPreview(db, messageID: id, linkPreview)
            }
            return timer
        }
        return OutgoingInsert(id: id, timerSeconds: timer)
    }
}

/// A pending outgoing row just inserted (`MessageStore.insertOutgoingText`): its id and the conversation timer it was
/// stored with (nil when Off), read in the same transaction as the insert.
public struct OutgoingInsert: Equatable, Sendable {
    public let id: String
    public let timerSeconds: Int?

    public init(id: String, timerSeconds: Int?) {
        self.id = id
        self.timerSeconds = timerSeconds
    }
}
