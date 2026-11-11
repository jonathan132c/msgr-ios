import Foundation
import GRDB

/// The producer half's storage for the linked-device account-state sync (MSGR-7.5-IOS, docs/linked-account-state.md):
/// what this device owes the account's other devices from writes that never pass through `MessageSender` — Delete for
/// me (queued by `MessageStore.deleteForMe`), the chat folders (`ConversationStore`'s folder writes), the
/// account-wide privacy toggles (`PreferencesStore.write`) and (MSGR-18.5-IOS) the private contact nicknames (queued by
/// `PeerProfileStore.setNickname`, one pending row per peer). MsgrProtocol's `AccountStatePublisher` reads it and
/// sends.
///
/// Invariants:
/// - A folder / privacy change is detected by comparing the CURRENT local state's canonical form with the key's stored
///   version (`AccountStateVersions`): a change applied FROM another device stores exactly that form, so it is never
///   echoed back; a local change is stamped (strictly newer than the stored version) and queued once.
/// - The first look at a store with no version yet stamps the state at timestamp 0 without queuing anything: a fresh
///   or upgraded device never claims its (possibly empty) state over the account's.
/// - A folder member this device does not hold (a chat filed on another device, absent here) stays in the shared list:
///   only a member this device files or unfiles changes it, so a chat missing locally never unfiles it elsewhere.
/// - Only account-wide state is read: per-device settings (App lock, Block screenshots, Always relay calls), message
///   bodies, keys and credentials never reach a publication. Nothing here logs.
public final class AccountStateStore: Sendable {
    /// One publication the account's other devices are owed, oldest first; `outboxID` is passed back to
    /// `complete(outboxID:)` once it was sent (or there was no other device to send it to).
    public enum Publication: Equatable, Sendable {
        /// Delete the message by `targetAuthorAci` (nil: this account) at `targetTimestamp`.
        case delete(outboxID: Int64, targetTimestamp: Int64, targetAuthorAci: String?)
        case folders(outboxID: Int64, [SyncedFolder], timestamp: Int64)
        case privacy(outboxID: Int64, SyncedPrivacy, timestamp: Int64)
        /// The private nickname of `peerAci` changed here (MSGR-18.5-IOS): `nickname` is the CURRENT one ("" when
        /// removed) and `timestamp` its change's, read when the queue is read.
        case nickname(outboxID: Int64, peerAci: String, nickname: String, timestamp: Int64)
    }

    let database: MsgrDatabase

    public init(database: MsgrDatabase) {
        self.database = database
    }

    /// Queues the folder list and the privacy toggles when they changed locally since their stored version (stamped at
    /// `now`, ms-epoch, or just after the stored version when that is later), then returns every queued publication.
    public func pendingPublications(now: Int64) throws(MsgrStorageError) -> [Publication] {
        do {
            return try database.queue.write { db in
                try Self.detect(db, key: AccountStateVersions.foldersKey, kind: "folders", now: now) {
                    try AccountStateVersions.canonical(Self.localFolders(db))
                }
                try Self.detect(db, key: AccountStateVersions.privacyKey, kind: "privacy", now: now) {
                    try Self.localPrivacy(db).map(AccountStateVersions.canonical)
                }
                return try Self.queued(db)
            }
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .writeFailed
        }
    }

    /// The publication `outboxID` went out (or had nowhere to go): it is dropped from the queue.
    public func complete(outboxID: Int64) throws(MsgrStorageError) {
        do {
            try database.queue.write { db in
                try db.execute(sql: "DELETE FROM account_state_outbox WHERE id = ?", arguments: [outboxID])
            }
        } catch {
            throw .writeFailed
        }
    }

    /// Fires now and after every committed change to the folders, the conversations' filing, the privacy toggles or
    /// the queue (GRDB `ValueObservation`, duplicates removed) — when the publisher should look again. Cancelling the
    /// consuming task stops it; a failed read ends it with `.readFailed`.
    public func localChanges() -> AsyncThrowingStream<Void, any Error> {
        let observation = ValueObservation
            .tracking { db -> String in
                let folders = try AccountStateVersions.canonical(Self.localFolders(db))
                let privacy = try Self.localPrivacy(db).map(AccountStateVersions.canonical) ?? ""
                let queued = try Int64.fetchOne(db, sql: "SELECT COALESCE(MAX(id), 0) FROM account_state_outbox") ?? 0
                return "\(folders)|\(privacy)|\(queued)"
            }
            .removeDuplicates()
        let queue = database.queue
        return AsyncThrowingStream { continuation in
            let cancellable = observation.start(
                in: queue,
                scheduling: .async(onQueue: DispatchQueue(label: "msgr.storage.account-state-observation")),
                onError: { _ in continuation.finish(throwing: MsgrStorageError.readFailed) },
                onChange: { _ in continuation.yield(()) }
            )
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }

    // MARK: - Detection

    /// Compares the current canonical state (`current`, nil when unreadable) with `key`'s version and queues `kind`
    /// when it changed. No version yet: stamped at 0, nothing queued.
    private static func detect(
        _ db: Database,
        key: String,
        kind: String,
        now: Int64,
        current: () throws -> String?
    ) throws {
        guard let value = try current() else { return }
        guard let stored = try Row.fetchOne(
            db,
            sql: "SELECT timestamp, value FROM account_state_versions WHERE key = ?",
            arguments: [key]
        ) else {
            try AccountStateVersions.accept(db, key: key, timestamp: 0, value: value)
            return
        }
        let storedValue: String = stored["value"]
        guard storedValue != value else { return }
        let storedTimestamp: Int64 = stored["timestamp"]
        try AccountStateVersions.accept(db, key: key, timestamp: max(now, storedTimestamp + 1), value: value)
        // One pending publication per key: the newest state supersedes an unsent older one.
        try db.execute(sql: "DELETE FROM account_state_outbox WHERE kind = ?", arguments: [kind])
        try db.execute(
            sql: "INSERT INTO account_state_outbox (kind, created_at) VALUES (?, ?)",
            arguments: [kind, now]
        )
    }

    /// Every queued publication, oldest first; a folders / privacy row carries its key's CURRENT version.
    private static func queued(_ db: Database) throws -> [Publication] {
        let decoder = JSONDecoder()
        return try Row.fetchAll(
            db,
            sql: "SELECT id, kind, target_timestamp, target_author_aci FROM account_state_outbox ORDER BY id"
        ).compactMap { row -> Publication? in
            let id: Int64 = row["id"]
            let kind: String = row["kind"]
            switch kind {
            case "delete":
                guard let timestamp: Int64 = row["target_timestamp"] else { return nil }
                return .delete(outboxID: id, targetTimestamp: timestamp, targetAuthorAci: row["target_author_aci"])
            case "folders":
                guard let version = try version(db, AccountStateVersions.foldersKey),
                      let folders = try? decoder.decode([SyncedFolder].self, from: Data(version.value.utf8))
                else { return nil }
                return .folders(outboxID: id, folders, timestamp: version.timestamp)
            case "privacy":
                guard let version = try version(db, AccountStateVersions.privacyKey),
                      let privacy = try? decoder.decode(SyncedPrivacy.self, from: Data(version.value.utf8))
                else { return nil }
                return .privacy(outboxID: id, privacy, timestamp: version.timestamp)
            case "nickname":
                guard let aci: String = row["target_author_aci"],
                      let change = try PeerProfileStore.nicknameChange(db, aci: aci)
                else { return nil }
                return .nickname(outboxID: id, peerAci: aci, nickname: change.nickname, timestamp: change.timestamp)
            default:
                return nil
            }
        }
    }

    private static func version(_ db: Database, _ key: String) throws -> (timestamp: Int64, value: String)? {
        try Row.fetchOne(
            db,
            sql: "SELECT timestamp, value FROM account_state_versions WHERE key = ?",
            arguments: [key]
        ).map { row in (row["timestamp"], row["value"]) }
    }

    // MARK: - Local state

    /// The folders in chip order, each with its members (sorted): the chats filed under it here, plus the previous
    /// shared list's members this device does not hold.
    static func localFolders(_ db: Database) throws -> [SyncedFolder] {
        var direct: [String: Set<String>] = [:]
        for row in try Row.fetchAll(
            db,
            sql: "SELECT folder, recipient_aci FROM conversations WHERE folder IS NOT NULL AND kind = 'direct'"
        ) {
            if let aci: String = row["recipient_aci"] {
                direct[row["folder"], default: []].insert(aci)
            }
        }
        var groups: [String: Set<String>] = [:]
        for row in try Row.fetchAll(
            db,
            sql: """
            SELECT c.folder, g.id AS group_id FROM conversations c JOIN groups g ON g.conversation_id = c.id
            WHERE c.folder IS NOT NULL
            """
        ) {
            groups[row["folder"], default: []].insert(row["group_id"])
        }
        let heldAcis = try Set(String.fetchAll(
            db,
            sql: "SELECT recipient_aci FROM conversations WHERE kind = 'direct' AND recipient_aci IS NOT NULL"
        ))
        let heldGroups = try Set(String.fetchAll(db, sql: "SELECT id FROM groups WHERE conversation_id IS NOT NULL"))
        var previous: [String: SyncedFolder] = [:]
        let stored = try AccountStateVersions.value(db, key: AccountStateVersions.foldersKey)
        let decoded = stored.flatMap { try? JSONDecoder().decode([SyncedFolder].self, from: Data($0.utf8)) } ?? []
        for folder in decoded {
            previous[folder.id] = folder
        }
        return try Row.fetchAll(db, sql: "SELECT id, name FROM folders ORDER BY position, id").map { row in
            let id: String = row["id"]
            let kept = previous[id]
            let acis = (direct[id] ?? []).union((kept?.memberAcis ?? []).filter { !heldAcis.contains($0) })
            let groupIds = (groups[id] ?? []).union((kept?.memberGroupIds ?? []).filter { !heldGroups.contains($0) })
            return SyncedFolder(id: id, name: row["name"], memberAcis: acis.sorted(), memberGroupIds: groupIds.sorted())
        }
    }

    /// The account-wide toggles as stored, or nil when the row is missing or unreadable.
    static func localPrivacy(_ db: Database) throws -> SyncedPrivacy? {
        let columns = "read_receipts, typing_indicators, link_previews, default_timer_seconds"
        guard let row = try Row.fetchOne(db, sql: "SELECT \(columns) FROM preferences WHERE id = 1"),
              let readReceipts = row["read_receipts"] as Bool?,
              let typingIndicators = row["typing_indicators"] as Bool?,
              let linkPreviews = row["link_previews"] as Bool?,
              let defaultTimer = row["default_timer_seconds"] as Int?
        else { return nil }
        return SyncedPrivacy(
            readReceipts: readReceipts,
            typingIndicators: typingIndicators,
            linkPreviews: linkPreviews,
            defaultTimerSeconds: defaultTimer
        )
    }

    // MARK: - Shared rules

    /// Queues the account-scoped deletion of `messageID` (a text / attachment row; never a system row), inside the
    /// deleting transaction: by its content timestamp and author (nil for this account's own message).
    static func queueDelete(_ db: Database, messageID: String) throws {
        guard let row = try Row.fetchOne(
            db,
            sql: """
            SELECT m.timestamp, m.direction, m.kind, COALESCE(m.sender_aci, c.recipient_aci) AS author
            FROM messages m JOIN conversations c ON c.id = m.conversation_id WHERE m.id = ?
            """,
            arguments: [messageID]
        ) else { return }
        let kind: String = row["kind"]
        let direction: String = row["direction"]
        let author: String? = row["author"]
        guard kind == MessageKind.text.rawValue else { return }
        let outgoing = direction == MessageDirection.outgoing.rawValue
        guard outgoing || author != nil else { return }
        try db.execute(
            sql: """
            INSERT INTO account_state_outbox (kind, target_timestamp, target_author_aci, created_at)
            VALUES ('delete', ?, ?, ?)
            """,
            arguments: [row["timestamp"] as Int64, outgoing ? nil : author, MessageStore.milliseconds(Date())]
        )
    }

    /// Queues the nickname change of `peerAci` (MSGR-18.5-IOS), inside the changing transaction: one pending row per
    /// peer, the newest superseding an unsent older one (the content is read from `peer_profiles` at send time).
    static func queueNickname(_ db: Database, peerAci: String, now: Int64) throws {
        try db.execute(
            sql: "DELETE FROM account_state_outbox WHERE kind = 'nickname' AND target_author_aci = ?",
            arguments: [peerAci]
        )
        try db.execute(
            sql: "INSERT INTO account_state_outbox (kind, target_author_aci, created_at) VALUES ('nickname', ?, ?)",
            arguments: [peerAci, now]
        )
    }

    /// `folder` in the canonical form both sides compare: members normalized (lowercase UUIDs) and sorted.
    public static func canonicalFolder(_ folder: SyncedFolder) -> SyncedFolder {
        SyncedFolder(
            id: folder.id,
            name: folder.name,
            memberAcis: Set(folder.memberAcis.map(MessageStore.normalized)).sorted(),
            memberGroupIds: Set(folder.memberGroupIds).sorted()
        )
    }

    /// A shareable folder list: ids unique lowercase UUIDs, names trimmed, non-blank and unique case-insensitively
    /// (the `folders.name` rule), member acis UUIDs and group ids non-blank.
    public static func isValid(_ folders: [SyncedFolder]) -> Bool {
        var ids = Set<String>()
        var names = Set<String>()
        for folder in folders {
            guard UUID(uuidString: folder.id)?.uuidString.lowercased() == folder.id,
                  ids.insert(folder.id).inserted,
                  !folder.name.isEmpty,
                  folder.name.trimmingCharacters(in: .whitespacesAndNewlines) == folder.name,
                  names.insert(folder.name.lowercased()).inserted,
                  folder.memberAcis.allSatisfy({ UUID(uuidString: $0) != nil }),
                  folder.memberGroupIds.allSatisfy({ !$0.isEmpty })
            else { return false }
        }
        return true
    }
}
