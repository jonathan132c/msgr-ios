import GRDB

/// Onboarding completion (MSGR-4.19-IOS): the `preferences.onboarding_complete` column (`v17_onboarding`). Like the
/// username and "Show message text", it has its own read and write, so `write` (the Privacy columns) and
/// `writeUsername` never touch it, and this write touches nothing else.
public extension PreferencesStore {
    /// Whether the post-registration onboarding has finished on this device. Throws `.readFailed` when the database
    /// cannot be read and `.corruptRecord` when the row is missing or the value is not a flag.
    func readOnboardingComplete() throws(MsgrStorageError) -> Bool {
        let row: Row?
        do {
            row = try database.queue.read { db in
                try Row.fetchOne(db, sql: "SELECT onboarding_complete FROM preferences WHERE id = 1")
            }
        } catch {
            throw .readFailed
        }
        guard let row, let isComplete = row["onboarding_complete"] as Bool? else { throw .corruptRecord }
        return isComplete
    }

    /// Stores whether onboarding has finished, leaving every other column as it is. Throws `.writeFailed` on failure
    /// or when the row is missing; the previous value is kept.
    func writeOnboardingComplete(_ isComplete: Bool) throws(MsgrStorageError) {
        do {
            let changed = try database.queue.write { db in
                try db.execute(
                    sql: "UPDATE preferences SET onboarding_complete = ? WHERE id = 1",
                    arguments: [isComplete]
                )
                return db.changesCount
            }
            guard changed == 1 else { throw MsgrStorageError.writeFailed }
        } catch {
            throw .writeFailed
        }
    }
}
