import Foundation
import GRDB
import MsgrCore

/// The Privacy screen's preferences over the encrypted database (MSGR-4.8-IOS): the one `preferences` row
/// `v7_preferences` created.
///
/// Invariants:
/// - Every read and write goes through the one `MsgrDatabase.queue`; no GRDB type crosses this API.
/// - There is exactly one row (`id = 1`); `write` replaces it whole, so a reader never sees half an update.
/// - A row that does not hold what its columns promise (an unknown visibility) is `.corruptRecord`, never guessed.
/// - The registration lock is stored only as the server's last confirmed on/off; no PIN is representable here.
/// - Nothing here logs; errors are payload-free `MsgrStorageError`s.
public final class PreferencesStore: Sendable {
    private let database: MsgrDatabase

    public init(database: MsgrDatabase) {
        self.database = database
    }

    /// The stored preferences. Throws `.readFailed` when the database cannot be read and `.corruptRecord` when the row
    /// is missing or holds an unknown value.
    public func read() throws(MsgrStorageError) -> PrivacyPreferences {
        let row: Row?
        do {
            row = try database.queue.read { db in
                try Row.fetchOne(db, sql: "SELECT * FROM preferences WHERE id = 1")
            }
        } catch {
            throw .readFailed
        }
        guard let row,
              let visibility = (row["number_visibility"] as String?).flatMap(NumberVisibility.init(rawValue:)),
              let readReceipts = row["read_receipts"] as Bool?,
              let typingIndicators = row["typing_indicators"] as Bool?,
              let appLock = row["app_lock"] as Bool?,
              let blockScreenshots = row["block_screenshots"] as Bool?,
              let alwaysRelayCalls = row["always_relay_calls"] as Bool?,
              let registrationLockOn = row["registration_lock"] as Bool?
        else {
            throw .corruptRecord
        }
        return PrivacyPreferences(
            readReceipts: readReceipts,
            typingIndicators: typingIndicators,
            numberVisibility: visibility,
            appLock: appLock,
            blockScreenshots: blockScreenshots,
            alwaysRelayCalls: alwaysRelayCalls,
            registrationLockOn: registrationLockOn
        )
    }

    /// Replaces the stored preferences with `preferences` in one transaction. Throws `.writeFailed` on failure; the
    /// previous row is kept.
    public func write(_ preferences: PrivacyPreferences) throws(MsgrStorageError) {
        do {
            try database.queue.write { db in
                try db.execute(
                    sql: """
                    INSERT OR REPLACE INTO preferences (
                        id, read_receipts, typing_indicators, number_visibility, app_lock, block_screenshots,
                        always_relay_calls, registration_lock
                    )
                    VALUES (1, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        preferences.readReceipts,
                        preferences.typingIndicators,
                        preferences.numberVisibility.rawValue,
                        preferences.appLock,
                        preferences.blockScreenshots,
                        preferences.alwaysRelayCalls,
                        preferences.registrationLockOn,
                    ]
                )
            }
        } catch {
            throw .writeFailed
        }
    }
}
