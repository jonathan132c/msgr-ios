import Foundation
import GRDB
import MsgrCore

/// Secure-backup setup: the Privacy row's state, selected tier intent and separately confirmed provider (v21).
public struct StoredBackupSetup: Equatable, Sendable {
    public let state: BackupState
    public let tierIntent: BackupTier?
    /// The last provider confirmed by the tier route, independently of a pending selection.
    public let activeTier: BackupTier?

    public init(state: BackupState, tierIntent: BackupTier?, activeTier: BackupTier? = nil) {
        self.state = state
        self.tierIntent = tierIntent
        self.activeTier = activeTier
    }
}

public extension PreferencesStore {
    /// The stored secure-backup state and tier intent. Throws `.readFailed` when the database cannot be read and
    /// `.corruptRecord` when the row is missing or holds an unknown value — a caller treats either as Off, never On.
    func readBackupSetup() throws(MsgrStorageError) -> StoredBackupSetup {
        let row: Row?
        do {
            row = try database.queue.read { db in
                try Row.fetchOne(db, sql: """
                SELECT backup_state, backup_tier_intent, backup_active_tier FROM preferences WHERE id = 1
                """)
            }
        } catch {
            throw .readFailed
        }
        guard let row, let state = (row["backup_state"] as String?).flatMap(BackupState.init(rawValue:)) else {
            throw .corruptRecord
        }
        let storedTier = row["backup_tier_intent"] as String?
        let tier = storedTier.flatMap(BackupTier.init(rawValue:))
        guard storedTier == nil || tier != nil else { throw .corruptRecord }
        let storedActive = row["backup_active_tier"] as String?
        let active = storedActive.flatMap(BackupTier.init(rawValue:))
        guard storedActive == nil || active != nil else { throw .corruptRecord }
        return StoredBackupSetup(state: state, tierIntent: tier, activeTier: active)
    }

    /// Stores the outcome of a completed setup (or MSGR-9.4-IOS's state change), leaving every other column as it is.
    /// Throws `.writeFailed` on failure or when the row is missing; the previous values are kept.
    func writeBackupSetup(_ setup: StoredBackupSetup) throws(MsgrStorageError) {
        do {
            let changed = try database.queue.write { db in
                try db.execute(
                    sql: """
                    UPDATE preferences SET backup_state = ?, backup_tier_intent = ?, backup_active_tier = ? WHERE id = 1
                    """,
                    arguments: [setup.state.rawValue, setup.tierIntent?.rawValue, setup.activeTier?.rawValue]
                )
                return db.changesCount
            }
            guard changed == 1 else { throw MsgrStorageError.writeFailed }
        } catch {
            throw .writeFailed
        }
    }

    /// When the last secure backup finished uploading (ms-epoch, `backup_last_success_at`, v19, MSGR-9.4-IOS), or nil
    /// before the first one. Throws `.readFailed` when the database cannot be read.
    func readBackupLastSuccess() throws(MsgrStorageError) -> Int64? {
        do {
            return try database.queue.read { db in
                try Int64.fetchOne(db, sql: "SELECT backup_last_success_at FROM preferences WHERE id = 1")
            }
        } catch {
            throw .readFailed
        }
    }

    /// Records a completed upload at `timestamp` (ms-epoch): `backup_state` becomes On and `backup_last_success_at`
    /// `timestamp`, in ONE statement. MSGR-9.4-IOS's backup runner calls it ONLY after the object store answered 2xx.
    /// A backup that is Off (turned off, or never set up) is left Off and nothing is written: `.writeFailed`.
    func recordBackupSuccess(at timestamp: Int64) throws(MsgrStorageError) {
        do {
            let changed = try database.queue.write { db in
                try db.execute(
                    sql: """
                    UPDATE preferences SET backup_state = 'on', backup_last_success_at = ?
                    WHERE id = 1 AND backup_state != 'off'
                    """,
                    arguments: [timestamp]
                )
                return db.changesCount
            }
            guard changed == 1 else { throw MsgrStorageError.writeFailed }
        } catch {
            throw .writeFailed
        }
    }
}
