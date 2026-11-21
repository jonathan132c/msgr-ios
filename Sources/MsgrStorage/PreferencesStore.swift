import Foundation
import GRDB
import MsgrCore

/// The Privacy screen's preferences over the encrypted database (MSGR-4.8-IOS): the one `preferences` row
/// `v7_preferences` created, plus the account's confirmed username (`v8_username`, MSGR-4.9-IOS) and the new-chat
/// disappearing-message timer (`v9_disappearing`, MSGR-5.3-IOS).
///
/// Invariants:
/// - Every read and write goes through the one `MsgrDatabase.queue`; no GRDB type crosses this API.
/// - There is exactly one row (`id = 1`); `write` updates every preference column in one statement, so a reader never
///   sees half an update. It is an upsert of those columns only (never `INSERT OR REPLACE`, which deletes and
///   re-inserts the row), so saving a Privacy switch never clears the username.
/// - The username is written only by `writeUsername` and read back through `Username`; a stored value `Username`
///   refuses is `.corruptRecord`, never shown.
/// - A row that does not hold what its columns promise (an unknown visibility) is `.corruptRecord`, never guessed.
/// - The registration lock is stored only as the server's last confirmed on/off; no PIN is representable here.
/// - "Who can find me by number" (`find_by_number`, v9, MSGR-2.9-IOS) is stored with whether the server confirmed it
///   (`discoverability_synced`): a `write` that changes it clears the flag in the same statement, and only
///   `markDiscoverabilitySynced` for the value the server confirmed sets it again, so a change is re-sent until the
///   server has it.
/// - "Show message text" (`message_previews`, v12, MSGR-4.10-IOS) is written only by `writeMessagePreviews`, like the
///   username, so `write` never touches it.
/// - Secure-backup setup (`backup_tier_intent`, `backup_state`, v13, MSGR-9.3-IOS) is written only by
///   `writeBackupSetup` (PreferencesStore+Backups), so `write` never touches it.
/// - "Generate link previews" (`link_previews`, v14, MSGR-5.13-IOS) is a Privacy switch: `read` / `write` carry it as
///   `PrivacyPreferences.linkPreviews`; a missing or mistyped value is `.corruptRecord` (callers then fall back OFF).
/// - Onboarding completion (`onboarding_complete`, v17, MSGR-4.19-IOS) is written only by `writeOnboardingComplete`
///   (PreferencesStore+Onboarding), so `write` and `writeUsername` never touch it.
/// - Stories (`stories`, v21) defaults on. Saving Off clears rows in the same write transaction that closes receipt;
///   associated files are removed only after that transaction commits.
/// - "In-app sounds" (`in_app_sounds`, v21, MSGR-20.5-IOS) is written only by `writeInAppSounds`, like "Show message
///   text", so `write` never touches it; a missing or mistyped value is `.corruptRecord` (callers then stay silent).
/// - Nothing here logs; errors are payload-free `MsgrStorageError`s.
public final class PreferencesStore: Sendable {
    let database: MsgrDatabase
    private let attachmentFiles: any AttachmentFileRemoving

    public init(database: MsgrDatabase, attachmentFiles: any AttachmentFileRemoving = NoAttachmentFiles()) {
        self.database = database
        self.attachmentFiles = attachmentFiles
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
              let registrationLockOn = row["registration_lock"] as Bool?,
              let findByNumber = (row["find_by_number"] as String?).flatMap(FindByNumber.init(rawValue:)),
              let defaultTimerSeconds = row["default_timer_seconds"] as Int?,
              defaultTimerSeconds >= 0,
              let linkPreviews = row["link_previews"] as Bool?,
              let stories = row["stories"] as Bool?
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
            registrationLockOn: registrationLockOn,
            findByNumber: findByNumber,
            defaultTimerSeconds: defaultTimerSeconds,
            linkPreviews: linkPreviews,
            stories: stories
        )
    }

    /// Replaces the stored preferences with `preferences` in one transaction, leaving the username as it is. Throws
    /// `.writeFailed` on failure; the previous row is kept.
    public func write(_ preferences: PrivacyPreferences) throws(MsgrStorageError) {
        do {
            let removed = try database.queue.write { db in
                try db.execute(
                    sql: """
                    INSERT INTO preferences (
                        id, read_receipts, typing_indicators, number_visibility, app_lock, block_screenshots,
                        always_relay_calls, registration_lock, find_by_number, default_timer_seconds, link_previews,
                        stories
                    )
                    VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        read_receipts = excluded.read_receipts,
                        typing_indicators = excluded.typing_indicators,
                        number_visibility = excluded.number_visibility,
                        app_lock = excluded.app_lock,
                        block_screenshots = excluded.block_screenshots,
                        always_relay_calls = excluded.always_relay_calls,
                        registration_lock = excluded.registration_lock,
                        discoverability_chosen = CASE
                            WHEN find_by_number = excluded.find_by_number THEN discoverability_chosen ELSE 1
                        END,
                        discoverability_synced = CASE
                            WHEN find_by_number = excluded.find_by_number THEN discoverability_synced ELSE 0
                        END,
                        find_by_number = excluded.find_by_number,
                        default_timer_seconds = excluded.default_timer_seconds,
                        link_previews = excluded.link_previews,
                        stories = excluded.stories
                    """,
                    arguments: [
                        preferences.readReceipts,
                        preferences.typingIndicators,
                        preferences.numberVisibility.rawValue,
                        preferences.appLock,
                        preferences.blockScreenshots,
                        preferences.alwaysRelayCalls,
                        preferences.registrationLockOn,
                        preferences.findByNumber.rawValue,
                        DisappearingTimer.normalized(preferences.defaultTimerSeconds),
                        preferences.linkPreviews,
                        preferences.stories,
                    ]
                )
                // MSGR-11.166-IOS review nit, declined here: turning Stories off clears the stories while the caller
                // (`PrivacySettingsModel.update`, on the main actor) waits on this write. The clear stays INSIDE the
                // one transaction that flips `stories`, so no story can land between the flip and the clear
                // (StoryPrivacyRaceTests), and the file deletes already run after commit, outside it. Moving the save
                // off the main actor means making `update`'s synchronous save-or-revert (`.couldNotSave`) async for
                // every Privacy switch — a behaviour change beyond this fast-follow. A later ticket should give it
                // the off-main, in-order shape `DraftStoreQueue` uses.
                return preferences.stories ? [] : try StoryStore.clear(db)
            }
            attachmentFiles.removeAttachmentFiles(messageID: "story", fileIDs: removed)
        } catch {
            throw .writeFailed
        }
    }

    /// The account's confirmed username, or nil when it has none. Throws `.readFailed` when the database cannot be
    /// read and `.corruptRecord` when the row is missing or holds a value `Username` refuses.
    public func readUsername() throws(MsgrStorageError) -> Username? {
        let row: Row?
        do {
            row = try database.queue.read { db in
                try Row.fetchOne(db, sql: "SELECT username FROM preferences WHERE id = 1")
            }
        } catch {
            throw .readFailed
        }
        guard let row else { throw .corruptRecord }
        guard let stored = row["username"] as String? else { return nil }
        guard let username = Username(stored), username.value == stored else { throw .corruptRecord }
        return username
    }

    /// Stores the account's confirmed username (nil clears it), leaving every preference as it is. Throws
    /// `.writeFailed` on failure or when the row is missing; the previous value is kept.
    public func writeUsername(_ username: Username?) throws(MsgrStorageError) {
        do {
            let changed = try database.queue.write { db in
                try db.execute(sql: "UPDATE preferences SET username = ? WHERE id = 1", arguments: [username?.value])
                return db.changesCount
            }
            guard changed == 1 else { throw MsgrStorageError.writeFailed }
        } catch {
            throw .writeFailed
        }
    }

    /// Whether a new-message notification may show the message's text ("Show message text", MSGR-4.10-IOS; the
    /// `message_previews` column, v12, on by default). Throws `.readFailed` when the database cannot be read and
    /// `.corruptRecord` when the row is missing — a caller must treat either as OFF, never as the default.
    public func readMessagePreviews() throws(MsgrStorageError) -> Bool {
        let row: Row?
        do {
            row = try database.queue.read { db in
                try Row.fetchOne(db, sql: "SELECT message_previews FROM preferences WHERE id = 1")
            }
        } catch {
            throw .readFailed
        }
        guard let row, let isOn = row["message_previews"] as Bool? else { throw .corruptRecord }
        return isOn
    }

    /// Stores "Show message text", leaving every other column as it is (the Notifications screen owns it, so a Privacy
    /// screen `write` of its own columns can never put back a stale value). Throws `.writeFailed` on failure or when
    /// the row is missing; the previous value is kept.
    public func writeMessagePreviews(_ isOn: Bool) throws(MsgrStorageError) {
        do {
            let changed = try database.queue.write { db in
                try db.execute(sql: "UPDATE preferences SET message_previews = ? WHERE id = 1", arguments: [isOn])
                return db.changesCount
            }
            guard changed == 1 else { throw MsgrStorageError.writeFailed }
        } catch {
            throw .writeFailed
        }
    }

    /// Whether the in-app message cues play while the app is open ("In-app sounds", MSGR-20.5-IOS; the `in_app_sounds`
    /// column, v21, on by default). Throws `.readFailed` when the database cannot be read and `.corruptRecord` when
    /// the row is missing or the value mistyped — a caller must treat either as OFF (silent), never as the default.
    public func readInAppSounds() throws(MsgrStorageError) -> Bool {
        let row: Row?
        do {
            row = try database.queue.read { db in
                try Row.fetchOne(db, sql: "SELECT in_app_sounds FROM preferences WHERE id = 1")
            }
        } catch {
            throw .readFailed
        }
        guard let row, let isOn = row["in_app_sounds"] as Bool? else { throw .corruptRecord }
        return isOn
    }

    /// Stores "In-app sounds", leaving every other column as it is (a Privacy screen `write` of its own columns can
    /// never put back a stale value). Throws `.writeFailed` on failure or when the row is missing; the previous value
    /// is kept.
    public func writeInAppSounds(_ isOn: Bool) throws(MsgrStorageError) {
        do {
            let changed = try database.queue.write { db in
                try db.execute(sql: "UPDATE preferences SET in_app_sounds = ? WHERE id = 1", arguments: [isOn])
                return db.changesCount
            }
            guard changed == 1 else { throw MsgrStorageError.writeFailed }
        } catch {
            throw .writeFailed
        }
    }

    /// Nil means this device has no confirmed or explicit choice. It must not infer the remote account's state.
    public func discoverabilityChoice() throws(MsgrStorageError) -> FindByNumber? {
        do {
            return try database.queue.read { db in
                guard let row = try Row.fetchOne(db, sql: "SELECT * FROM preferences WHERE id = 1"),
                      let chosen = row["discoverability_chosen"] as Bool?,
                      let value = (row["find_by_number"] as String?).flatMap(FindByNumber.init(rawValue:))
                else { throw MsgrStorageError.corruptRecord }
                return chosen ? value : nil
            }
        } catch { throw .readFailed }
    }

    /// An explicit picker action, including Everyone when the installation default already reads Everyone.
    public func writeDiscoverabilityChoice(_ value: FindByNumber) throws(MsgrStorageError) {
        do {
            try database.queue.write { db in
                try db.execute(sql: """
                UPDATE preferences SET discoverability_synced = CASE
                    WHEN discoverability_chosen = 1 AND find_by_number = ? THEN discoverability_synced ELSE 0 END,
                    discoverability_chosen = 1, find_by_number = ? WHERE id = 1
                """, arguments: [value.rawValue, value.rawValue])
                guard db.changesCount == 1 else { throw MsgrStorageError.writeFailed }
            }
        } catch { throw .writeFailed }
    }

    /// The stored "Who can find me by number" when the server has not confirmed it yet, else nil.
    public func pendingDiscoverability() throws(MsgrStorageError) -> FindByNumber? {
        let row: Row?
        do {
            row = try database.queue.read { db in
                try Row.fetchOne(
                    db,
                    sql: """
                    SELECT find_by_number, discoverability_synced, discoverability_chosen
                    FROM preferences WHERE id = 1
                    """
                )
            }
        } catch {
            throw .readFailed
        }
        guard let row,
              let value = (row["find_by_number"] as String?).flatMap(FindByNumber.init(rawValue:)),
              let chosen = row["discoverability_chosen"] as Bool?,
              let synced = row["discoverability_synced"] as Bool?
        else { throw .corruptRecord }
        return chosen && !synced ? value : nil
    }

    /// The server answered 2xx to `PUT /accounts/discoverability` for `value`: marks it synced. False (nothing
    /// written) when the stored value changed meanwhile, so the newer choice is still sent.
    @discardableResult
    public func markDiscoverabilitySynced(_ value: FindByNumber) throws(MsgrStorageError) -> Bool {
        do {
            return try database.queue.write { db in
                try db.execute(
                    sql: """
                    UPDATE preferences SET discoverability_synced = 1
                    WHERE id = 1 AND discoverability_chosen = 1 AND find_by_number = ?
                    """,
                    arguments: [value.rawValue]
                )
                return db.changesCount == 1
            }
        } catch {
            throw .writeFailed
        }
    }
}
