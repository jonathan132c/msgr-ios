import Foundation
import GRDB

/// One account-wide state change another device of THIS account made (MSGR-7.5-IOS, `msgr-linked-account-state-v1`,
/// docs/linked-account-state.md), as `MessageStore.apply` writes it inside the envelope's one transaction.
///
/// The caller (`EnvelopeProcessor`) builds one ONLY for an own-account `sync` envelope whose sender's identity key
/// equals this device's; from anyone else none is ever applied. The inventory is CLOSED: every case below, and nothing
/// else — a local-only conversation deletion (Report's wipe) or a per-device setting (appearance, App lock, Block
/// screenshots, Always relay calls) has no case, so it can never be expressed, let alone applied.
///
/// Ordering (concurrency): the state-replacing kinds (reaction, pin, timer, block, folders, privacy) are
/// last-writer-wins per state key on the change's own `timestamp`, ties broken by the larger canonical value
/// (`AccountStateVersions`); an edit applies only when newer than the message's last edit; read / delivered only move
/// a row forward; a delete removes once. So duplicates, replays under a new guid, out-of-order and offline catch-up
/// all converge to the same state exactly once. A change naming a message or conversation this device does not hold
/// is recorded (the guid) without inventing state.
public enum AccountStateEvent: Equatable, Sendable {
    /// This account reacted to (or, with `remove`, took back its reaction to) `target` in the 1:1 chat with `peerAci`.
    case reaction(peerAci: String, target: InteractionTarget, emoji: String, remove: Bool, timestamp: Int64)
    /// This account edited its own text at `targetTimestamp` in the 1:1 chat with `peerAci` to `body`.
    case edit(peerAci: String, targetTimestamp: Int64, body: String, timestamp: Int64)
    /// This account pinned (or, with `unpin`, unpinned) `target` in the 1:1 chat with `peerAci`.
    case pin(peerAci: String, target: InteractionTarget, unpin: Bool, timestamp: Int64)
    /// This account set the 1:1 chat's disappearing-message timer to `seconds` (0 = an explicit stop). A message
    /// EXPIRING is never an event: every device runs its own countdown.
    case timer(peerAci: String, seconds: Int, timestamp: Int64)
    /// This account acknowledged (`read` false: delivered, true: read) the incoming messages `authorAci` sent at
    /// `timestamps`, in any conversation; `timestamp` is when (a read starts each disappearing countdown there).
    case messageState(authorAci: String, timestamps: [Int64], read: Bool, timestamp: Int64)
    /// This account deleted the message `target` (author + content timestamp) on every one of its devices.
    case delete(target: InteractionTarget, timestamp: Int64)
    /// This account blocked (or unblocked) `peerAci` — sent only after the server answered 2xx.
    case block(peerAci: String, blocked: Bool, timestamp: Int64)
    /// The account's chat folders: names, order (array order) and membership, as a whole.
    case folders([SyncedFolder], timestamp: Int64)
    /// The account-wide privacy toggles.
    case privacy(SyncedPrivacy, timestamp: Int64)
    /// This account set (or, with `nickname` "", removed) its private nickname for `peerAci` (MSGR-18.5-IOS,
    /// `nicknameSync`). Ordered per peer by `timestamp` alone: only a STRICTLY newer change applies.
    case nickname(peerAci: String, nickname: String, timestamp: Int64)
}

/// One chat folder as the account shares it: its stable id (`folders.id`, a lowercase UUID), its name, and the
/// conversations filed under it — direct chats by peer aci, groups by group id. Order is the array position.
public struct SyncedFolder: Equatable, Sendable, Codable {
    public let id: String
    public let name: String
    public let memberAcis: [String]
    public let memberGroupIds: [String]

    public init(id: String, name: String, memberAcis: [String], memberGroupIds: [String]) {
        self.id = id
        self.name = name
        self.memberAcis = memberAcis
        self.memberGroupIds = memberGroupIds
    }
}

/// The privacy toggles that are ACCOUNT-wide (the same four `msgr-linked-initial-state-v1` carries as settings).
/// App lock, Block screenshots and Always relay calls are this device's own and never travel.
public struct SyncedPrivacy: Equatable, Sendable, Codable {
    public let readReceipts: Bool
    public let typingIndicators: Bool
    public let linkPreviews: Bool
    public let defaultTimerSeconds: Int

    public init(readReceipts: Bool, typingIndicators: Bool, linkPreviews: Bool, defaultTimerSeconds: Int) {
        self.readReceipts = readReceipts
        self.typingIndicators = typingIndicators
        self.linkPreviews = linkPreviews
        self.defaultTimerSeconds = defaultTimerSeconds
    }
}

/// The per-key version store behind the last-writer-wins rule (`account_state_versions`, v16).
///
/// A change `(timestamp, value)` wins over the stored `(t, v)` when `timestamp > t`, or `timestamp == t` and `value`
/// sorts after `v` by UTF-8 bytes — the same answer on every device, whatever order the changes arrive in. The values:
/// a reaction's emoji ("" when removed), a pin "1" / "0" (unpinned), a timer its decimal seconds, a block "1" / "0",
/// the folders / privacy their canonical JSON. An identical change never wins again, so a replay is a no-op. Local
/// writes stamp too, so an older
/// change from another device cannot undo a newer one made here.
enum AccountStateVersions {
    static func reactionKey(messageID: String) -> String {
        "reaction:\(messageID)"
    }

    static func pinKey(messageID: String) -> String {
        "pin:\(messageID)"
    }

    static func timerKey(conversationID: String) -> String {
        "timer:\(conversationID)"
    }

    static func blockKey(aci: String) -> String {
        "block:\(aci.lowercased())"
    }

    /// MSGR-11.263-IOS: orders the own-device group `screenshotPolicy` copies of one group ("1" / "0" values).
    static func groupScreenshotKey(groupID: String) -> String {
        "group-screenshot:\(groupID)"
    }

    static let foldersKey = "folders"
    static let privacyKey = "privacy"

    /// Whether `(timestamp, value)` wins for `key`; when it does it is stored as the key's version.
    @discardableResult
    static func accept(_ db: Database, key: String, timestamp: Int64, value: String) throws -> Bool {
        if let row = try Row.fetchOne(
            db,
            sql: "SELECT timestamp, value FROM account_state_versions WHERE key = ?",
            arguments: [key]
        ) {
            let storedTimestamp: Int64 = row["timestamp"]
            let storedValue: String = row["value"]
            let tieWon = timestamp == storedTimestamp && storedValue.utf8.lexicographicallyPrecedes(value.utf8)
            guard timestamp > storedTimestamp || tieWon else {
                return false
            }
        }
        try db.execute(
            sql: """
            INSERT INTO account_state_versions (key, timestamp, value) VALUES (?, ?, ?)
            ON CONFLICT (key) DO UPDATE SET timestamp = excluded.timestamp, value = excluded.value
            """,
            arguments: [key, timestamp, value]
        )
        return true
    }

    /// The stored version's value for `key`, or nil.
    static func value(_ db: Database, key: String) throws -> String? {
        try String.fetchOne(db, sql: "SELECT value FROM account_state_versions WHERE key = ?", arguments: [key])
    }

    /// MSGR-11.73-IOS: drops the per-message versions (`reaction:<id>`, `pin:<id>`) of `messageIDs`, run in the SAME
    /// transaction that deletes those messages, so a deleted message leaves no version row behind. Two statements of
    /// `messageIDs.count` bound arguments each — never more than the message delete beside it binds.
    ///
    /// Last-writer-wins after a prune: an older replay for a pruned key is accepted into the store again, but its
    /// apply finds no message (the target is gone) and is only recorded, so nothing is invented.
    static func prune(_ db: Database, messageIDs: [String]) throws {
        guard !messageIDs.isEmpty else { return }
        let marks = Array(repeating: "?", count: messageIDs.count).joined(separator: ", ")
        for key in [reactionKey(messageID:), pinKey(messageID:)] {
            try db.execute(
                sql: "DELETE FROM account_state_versions WHERE key IN (\(marks))",
                arguments: StatementArguments(messageIDs.map(key))
            )
        }
    }

    /// MSGR-11.73-IOS: `prune(_:messageIDs:)` for every message of `conversationID`, as one conversation-scoped
    /// subquery with a single bound argument (MSGR-11.32-IOS: a per-id list over a whole chat could pass SQLite's
    /// bound-variable limit). Run BEFORE the messages are deleted, in the same transaction. The conversation's own
    /// `timer:<conversation id>` version stays: the conversation row is never deleted.
    static func prune(_ db: Database, conversationID: String) throws {
        try db.execute(
            sql: """
            DELETE FROM account_state_versions WHERE key IN (
                SELECT 'reaction:' || id FROM messages WHERE conversation_id = ?1
                UNION ALL SELECT 'pin:' || id FROM messages WHERE conversation_id = ?1
            )
            """,
            arguments: [conversationID]
        )
    }

    /// Canonical JSON (sorted keys, no whitespace, `/` unescaped), the value folders / privacy versions compare.
    static func canonical(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return "" }
        return String(bytes: data, encoding: .utf8) ?? ""
    }
}
