import Foundation
import GRDB
import MsgrCore

/// A peer whose profile should be fetched: their aci (lowercase) and the profile key they shared.
public struct PeerProfileFetch: Equatable, Sendable {
    public let aci: String
    public let profileKey: Data

    public init(aci: String, profileKey: Data) {
        self.aci = aci
        self.profileKey = profileKey
    }
}

/// One successful fetch's decrypted fields, as `PeerProfileStore.recordFetch` stores them.
public struct FetchedProfile: Equatable, Sendable {
    public let name: ProfileName?
    public let about: ProfileAbout?
    /// The decrypted avatar JPEG; nil when the profile has none.
    public let avatar: Data?
    /// The server's opaque `updatedAt` token of the fetched profile (MSGR-2.15-IOS), compared for equality only; nil
    /// when the fetch carried none.
    public let version: String?
    /// Whether the peer's sealed flag opened to exactly `screenshotsAllowed: true` (MSGR-33.7-IOS). False for an
    /// absent, unreadable or false flag alike: the dot shows only for true.
    public let screenshotsAllowed: Bool

    public init(
        name: ProfileName?,
        about: ProfileAbout?,
        avatar: Data?,
        version: String? = nil,
        screenshotsAllowed: Bool = false
    ) {
        self.name = name
        self.about = about
        self.avatar = avatar
        self.version = version
        self.screenshotsAllowed = screenshotsAllowed
    }
}

/// What this device knows about one peer's profile (MSGR-2.9-IOS).
public struct PeerProfile: Equatable, Sendable {
    public let aci: String
    /// The key the peer shared inside an encrypted message; nil until one arrived.
    public let profileKey: Data?
    /// The decrypted name of the last successful fetch.
    public let name: String?
    public let about: String?
    /// The decrypted avatar JPEG of the last successful fetch.
    public let avatar: Data?
    /// The validated username this device used to start the conversation.
    public let username: String?
    /// The address-book name of the contact the user chose in Find contacts (MSGR-2.12-IOS, v16): the last fallback.
    public let contactName: String?
    /// ms-epoch of the last completed fetch (a profile, a 404 or an undecryptable answer).
    public let fetchedAt: Int64?
    /// ms-epoch before which a failed fetch is not retried.
    public let nextFetchAt: Int64?
    /// Consecutive transient failures since the last completed fetch.
    public let fetchAttempts: Int
    /// Whether a fetch is owed (a new or changed key).
    public let needsFetch: Bool
    /// The opaque `updatedAt` token of the last successful fetch (v16, MSGR-2.15-IOS); nil before one carried it.
    public let profileVersion: String?
    /// The private nickname this account gave the peer (MSGR-18.5-IOS, v20); nil when none is set.
    public var nickname: String?
    /// ms-epoch of the last nickname change, a set or a removal (v20); nil before any.
    public var nicknameUpdatedAt: Int64?
    /// Whether the peer's last opened flag was `screenshotsAllowed: true` (v34, MSGR-33.7-IOS); false until one was.
    public var screenshotsAllowed = false

    /// The name every screen shows (`DisplayNameRule`): the nickname, else the profile name, else the username, else
    /// the device contact name, else nil.
    public var displayName: String? {
        DisplayNameRule.resolve(
            nickname: nickname,
            profileName: name,
            username: username,
            deviceContactName: contactName
        )
    }
}

/// Peer profiles over the encrypted database (MSGR-2.9-IOS): the profile keys peers share inside encrypted messages,
/// the decrypted names, about texts and avatars fetched with them, the username a conversation was started with, the
/// address-book name of a contact the user chose in Find contacts (MSGR-2.12-IOS), and the fetch schedule.
///
/// Invariants:
/// - Every read and write goes through the one `MsgrDatabase.queue`; no GRDB type crosses this API. Acis are stored
///   lowercased; anything that is not a UUID is `.invalidAci`.
/// - Every write that can change a peer's display name recomputes the `title` of the direct conversation with that
///   peer IN THE SAME TRANSACTION (`refreshTitle`), so the chat list, the conversation header, the avatar initials and
///   `MessageStore.notificationTitle` — which all read `conversations.title` through live observations — follow
///   without a relaunch and without any reader knowing about profiles. The title is `DisplayNameRule`'s: a nonblank
///   decrypted name, else the known username, else the chosen contact's nonblank address-book name. When none is known
///   the title is left as it is: nothing is invented and a title this store did not set is never cleared.
/// - The contact name is written only for a contact the user chose (`rememberContactName`), stays in this encrypted
///   database, is never uploaded or logged, and a blank one is never stored. (The picker's "Contact on msgr"
///   placeholder never reaches here: a nameless contact carries no `DiscoveredContact.contactName`.)
/// - `learnProfileKey` asks for a fetch (`needs_fetch` = 1) only when the key is new or changed, so a second message
///   carrying the same key never re-fetches. A fetch result is recorded only against the key it was fetched with, so a
///   key that changed meanwhile keeps its fetch owed.
/// - A failure never clears what a previous fetch learned (a transient one keeps the screenshot flag too); only a
///   completed answer replaces it — `recordFetch` stores the opened value, `recordFetchWithoutProfile` clears it.
/// - Nothing here logs; errors are payload-free `MsgrStorageError`s.
public final class PeerProfileStore: Sendable {
    /// A profile key's only valid length.
    public static let keyLength = 32

    private let database: MsgrDatabase

    public init(database: MsgrDatabase) {
        self.database = database
    }

    // MARK: - Writes

    /// Stores `key` as `aci`'s profile key; true when it was new or changed (a fetch is now owed). A key that is not
    /// 32 bytes is refused with `.corruptRecord` and nothing is written.
    @discardableResult
    public func learnProfileKey(aci: String, key: Data) throws(MsgrStorageError) -> Bool {
        let aci = try Self.normalized(aci)
        return try write { db in try Self.learnProfileKey(db, aci: aci, key: key) }
    }

    /// Remembers the validated username this device used to reach `aci` (the local fallback name).
    public func rememberUsername(aci: String, username: Username) throws(MsgrStorageError) {
        let aci = try Self.normalized(aci)
        try write { db in try Self.rememberUsername(db, aci: aci, username: username) }
    }

    /// Remembers the address-book name of the contact the user chose to reach `aci` (MSGR-2.12-IOS: the fallback after
    /// the profile name and the username). A blank name is ignored: nothing is written.
    public func rememberContactName(aci: String, name: String) throws(MsgrStorageError) {
        let aci = try Self.normalized(aci)
        try write { db in try Self.rememberContactName(db, aci: aci, name: name) }
    }

    /// Records a successful fetch made with `key`: the decrypted fields and the profile's version token replace the
    /// previous ones, the fetch is no longer owed and the backoff resets. False (nothing written) when `aci`'s key is
    /// no longer `key`. An avatar write re-emits every live chat-list and conversation observation that shows it.
    @discardableResult
    public func recordFetch(
        aci: String,
        key: Data,
        profile: FetchedProfile,
        now: Int64
    ) throws(MsgrStorageError) -> Bool {
        let aci = try Self.normalized(aci)
        return try write { db in
            try db.execute(
                sql: """
                UPDATE peer_profiles
                SET name = ?, about = ?, avatar = ?, profile_version = ?, fetched_at = ?,
                    next_fetch_at = NULL, fetch_attempts = 0, needs_fetch = 0
                WHERE aci = ? AND profile_key = ?
                """,
                arguments: [
                    profile.name?.value, profile.about?.value, profile.avatar, profile.version, now, aci, key,
                ]
            )
            guard db.changesCount == 1 else { return false }
            try Self.refreshScreenshotFlag(db, aci: aci, key: key, allowed: profile.screenshotsAllowed)
            try Self.refreshTitle(db, aci: aci)
            return true
        }
    }

    /// Records a completed fetch that yielded no usable profile (404 or an answer `key` does not open): the fetch is no
    /// longer owed, so it is not retried hot, and whatever an earlier fetch learned (or the username) stays the name.
    /// The screenshot flag is the one exception (MSGR-33.7-IOS): a completed answer with nothing this key opens leaves
    /// nothing to open a `true` from, so the flag is cleared — a warning never outlives the profile that carried it.
    /// False when `aci`'s key is no longer `key`.
    @discardableResult
    public func recordFetchWithoutProfile(aci: String, key: Data, now: Int64) throws(MsgrStorageError) -> Bool {
        let aci = try Self.normalized(aci)
        return try write { db in
            try db.execute(
                sql: """
                UPDATE peer_profiles
                SET fetched_at = ?, next_fetch_at = NULL, fetch_attempts = 0, needs_fetch = 0
                WHERE aci = ? AND profile_key = ?
                """,
                arguments: [now, aci, key]
            )
            guard db.changesCount == 1 else { return false }
            try Self.refreshScreenshotFlag(db, aci: aci, key: key, allowed: false)
            return true
        }
    }

    /// Records a transient fetch failure: the fetch stays owed, `fetch_attempts` grows, and it is not retried before
    /// `retryAt` (ms-epoch). Returns the new attempt count.
    @discardableResult
    public func recordFetchFailure(aci: String, retryAt: Int64) throws(MsgrStorageError) -> Int {
        let aci = try Self.normalized(aci)
        return try write { db in
            try db.execute(
                sql: """
                UPDATE peer_profiles SET fetch_attempts = fetch_attempts + 1, next_fetch_at = ?, needs_fetch = 1
                WHERE aci = ?
                """,
                arguments: [retryAt, aci]
            )
            return try Int.fetchOne(db, sql: "SELECT fetch_attempts FROM peer_profiles WHERE aci = ?", arguments: [aci])
                ?? 0
        }
    }

    // MARK: - Reads

    /// Every owed fetch whose backoff has passed at `now` (ms-epoch), oldest key first. A peer without a key is never
    /// listed: there is nothing to decrypt with.
    public func pendingFetches(now: Int64) throws(MsgrStorageError) -> [PeerProfileFetch] {
        try fetches(
            sql: """
            SELECT aci, profile_key FROM peer_profiles
            WHERE needs_fetch = 1 AND profile_key IS NOT NULL AND (next_fetch_at IS NULL OR next_fetch_at <= ?)
            ORDER BY rowid
            """,
            arguments: [now]
        )
    }

    /// Every peer with a key whose last completed fetch is older than `cutoff` (ms-epoch), or that never completed one
    /// and is not backing off: what a periodic refresh re-fetches so a profile edit reaches this device.
    public func staleProfiles(olderThan cutoff: Int64, now: Int64) throws(MsgrStorageError) -> [PeerProfileFetch] {
        try fetches(
            sql: """
            SELECT aci, profile_key FROM peer_profiles
            WHERE profile_key IS NOT NULL AND (fetched_at IS NULL OR fetched_at < ?)
                AND (next_fetch_at IS NULL OR next_fetch_at <= ?)
            ORDER BY rowid
            """,
            arguments: [cutoff, now]
        )
    }

    /// What is known about `aci`, or nil when nothing is.
    public func profile(aci: String) throws(MsgrStorageError) -> PeerProfile? {
        let aci = try Self.normalized(aci)
        return try read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM peer_profiles WHERE aci = ?", arguments: [aci])
            else { return nil }
            return PeerProfile(
                aci: row["aci"],
                profileKey: row["profile_key"],
                name: row["name"],
                about: row["about"],
                avatar: row["avatar"],
                username: row["username"],
                contactName: row["contact_name"],
                fetchedAt: row["fetched_at"],
                nextFetchAt: row["next_fetch_at"],
                fetchAttempts: row["fetch_attempts"],
                needsFetch: row["needs_fetch"],
                profileVersion: row["profile_version"],
                nickname: row["nickname"],
                nicknameUpdatedAt: row["nickname_updated_at"],
                screenshotsAllowed: row["screenshots_allowed"]
            )
        }
    }

    /// The peer of the direct conversation `conversationID`, lowercased; nil when it is not a direct conversation.
    public func peerAci(conversationID: String) throws(MsgrStorageError) -> String? {
        try read { db in
            try String.fetchOne(
                db,
                sql: "SELECT recipient_aci FROM conversations WHERE id = ? AND kind = 'direct'",
                arguments: [conversationID]
            )
        }
    }

    // MARK: - In-transaction helpers (MessageStore, ConversationStore)

    /// `learnProfileKey` inside a transaction someone else opened (`MessageStore.apply`, so the key is learned with
    /// the message that carried it or not at all). `aci` is already lowercased.
    static func learnProfileKey(_ db: Database, aci: String, key: Data) throws -> Bool {
        guard key.count == keyLength else { throw MsgrStorageError.corruptRecord }
        let current = try Row.fetchOne(db, sql: "SELECT profile_key FROM peer_profiles WHERE aci = ?", arguments: [aci])
        if let current {
            let stored: Data? = current["profile_key"]
            guard stored != key else { return false }
            try db.execute(
                sql: """
                UPDATE peer_profiles SET profile_key = ?, needs_fetch = 1, next_fetch_at = NULL, fetch_attempts = 0
                WHERE aci = ?
                """,
                arguments: [key, aci]
            )
        } else {
            try db.execute(
                sql: "INSERT INTO peer_profiles (aci, profile_key, needs_fetch) VALUES (?, ?, 1)",
                arguments: [aci, key]
            )
        }
        return true
    }

    /// `rememberUsername` inside an open transaction; refreshes the title. `aci` is already lowercased.
    static func rememberUsername(_ db: Database, aci: String, username: Username) throws {
        try db.execute(
            sql: """
            INSERT INTO peer_profiles (aci, username) VALUES (?, ?)
            ON CONFLICT (aci) DO UPDATE SET username = excluded.username
            """,
            arguments: [aci, username.value]
        )
        try refreshTitle(db, aci: aci)
    }

    /// `rememberContactName` inside an open transaction; refreshes the title (which stays the profile name or username
    /// when either is known). A blank `name` writes nothing. `aci` is already lowercased.
    static func rememberContactName(_ db: Database, aci: String, name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try db.execute(
            sql: """
            INSERT INTO peer_profiles (aci, contact_name) VALUES (?, ?)
            ON CONFLICT (aci) DO UPDATE SET contact_name = excluded.contact_name
            """,
            arguments: [aci, trimmed]
        )
        try refreshTitle(db, aci: aci)
    }

    /// Sets the direct conversation with `aci` to the peer's display name (`DisplayNameRule`: profile name, username,
    /// contact name). With no trusted name known the title is left untouched; an unchanged title is not rewritten (no
    /// spurious observation emission).
    static func refreshTitle(_ db: Database, aci: String) throws {
        guard let title = try displayName(db, aci: aci) else { return }
        try db.execute(
            sql: """
            UPDATE conversations SET title = ?
            WHERE kind = 'direct' AND recipient_aci = ? AND title IS NOT ?
            """,
            arguments: [title, aci, title]
        )
    }

    /// `aci`'s `DisplayNameRule` name (nickname, profile name, username, chosen contact's name), or nil. `aci` is
    /// lowercased.
    static func displayName(_ db: Database, aci: String) throws -> String? {
        guard let row = try Row.fetchOne(
            db,
            sql: "SELECT nickname, name, username, contact_name FROM peer_profiles WHERE aci = ?",
            arguments: [aci]
        ) else { return nil }
        return DisplayNameRule.resolve(
            nickname: row["nickname"],
            profileName: row["name"],
            username: row["username"],
            deviceContactName: row["contact_name"]
        )
    }

    static func normalized(_ aci: String) throws(MsgrStorageError) -> String {
        guard let uuid = UUID(uuidString: aci.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw .invalidAci
        }
        return uuid.uuidString.lowercased()
    }

    // MARK: - Private

    private func fetches(sql: String, arguments: StatementArguments) throws(MsgrStorageError) -> [PeerProfileFetch] {
        try read { db in
            try Row.fetchAll(db, sql: sql, arguments: arguments).compactMap { row in
                guard let key: Data = row["profile_key"] else { return nil }
                return PeerProfileFetch(aci: row["aci"], profileKey: key)
            }
        }
    }

    func read<T>(_ body: (Database) throws -> T) throws(MsgrStorageError) -> T {
        do {
            return try database.queue.read(body)
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .readFailed
        }
    }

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
