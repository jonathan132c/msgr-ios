import Foundation
import GRDB

/// The decrypted peer profile pictures the live chat-list and conversation reads hand out (MSGR-2.15-IOS), keyed by
/// peer aci and the small token those reads select instead of the BLOB: `peer_profiles.profile_version` plus the
/// picture's byte length (SQLite's `length()` reads a BLOB's size without loading its pages). Every emission of a live
/// observation therefore reads the token only, and the bytes are loaded with a separate `SELECT` only when the token
/// changed — once per fetched picture, not once per committed change to conversations or messages.
///
/// Invariants:
/// - One cache per `MsgrDatabase`, so two databases in one process (tests, a UI-test store) never share a picture.
/// - A row without a version token (a profile fetched before `v16_profile_versions`) is never cached: its bytes are
///   read every time, because nothing proves they are unchanged.
/// - `PeerProfileStore.recordFetch` is the only writer of `avatar`, and it writes `profile_version` in the same
///   statement, so a new picture always arrives with a new token.
final class PeerAvatarCache: @unchecked Sendable {
    /// What the live reads select in place of the picture.
    struct Token: Equatable {
        let version: String
        let length: Int
    }

    private let lock = NSLock()
    private var entries: [String: (token: Token, avatar: Data)] = [:]

    /// The cached picture for `aci`, or nil when none is cached at exactly `token`.
    func avatar(aci: String, token: Token) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[aci], entry.token == token else { return nil }
        return entry.avatar
    }

    /// Remembers `avatar` as `aci`'s picture at `token`, replacing any older one.
    func store(_ avatar: Data, aci: String, token: Token) {
        lock.lock()
        defer { lock.unlock() }
        entries[aci] = (token, avatar)
    }

    /// The picture of a row selected with `MessageStore.peerAvatarTokenSQL`: nil without a peer or a picture, the
    /// cached bytes when the token is unchanged, else the BLOB read once (and cached when the row has a version token).
    /// MSGR-6.16-IOS: a group row resolves its group's photo the same way, cached under `group:<id>` (never an aci).
    func resolve(_ db: Database, _ row: Row) throws -> Data? {
        if let group: String = row["group_avatar_group"] {
            return try resolveGroup(db, group: group, row: row)
        }
        guard let aci: String = row["peer_aci"], let length: Int = row["peer_avatar_length"] else { return nil }
        let version: String? = row["peer_profile_version"]
        if let version, let cached = avatar(aci: aci, token: Token(version: version, length: length)) {
            return cached
        }
        let avatar = try Data.fetchOne(db, sql: "SELECT avatar FROM peer_profiles WHERE aci = ?", arguments: [aci])
        if let avatar, let version {
            store(avatar, aci: aci, token: Token(version: version, length: avatar.count))
        }
        return avatar
    }

    /// A group's photo (`group_avatars`): `groups.avatar_loaded_id` is its version token, and `GroupStore.setAvatar`
    /// writes it with the bytes in one transaction, so a new photo always arrives with a new token.
    private func resolveGroup(_ db: Database, group: String, row: Row) throws -> Data? {
        guard let version: String = row["group_avatar_version"], let length: Int = row["group_avatar_length"] else {
            return nil
        }
        let key = "group:\(group)"
        let token = Token(version: version, length: length)
        if let cached = avatar(aci: key, token: token) {
            return cached
        }
        let avatar = try Data.fetchOne(
            db,
            sql: "SELECT avatar FROM group_avatars WHERE group_id = ?",
            arguments: [group]
        )
        if let avatar {
            store(avatar, aci: key, token: Token(version: version, length: avatar.count))
        }
        return avatar
    }
}
