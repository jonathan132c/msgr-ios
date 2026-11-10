import Foundation
import GRDB
import MsgrCore

/// Private contact nicknames (MSGR-18.5-IOS): the name only this account sees for a peer, in `peer_profiles.nickname`
/// (v20) with the time of its last change, keyed by the peer's aci.
///
/// Invariants:
/// - A nickname is a valid `ContactNickname` (trimmed, 1–32 grapheme clusters) or nothing (NULL, never "").
/// - Every change — local or synced, set or removal — retitles the direct conversation with the peer IN THE SAME
///   TRANSACTION (`DisplayNameRule`: the nickname first), so the chat list, the conversation header, the contact
///   profile and the notification titles follow without a relaunch. A removal falls back to the profile name, the
///   username or the contact name; with none known the nickname title is cleared (the screens read "Unknown"), never
///   left behind.
/// - Per peer, a change applies only when its timestamp is STRICTLY newer than the stored `nickname_updated_at`: an
///   equal or older one is ignored whatever its value (the `nicknameSync` rule — deliberately NOT
///   `AccountStateVersions`' equal-timestamp tie-break). A local change is stamped strictly newer than the stored one.
/// - A LOCAL change is queued once in `account_state_outbox` (kind `'nickname'`, the newest superseding an unsent
///   older one) in the same transaction; a change applied FROM another own device is never queued, so it is never
///   echoed. A newer synced change also discards a superseded local publication for that peer, since the outbox reads
///   the current stored value at send time. The nickname never travels anywhere else: it is not part of any export
///   (`ExportableTitle`).
/// - Nothing here logs; errors are payload-free `MsgrStorageError`s.
public extension PeerProfileStore {
    /// Sets (or, with nil, removes) the nickname of the direct conversation `conversationID`'s peer, stamped at `now`
    /// (ms-epoch) or just after the stored change when that is later, and queues it for this account's other devices.
    /// Returns the stored change's timestamp. `.conversationNotFound` when the conversation is not a direct one.
    @discardableResult
    func setNickname(
        conversationID: String,
        nickname: ContactNickname?,
        now: Int64
    ) throws(MsgrStorageError) -> Int64 {
        try write { db in
            guard let aci = try String.fetchOne(
                db,
                sql: "SELECT recipient_aci FROM conversations WHERE id = ? AND kind = 'direct'",
                arguments: [conversationID]
            ) else { throw MsgrStorageError.conversationNotFound }
            return try Self.setLocalNickname(db, aci: aci, nickname: nickname, now: now)
        }
    }

    /// `setNickname(conversationID:…)` by the peer's aci (a peer this device may not hold a chat with yet).
    @discardableResult
    func setNickname(aci: String, nickname: ContactNickname?, now: Int64) throws(MsgrStorageError) -> Int64 {
        let aci = try Self.normalized(aci)
        return try write { db in try Self.setLocalNickname(db, aci: aci, nickname: nickname, now: now) }
    }

    // MARK: - In-transaction helpers

    /// A local change: stamped strictly newer than the stored one, stored, retitled and queued. `aci` is lowercased.
    internal static func setLocalNickname(
        _ db: Database,
        aci: String,
        nickname: ContactNickname?,
        now: Int64
    ) throws -> Int64 {
        let stored = try Int64.fetchOne(
            db,
            sql: "SELECT nickname_updated_at FROM peer_profiles WHERE aci = ?",
            arguments: [aci]
        )
        // A remote timestamp is an Int64. Refuse an exhausted clock rather than overflowing while the user saves
        // or removes a nickname; the transaction remains unchanged and the sheet can report a payload-free failure.
        guard stored != Int64.max else { throw MsgrStorageError.writeFailed }
        let timestamp = stored.map { max(now, $0 + 1) } ?? now
        try storeNickname(db, aci: aci, nickname: nickname?.value, timestamp: timestamp)
        try AccountStateStore.queueNickname(db, peerAci: aci, now: now)
        return timestamp
    }

    /// A change another device of this account made (`nicknameSync`): applied only when `timestamp` is strictly newer
    /// than the stored change for `aci`; `nickname` "" removes. Never queued. True when it applied.
    internal static func applySyncedNickname(
        _ db: Database,
        aci: String,
        nickname: String,
        timestamp: Int64
    ) throws -> Bool {
        let value: String?
        if nickname.isEmpty {
            value = nil
        } else {
            guard let valid = ContactNickname(nickname) else { return false }
            value = valid.value
        }
        if let stored = try Int64.fetchOne(
            db,
            sql: "SELECT nickname_updated_at FROM peer_profiles WHERE aci = ?",
            arguments: [aci]
        ), timestamp <= stored {
            return false
        }
        try storeNickname(db, aci: aci, nickname: value, timestamp: timestamp)
        // The outbox reads the current nickname, rather than a frozen local value. A local publication left behind
        // here would send this incoming change back to the account's other devices. Only this peer's superseded
        // entry is removed; ignored incoming changes return above and preserve the newer local publication.
        try db.execute(
            sql: "DELETE FROM account_state_outbox WHERE kind = 'nickname' AND target_author_aci = ?",
            arguments: [aci]
        )
        return true
    }

    /// The current nickname of `aci` ("" when removed) and its change's timestamp, for a publication; nil when no
    /// change was ever recorded.
    internal static func nicknameChange(_ db: Database, aci: String) throws -> (nickname: String, timestamp: Int64)? {
        guard let row = try Row.fetchOne(
            db,
            sql: "SELECT nickname, nickname_updated_at FROM peer_profiles WHERE aci = ?",
            arguments: [aci]
        ), let timestamp: Int64 = row["nickname_updated_at"] else { return nil }
        let nickname: String? = row["nickname"]
        return (nickname ?? "", timestamp)
    }

    /// Writes the nickname (nil: removed) and its timestamp, then retitles the direct conversation with `aci`.
    private static func storeNickname(_ db: Database, aci: String, nickname: String?, timestamp: Int64) throws {
        let previous = try String.fetchOne(
            db,
            sql: "SELECT nickname FROM peer_profiles WHERE aci = ?",
            arguments: [aci]
        )
        try db.execute(
            sql: """
            INSERT INTO peer_profiles (aci, nickname, nickname_updated_at) VALUES (?, ?, ?)
            ON CONFLICT (aci) DO UPDATE SET nickname = excluded.nickname,
                nickname_updated_at = excluded.nickname_updated_at
            """,
            arguments: [aci, nickname, timestamp]
        )
        if try displayName(db, aci: aci) != nil {
            try refreshTitle(db, aci: aci)
        } else if let previous {
            // Nothing else is known: the removed nickname must not stay the title.
            try db.execute(
                sql: """
                UPDATE conversations SET title = NULL WHERE kind = 'direct' AND recipient_aci = ? AND title = ?
                """,
                arguments: [aci, previous]
            )
        }
    }
}
