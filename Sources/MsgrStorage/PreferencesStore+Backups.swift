import Foundation
import GRDB
import MsgrCore

/// What secure-backup setup stored on this device (MSGR-9.3-IOS, the v13 columns): the state the Privacy row reports
/// and the tier the user picked (nil until a setup completed).
public struct StoredBackupSetup: Equatable, Sendable {
    public let state: BackupState
    public let tierIntent: BackupTier?

    public init(state: BackupState, tierIntent: BackupTier?) {
        self.state = state
        self.tierIntent = tierIntent
    }
}

public extension PreferencesStore {
    /// The stored secure-backup state and tier intent. Throws `.readFailed` when the database cannot be read and
    /// `.corruptRecord` when the row is missing or holds an unknown value — a caller treats either as Off, never On.
    func readBackupSetup() throws(MsgrStorageError) -> StoredBackupSetup {
        let row: Row?
        do {
            row = try database.queue.read { db in
                try Row.fetchOne(db, sql: "SELECT backup_state, backup_tier_intent FROM preferences WHERE id = 1")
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
        return StoredBackupSetup(state: state, tierIntent: tier)
    }

    /// Stores the outcome of a completed setup (or MSGR-9.4-IOS's state change), leaving every other column as it is.
    /// Throws `.writeFailed` on failure or when the row is missing; the previous values are kept.
    func writeBackupSetup(_ setup: StoredBackupSetup) throws(MsgrStorageError) {
        do {
            let changed = try database.queue.write { db in
                try db.execute(
                    sql: "UPDATE preferences SET backup_state = ?, backup_tier_intent = ? WHERE id = 1",
                    arguments: [setup.state.rawValue, setup.tierIntent?.rawValue]
                )
                return db.changesCount
            }
            guard changed == 1 else { throw MsgrStorageError.writeFailed }
        } catch {
            throw .writeFailed
        }
    }
}
