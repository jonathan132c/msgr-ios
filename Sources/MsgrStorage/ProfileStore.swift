import Foundation
import GRDB
import MsgrCore
import Security

/// This account's own profile as stored (MSGR-2.9-IOS).
public struct LocalProfile: Equatable, Sendable {
    /// The 32-byte key that encrypts the profile; shared with peers only inside encrypted messages.
    public let profileKey: Data
    public let name: String?
    public let about: String?
    /// The avatar JPEG as the user last chose it (plaintext, inside the encrypted database).
    public let avatar: Data?
    /// The server's object key for the uploaded encrypted avatar; nil until uploaded (or with no avatar).
    public let avatarKey: String?
    /// True while the latest save has not been confirmed by the server.
    public let needsUpload: Bool
    /// ms-epoch of the latest save; `markUploaded` names it so an older upload never confirms a newer save.
    public let updatedAt: Int64?
}

/// The account's own profile over the encrypted database (MSGR-2.9-IOS): its one profile key and the name, about text
/// and avatar the user saved, with the upload state.
///
/// Invariants:
/// - There is at most one `local_profile` row (`id = 1`) and so one profile key. `ensureLocalProfileKey` creates it
///   with `INSERT OR IGNORE` of 32 bytes from `SecRandomCopyBytes` in one write transaction and returns the PERSISTED
///   key: a second call (every registered launch calls it, so a build-8 upgrade gets its key on its first launch) never
///   replaces it, and two racing calls agree. The key never leaves the database except inside encrypted content
///   documents (`MessageSender`) and as the key `ProfileCipher` seals with.
/// - A save sets `needs_upload` = 1; only `markUploaded` for that same save clears it, so a failed upload is retried.
///   A changed avatar clears the stored `avatarKey` (the old upload no longer matches).
/// - No phone number is representable here.
/// - Nothing here logs; errors are payload-free `MsgrStorageError`s.
public final class ProfileStore: Sendable {
    /// Produces a fresh 32-byte profile key; throwing means the random source failed.
    public typealias KeyGenerator = @Sendable () throws -> Data

    private let database: MsgrDatabase

    public init(database: MsgrDatabase) {
        self.database = database
    }

    /// 32 bytes from `SecRandomCopyBytes`.
    public static let randomKey: KeyGenerator = {
        var bytes = Data(count: PeerProfileStore.keyLength)
        let status = bytes.withUnsafeMutableBytes { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return errSecAllocate }
            return SecRandomCopyBytes(kSecRandomDefault, PeerProfileStore.keyLength, base)
        }
        guard status == errSecSuccess else { throw MsgrStorageError.couldNotGenerateKey }
        return bytes
    }

    /// The account's profile key, created (once, ever) when there is none. Throws `.couldNotGenerateKey` when the
    /// generator fails or returns anything but 32 bytes (nothing is stored), `.writeFailed` otherwise.
    @discardableResult
    public func ensureLocalProfileKey(
        generate: KeyGenerator = ProfileStore.randomKey
    ) throws(MsgrStorageError) -> Data {
        try write { db in
            if let existing = try Data.fetchOne(db, sql: "SELECT profile_key FROM local_profile WHERE id = 1") {
                return existing
            }
            let key: Data
            do {
                key = try generate()
            } catch {
                throw MsgrStorageError.couldNotGenerateKey
            }
            guard key.count == PeerProfileStore.keyLength else { throw MsgrStorageError.couldNotGenerateKey }
            try db.execute(sql: "INSERT OR IGNORE INTO local_profile (id, profile_key) VALUES (1, ?)", arguments: [key])
            guard let stored = try Data.fetchOne(db, sql: "SELECT profile_key FROM local_profile WHERE id = 1") else {
                throw MsgrStorageError.writeFailed
            }
            return stored
        }
    }

    /// A linked device adopts the phone's profile key (MSGR-32.2-IOS): `key` (exactly 32 bytes, else
    /// `.couldNotGenerateKey` and nothing written) becomes `local_profile.profile_key`, inserted or replacing a stale
    /// one, so `ensureLocalProfileKey` later finds it and never mints a divergent key. Written only after the server
    /// accepted the link and before the credential commit. Returns the key it replaced (nil when there was no row), the
    /// value `restoreLinkedProfileKey` rolls back to.
    @discardableResult
    public func adoptLinkedProfileKey(_ key: Data) throws(MsgrStorageError) -> Data? {
        guard key.count == PeerProfileStore.keyLength else { throw .couldNotGenerateKey }
        return try write { db in
            let previous = try Data.fetchOne(db, sql: "SELECT profile_key FROM local_profile WHERE id = 1")
            try db.execute(
                sql: """
                INSERT INTO local_profile (id, profile_key) VALUES (1, ?)
                ON CONFLICT(id) DO UPDATE SET profile_key = excluded.profile_key
                """,
                arguments: [key]
            )
            return previous
        }
    }

    /// Rolls back `adoptLinkedProfileKey` when the linked credential could not be committed (MSGR-32.2-IOS):
    /// `previous` (what `adoptLinkedProfileKey` returned) is put back over the adopted key and the rest of the row is
    /// kept; with no previous key the row the adoption inserted is removed. Throws: a failed rollback is never silent.
    public func restoreLinkedProfileKey(_ previous: Data?) throws(MsgrStorageError) {
        try write { db in
            if let previous {
                try db.execute(sql: "UPDATE local_profile SET profile_key = ? WHERE id = 1", arguments: [previous])
            } else {
                try db.execute(sql: "DELETE FROM local_profile WHERE id = 1")
            }
        }
    }

    /// The account's profile key, or nil before `ensureLocalProfileKey` ran.
    public func localProfileKey() throws(MsgrStorageError) -> Data? {
        try read { db in try Data.fetchOne(db, sql: "SELECT profile_key FROM local_profile WHERE id = 1") }
    }

    /// The stored profile, or nil before `ensureLocalProfileKey` ran.
    public func localProfile() throws(MsgrStorageError) -> LocalProfile? {
        try read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM local_profile WHERE id = 1") else { return nil }
            return LocalProfile(
                profileKey: row["profile_key"],
                name: row["name"],
                about: row["about"],
                avatar: row["avatar"],
                avatarKey: row["avatar_key"],
                needsUpload: row["needs_upload"],
                updatedAt: row["updated_at"]
            )
        }
    }

    /// Stores the user's profile edit and marks it for upload. Throws `.writeFailed` when there is no profile row yet
    /// (`ensureLocalProfileKey` creates it) or the write fails; the previous profile is kept.
    public func saveLocalProfile(
        name: ProfileName?,
        about: ProfileAbout,
        avatar: Data?,
        now: Int64
    ) throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: """
                UPDATE local_profile
                SET avatar_key = CASE WHEN avatar IS ? THEN avatar_key ELSE NULL END,
                    name = ?, about = ?, avatar = ?, needs_upload = 1, updated_at = ?
                WHERE id = 1
                """,
                arguments: [avatar, name?.value, about.value, avatar, now]
            )
            guard db.changesCount == 1 else { throw MsgrStorageError.writeFailed }
        }
    }

    /// The server confirmed the save stamped `savedAt` (and, with an avatar, stored it as `avatarKey`): clears
    /// `needs_upload`. False when a newer save happened meanwhile (it stays owed).
    @discardableResult
    public func markUploaded(savedAt: Int64, avatarKey: String?) throws(MsgrStorageError) -> Bool {
        try write { db in
            try db.execute(
                sql: "UPDATE local_profile SET needs_upload = 0, avatar_key = ? WHERE id = 1 AND updated_at = ?",
                arguments: [avatarKey, savedAt]
            )
            return db.changesCount == 1
        }
    }

    private func read<T>(_ body: (Database) throws -> T) throws(MsgrStorageError) -> T {
        do {
            return try database.queue.read(body)
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .readFailed
        }
    }

    private func write<T>(_ body: (Database) throws -> T) throws(MsgrStorageError) -> T {
        do {
            return try database.queue.write(body)
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .writeFailed
        }
    }
}
