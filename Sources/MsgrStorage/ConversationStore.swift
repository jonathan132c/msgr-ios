import Foundation
import GRDB
import MsgrCore

/// The chat list's reads and writes over the encrypted database (MSGR-4.5-IOS): conversations, their folders, the
/// note-to-self conversation, and a live `chatList` observation.
///
/// Invariants:
/// - Every read and write goes through the one `MsgrDatabase.queue`; no GRDB type crosses this API.
/// - At most one note-to-self conversation (`ensureNoteToSelf` is idempotent) and one direct conversation per aci
///   (`openOrCreateDirectConversation` is idempotent); both are also enforced by v4 partial unique indexes.
/// - Folder names are trimmed, never blank, and unique case-insensitively; folder positions stay contiguous after a
///   reorder (ConversationStore+Folders, MSGR-4.18-IOS) and after a delete or its undo (MSGR-4.15-IOS); deleting a
///   folder never deletes a conversation.
/// - Message requests (`request_state` = 'pending', MSGR-5.7-IOS) are never listed, only counted — and a blocked
///   request is not even counted; `requests` lists them (ConversationStore+Requests).
/// - Search runs locally in SQL (LIKE with `%`, `_` and `\` escaped); nothing here touches the network.
/// - Nothing here logs; errors are payload-free `MsgrStorageError`s.
public final class ConversationStore: Sendable {
    /// The note-to-self conversation's fixed id.
    public static let noteToSelfID = "note-to-self"
    /// The note-to-self conversation's title.
    public static let noteToSelfTitle = "Note to Self"

    let database: MsgrDatabase
    /// Where observation snapshots are delivered; consumers hop to their own actor.
    let observationQueue = DispatchQueue(label: "msgr.storage.chat-list-observation")

    public init(database: MsgrDatabase) {
        self.database = database
    }

    // MARK: - Writes

    /// Creates the pinned note-to-self conversation unless one exists. Called at every launch of a registered device.
    public func ensureNoteToSelf() throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: """
                INSERT OR IGNORE INTO conversations (id, kind, title, pinned) VALUES (?, 'noteToSelf', ?, 1)
                """,
                arguments: [Self.noteToSelfID, Self.noteToSelfTitle]
            )
        }
    }

    /// The id of the direct conversation with `aci`, creating it (accepted: the user started it (MSGR-5.7-IOS); with
    /// the default timer for new chats, MSGR-5.3-IOS) when none exists. `aci` must be a UUID; it is stored lowercased.
    /// Throws `.invalidAci` for anything else.
    ///
    /// `knownUsername` (MSGR-2.9-IOS) is the validated username the user looked up to reach `aci`: it is remembered as
    /// the peer's local fallback name in the SAME transaction (`PeerProfileStore`), so the conversation is titled with
    /// it (unless a decrypted profile name is already known) and no second conversation can appear in between. A new
    /// conversation with a peer whose name is already known is titled at once; with nothing known it stays untitled.
    ///
    /// `knownContactName` (MSGR-2.12-IOS) is the address-book name of the contact the user chose in Find contacts: it
    /// is remembered, in the same transaction, as the LAST fallback (`DisplayNameRule`: profile name, then username,
    /// then contact name), so a contact added with no profile name and no username reads their contact name instead of
    /// "Unknown", and a later profile name or username still retitles over it. Nil or blank writes nothing.
    @discardableResult
    public func openOrCreateDirectConversation(
        aci: String,
        knownUsername: Username? = nil,
        knownContactName: String? = nil
    ) throws(MsgrStorageError) -> String {
        guard let uuid = UUID(uuidString: aci.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw .invalidAci
        }
        let normalized = uuid.uuidString.lowercased()
        return try write { db in
            let id: String
            if let existing = try String.fetchOne(
                db,
                sql: "SELECT id FROM conversations WHERE kind = 'direct' AND recipient_aci = ?",
                arguments: [normalized]
            ) {
                id = existing
            } else {
                id = UUID().uuidString.lowercased()
                try db.execute(
                    sql: """
                    INSERT INTO conversations (id, kind, recipient_aci, timer_seconds)
                    VALUES (?, 'direct', ?, \(MessageStore.defaultTimerSQL))
                    """,
                    arguments: [id, normalized]
                )
            }
            if let knownUsername {
                try PeerProfileStore.rememberUsername(db, aci: normalized, username: knownUsername)
            }
            if let knownContactName {
                try PeerProfileStore.rememberContactName(db, aci: normalized, name: knownContactName)
            }
            // Titles a conversation with a peer already known (and is a no-op after the writes above refreshed it).
            try PeerProfileStore.refreshTitle(db, aci: normalized)
            return id
        }
    }

    /// Inserts `conversation`; a nil `timerSeconds` takes the default timer for new chats (MSGR-5.3-IOS), 0 is Off, and
    /// any other value is stored `DisappearingTimer.normalized`.
    /// Throws `.writeFailed` when its id, or the note-to-self or direct-aci uniqueness, is already taken.
    public func insertConversation(_ conversation: NewConversation) throws(MsgrStorageError) {
        let timerSQL = conversation.timerSeconds == nil ? MessageStore.defaultTimerSQL : "NULLIF(?, 0)"
        try write { db in
            var arguments: StatementArguments = [
                conversation.id,
                conversation.kind.rawValue,
                conversation.recipientAci,
                conversation.title,
                conversation.unreadCount,
                conversation.pinned ? 1 : 0,
                conversation.folderID,
                conversation.draft,
                (conversation.isMessageRequest ? ConversationRequestState.pending : .accepted).rawValue,
            ]
            if let timer = conversation.timerSeconds {
                // Stored normalized like every other timer write (`storeTimer`), so no over-cap value is ever read
                // back into a content document.
                arguments += [DisappearingTimer.normalized(timer)]
            }
            try db.execute(
                sql: """
                INSERT INTO conversations (
                    id, kind, recipient_aci, title, unread_count, pinned, folder, draft, request_state, timer_seconds
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, \(timerSQL))
                """,
                arguments: arguments
            )
        }
    }

    /// Writes one message row (`exclude_from_backup` derived from the timers, MSGR-5.3-IOS). Synchronous and callable
    /// from any thread: it runs on the one database queue, and the v4 trigger moves the conversation's
    /// `last_message_at` forward, so every `chatList` observer sees the new preview.
    public func insertMessage(_ message: NewMessage) throws(MsgrStorageError) {
        try write { db in
            try MessageStore.insert(db, message)
        }
    }

    /// Creates a folder at the end of the chip row. `name` is trimmed; a blank name is `.invalidFolderName`, a name an
    /// existing folder already has (case-insensitively) is `.folderNameTaken`.
    @discardableResult
    public func createFolder(name: String, createdAt: Date = Date()) throws(MsgrStorageError) -> ChatFolder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .invalidFolderName }
        return try write { db in
            let taken = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM folders WHERE name = ? COLLATE NOCASE)",
                arguments: [trimmed]
            ) ?? false
            if taken {
                throw MsgrStorageError.folderNameTaken
            }
            let position = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(position) + 1, 0) FROM folders") ?? 0
            let folder = ChatFolder(id: UUID().uuidString.lowercased(), name: trimmed, position: position)
            try db.execute(
                sql: "INSERT INTO folders (id, name, position, created_at) VALUES (?, ?, ?, ?)",
                arguments: [folder.id, folder.name, folder.position, Self.milliseconds(createdAt)]
            )
            return folder
        }
    }

    /// Files `conversationID` under `folderID`, or removes it from any folder when `folderID` is nil. Throws
    /// `.writeFailed` when the conversation or the folder does not exist.
    public func assign(conversationID: String, toFolder folderID: String?) throws(MsgrStorageError) {
        try write { db in
            if let folderID {
                let exists = try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS (SELECT 1 FROM folders WHERE id = ?)",
                    arguments: [folderID]
                ) ?? false
                guard exists else { throw MsgrStorageError.writeFailed }
            }
            try db.execute(
                sql: "UPDATE conversations SET folder = ? WHERE id = ?",
                arguments: [folderID, conversationID]
            )
            guard db.changesCount == 1 else { throw MsgrStorageError.writeFailed }
        }
    }

    // MARK: - Reads

    /// The chat list for `query`, read once.
    public func snapshot(_ query: ChatListQuery) throws(MsgrStorageError) -> ChatListSnapshot {
        do {
            let avatars = database.peerAvatars
            return try database.queue.read { db in try Self.fetchSnapshot(db, query, avatars: avatars) }
        } catch {
            throw .readFailed
        }
    }

    /// The chat list for `query`, now and after every committed change to conversations, messages, folders or a peer's
    /// fetched profile picture (MSGR-2.15-IOS: each row reads its peer's picture token — `profile_version` and the
    /// BLOB's length, never the BLOB — so a fetch redraws it, and the bytes come from `PeerAvatarCache`) (GRDB
    /// `ValueObservation`, duplicates removed), from any writer on any thread. The stream ends with `.readFailed` if a
    /// read fails; cancelling the consuming task stops the observation.
    public func chatList(_ query: ChatListQuery) -> AsyncThrowingStream<ChatListSnapshot, any Error> {
        let avatars = database.peerAvatars
        let observation = ValueObservation
            .tracking { db in try Self.fetchSnapshot(db, query, avatars: avatars) }
            .removeDuplicates()
        let queue = database.queue
        let scheduler = observationQueue
        return AsyncThrowingStream { continuation in
            let cancellable = observation.start(
                in: queue,
                scheduling: .async(onQueue: scheduler),
                onError: { _ in continuation.finish(throwing: MsgrStorageError.readFailed) },
                onChange: { snapshot in continuation.yield(snapshot) }
            )
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }

    // MARK: - SQL

    private static func fetchSnapshot(
        _ db: Database,
        _ query: ChatListQuery,
        avatars: PeerAvatarCache
    ) throws -> ChatListSnapshot {
        // MSGR-4.18-IOS: each folder carries its chat count (ConversationStore+Folders).
        let folders = try fetchFolders(db)
        let requestCount = try Int.fetchOne(
            db,
            sql: "SELECT count(*) FROM conversations WHERE request_state = 'pending' AND blocked = 0"
        ) ?? 0
        // MSGR-32.12-IOS: the sidebar's All chats / Unread counts, in this same read (ConversationStore+Folders).
        let counts = try fetchListCounts(db)
        return try ChatListSnapshot(
            entries: fetchEntries(db, query, avatars: avatars),
            folders: folders,
            requestCount: requestCount,
            allChatsCount: counts.all,
            unreadChatsCount: counts.unread
        )
    }

    /// The pending, unblocked message requests, newest first (MSGR-5.7-IOS).
    static func fetchRequests(_ db: Database, avatars: PeerAvatarCache) throws -> [ChatListEntry] {
        try fetchEntries(db, ChatListQuery(), requests: true, avatars: avatars)
    }

    /// The listed conversations: accepted ones (or, with `requests`, the unblocked pending requests), filtered by
    /// `query`, pinned first, then newest first with message-less conversations last, then by id. `latest_body` is the
    /// newest message's body (ties: last inserted), `latest_content_type` (with its duration, view-once flag and name)
    /// that message's first file, when it has one.
    private static func fetchEntries(
        _ db: Database,
        _ query: ChatListQuery,
        requests: Bool = false,
        avatars: PeerAvatarCache
    ) throws -> [ChatListEntry] {
        let (filter, arguments) = predicates(for: query)
        let state = requests ? "c.request_state = 'pending' AND c.blocked = 0" : "c.request_state = 'accepted'"
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT * FROM (
                SELECT x.*, latest.body AS latest_body, a.content_type AS latest_content_type,
                    a.duration_ms AS latest_duration_ms, a.view_once AS latest_view_once,
                    a.file_name AS latest_file_name, latest.direction AS latest_direction,
                    latest.kind AS latest_kind, latest.status AS latest_status
                FROM (
                    SELECT c.id, c.kind, c.title, c.unread_count, c.pinned, c.folder, c.last_message_at, c.draft,
                        COALESCE(c.muted, 0) AS muted, COALESCE(c.blocked, 0) AS blocked,
                        \(MessageStore.screenshotListColumnsSQL),
                        (SELECT m.id FROM messages m WHERE m.conversation_id = c.id
                         ORDER BY m.timestamp DESC, m.rowid DESC LIMIT 1) AS latest_id,
                        \(MessageStore.verifiedSQL) AS is_verified,
                        \(MessageStore.peerAvatarTokenSQL),
                        \(MessageStore.peerScreenshotFlagSQL)
                    FROM conversations c
                    WHERE \(state)
                ) x
                LEFT JOIN messages latest ON latest.id = x.latest_id
                LEFT JOIN attachments a ON a.message_id = x.latest_id AND a.position = 0 AND a.role = 'file'
            )
            \(filter)
            ORDER BY pinned DESC, last_message_at IS NULL, last_message_at DESC, id
            """,
            arguments: arguments
        )
        return try rows.map { row in
            guard let kind = ConversationKind(rawValue: row["kind"]) else { throw MsgrStorageError.corruptRecord }
            return try ChatListEntry(
                id: row["id"],
                kind: kind,
                title: row["title"],
                unreadCount: row["unread_count"],
                pinned: row["pinned"],
                folderID: row["folder"],
                lastMessageAt: row["last_message_at"],
                latestBody: row["latest_body"],
                draft: row["draft"],
                latestAttachment: latestAttachment(row),
                isVerified: row["is_verified"],
                avatar: avatars.resolve(db, row),
                isMuted: row["muted"], isBlocked: row["blocked"],
                outgoingTick: outgoingTick(row),
                allowsScreenshots: row["peer_screenshots_allowed"],
                screenshotRequirementApplies: row["screenshot_applies"] as Bool? ?? false
            )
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

extension ConversationStore {
    /// The `WHERE` clause (or "") and its arguments for `query`'s unread, folder and search filters. (Moved out of the
    /// class body, unchanged, for its type_body_length when MSGR-22.4-IOS added the muted / blocked flags.)
    private static func predicates(for query: ChatListQuery) -> (String, StatementArguments) {
        var predicates: [String] = []
        var arguments: StatementArguments = []
        if query.unreadOnly {
            predicates.append("unread_count > 0")
        }
        if let folderID = query.folderID {
            predicates.append("folder = ?")
            arguments += [folderID]
        }
        let search = query.search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !search.isEmpty {
            let pattern = "%" + escapeLike(search) + "%"
            // MSGR-33.10-IOS: a locked chat (its screenshot requirement applies while this device allows screenshots)
            // matches on its title only, never on its latest message or draft.
            predicates.append("""
            (title LIKE ? ESCAPE '\\' OR (screenshot_locked = 0
                AND (latest_body LIKE ? ESCAPE '\\' OR draft LIKE ? ESCAPE '\\')))
            """)
            arguments += [pattern, pattern, pattern]
        }
        return (predicates.isEmpty ? "" : "WHERE " + predicates.joined(separator: " AND "), arguments)
    }

    /// `text` with LIKE's wildcards and the escape character escaped, so it matches only itself.
    static func escapeLike(_ text: String) -> String {
        var escaped = ""
        for character in text {
            if character == "\\" || character == "%" || character == "_" {
                escaped.append("\\")
            }
            escaped.append(character)
        }
        return escaped
    }

    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// The latest message's tick (MSGR-31.14-IOS): only for an outgoing, non-system message; an unknown stored status
    /// reads as still sending, never as delivered.
    static func outgoingTick(_ row: Row) -> ChatListTick? {
        let direction: String? = row["latest_direction"]
        let kind: String? = row["latest_kind"]
        guard direction == MessageDirection.outgoing.rawValue, kind != MessageKind.system.rawValue else { return nil }
        let status: String? = row["latest_status"]
        return ChatListTick(status: status.flatMap(MessageStatus.init(rawValue:)))
    }

    /// The latest message's first file as the chat list summarizes it (MSGR-5.5-IOS), or nil without one.
    static func latestAttachment(_ row: Row) -> AttachmentSummary? {
        let contentType: String? = row["latest_content_type"]
        return contentType.map {
            AttachmentSummary(
                contentType: $0,
                durationMs: row["latest_duration_ms"],
                viewOnce: row["latest_view_once"] ?? false,
                fileName: row["latest_file_name"]
            )
        }
    }
}
