import Foundation
import GRDB
import MsgrCore
@testable import MsgrStorage
import XCTest

/// MSGR-4.8-IOS: the Privacy preferences round-trip through the encrypted store and survive closing and reopening it.
final class PreferencesStoreTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private let changed = PrivacyPreferences(
        readReceipts: false,
        typingIndicators: false,
        numberVisibility: .myContacts,
        appLock: true,
        blockScreenshots: false,
        alwaysRelayCalls: true,
        registrationLockOn: true,
        findByNumber: .nobody,
        defaultTimerSeconds: 604_800
    )

    func testAWriteReadsBackWhole() throws {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        let store = PreferencesStore(database: database)

        XCTAssertEqual(try store.read(), .defaults)
        try store.write(changed)
        XCTAssertEqual(try store.read(), changed)
        try store.write(.defaults)
        XCTAssertEqual(try store.read(), .defaults)
    }

    func testPreferencesSurviveReopeningTheDatabase() throws {
        let root = try XCTUnwrap(directory)
        let keychain = Fixture.registeredKeychain()
        let first = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: keychain)
        try PreferencesStore(database: first).write(changed)
        try first.close()

        let reopened = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: keychain)
        XCTAssertEqual(try PreferencesStore(database: reopened).read(), changed)
        XCTAssertEqual(
            try reopened.queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM preferences") },
            1,
            "a write added a row instead of replacing the singleton"
        )
    }

    func testAnUnreadableRowIsCorruptNeverGuessed() throws {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        try database.queue.write { db in try db.execute(sql: "DELETE FROM preferences") }

        XCTAssertThrowsError(try PreferencesStore(database: database).read()) { error in
            XCTAssertEqual(error as? MsgrStorageError, .corruptRecord)
        }
    }

    // MARK: - Default timer (MSGR-5.3-IOS)

    /// Red if `default_timer_seconds` is missing from either the INSERT list or the ON CONFLICT SET of the upsert.
    func testTheDefaultTimerRoundTripsThroughTheUpsert() throws {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        let store = PreferencesStore(database: database)
        XCTAssertEqual(try store.read().defaultTimerSeconds, 0, "new chats start with the timer Off")

        var preferences = PrivacyPreferences.defaults
        preferences.defaultTimerSeconds = 300
        try store.write(preferences)
        XCTAssertEqual(try store.read().defaultTimerSeconds, 300)

        preferences.readReceipts = false
        try store.write(preferences)
        XCTAssertEqual(try store.read().defaultTimerSeconds, 300, "an unrelated write kept the timer")

        preferences.defaultTimerSeconds = 0
        try store.write(preferences)
        XCTAssertEqual(try store.read().defaultTimerSeconds, 0)
    }

    func testANegativeStoredTimerIsCorrupt() throws {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        try database.queue.write { db in try db.execute(sql: "UPDATE preferences SET default_timer_seconds = -1") }

        XCTAssertThrowsError(try PreferencesStore(database: database).read()) { error in
            XCTAssertEqual(error as? MsgrStorageError, .corruptRecord)
        }
    }

    // MARK: - Username (MSGR-4.9-IOS)

    func testAUsernameRoundTripsAndSurvivesReopening() throws {
        let rowan = try XCTUnwrap(Username("rowan.42"))
        let root = try XCTUnwrap(directory)
        let keychain = Fixture.registeredKeychain()
        let first = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: keychain)
        let store = PreferencesStore(database: first)
        XCTAssertNil(try store.readUsername(), "a fresh install has no username")

        try store.writeUsername(rowan)
        XCTAssertEqual(try store.readUsername(), rowan)
        try first.close()

        let reopened = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: keychain)
        XCTAssertEqual(try PreferencesStore(database: reopened).readUsername(), rowan)
    }

    func testWritingNilClearsTheUsername() throws {
        let rowan = try XCTUnwrap(Username("rowan.42"))
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        let store = PreferencesStore(database: database)
        try store.writeUsername(rowan)

        try store.writeUsername(nil)

        XCTAssertNil(try store.readUsername())
    }

    /// Red against the old `INSERT OR REPLACE`, which deletes the row and re-inserts it without the username.
    func testSavingPreferencesKeepsTheUsername() throws {
        let rowan = try XCTUnwrap(Username("rowan.42"))
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        let store = PreferencesStore(database: database)
        try store.writeUsername(rowan)

        try store.write(changed)

        XCTAssertEqual(try store.readUsername(), rowan, "a Privacy switch wiped the username")
        XCTAssertEqual(try store.read(), changed)
        try store.writeUsername(nil)
        XCTAssertEqual(try store.read(), changed, "clearing the username touched a preference")
    }

    func testAStoredUsernameTheValidatorRefusesIsCorrupt() throws {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        try database.queue.write { db in try db.execute(sql: "UPDATE preferences SET username = 'ab.42'") }

        XCTAssertThrowsError(try PreferencesStore(database: database).readUsername()) { error in
            XCTAssertEqual(error as? MsgrStorageError, .corruptRecord)
        }
    }

    // MARK: - Who can find me by number (MSGR-2.9-IOS)

    func testFindByNumberIsUnsyncedUntilTheServerConfirmsTheStoredValue() throws {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        let store = PreferencesStore(database: database)
        XCTAssertNil(try store.pendingDiscoverability(), "an installation default is not a choice")
        XCTAssertNil(try store.discoverabilityChoice())
        try store.writeDiscoverabilityChoice(.everyone)
        XCTAssertEqual(try store.pendingDiscoverability(), .everyone)
        XCTAssertTrue(try store.markDiscoverabilitySynced(.everyone))
        XCTAssertNil(try store.pendingDiscoverability())

        var prefs = try store.read()
        prefs.readReceipts = false
        try store.write(prefs)
        XCTAssertNil(try store.pendingDiscoverability(), "another switch must not re-send discoverability")

        prefs.findByNumber = .nobody
        try store.write(prefs)
        XCTAssertEqual(try store.read().findByNumber, .nobody)
        XCTAssertEqual(try store.pendingDiscoverability(), .nobody)
        XCTAssertFalse(try store.markDiscoverabilitySynced(.everyone), "a stale confirmation marked the new value")
        XCTAssertEqual(try store.pendingDiscoverability(), .nobody)
        XCTAssertTrue(try store.markDiscoverabilitySynced(.nobody))
        XCTAssertNil(try store.pendingDiscoverability())
    }

    // MARK: - Show message text (MSGR-4.10-IOS)

    func testShowMessageTextIsOnByDefaultAndSurvivesReopening() throws {
        let root = try XCTUnwrap(directory)
        let keychain = Fixture.registeredKeychain()
        let first = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: keychain)
        let store = PreferencesStore(database: first)
        XCTAssertTrue(try store.readMessagePreviews(), "a fresh install shows message text")

        try store.writeMessagePreviews(false)
        XCTAssertFalse(try store.readMessagePreviews())
        try first.close()

        let reopened = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: keychain)
        XCTAssertFalse(try PreferencesStore(database: reopened).readMessagePreviews(), "the choice was lost on restart")
    }

    /// MSGR-4.33-IOS: a store that never wrote "Show message text" still reads the registered default (ON) after a
    /// relaunch re-runs the migrator — the default lives in the column, not in a value someone had to write.
    func testANeverSetShowMessageTextStaysOnAcrossReopening() throws {
        let root = try XCTUnwrap(directory)
        let keychain = Fixture.registeredKeychain()
        let first = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: keychain)
        try first.close()

        let reopened = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: keychain)
        XCTAssertTrue(try PreferencesStore(database: reopened).readMessagePreviews(), "the relaunch lost the default")
    }

    /// A Privacy screen save carries no "Show message text", so it can never put back a stale one.
    func testShowMessageTextAndThePrivacyPreferencesNeverOverwriteEachOther() throws {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        let store = PreferencesStore(database: database)
        try store.writeMessagePreviews(false)

        try store.write(changed)
        XCTAssertFalse(try store.readMessagePreviews(), "a Privacy save turned previews back on")

        try store.writeMessagePreviews(true)
        XCTAssertEqual(try store.read(), changed, "the switch touched a Privacy preference")
    }

    func testAMissingRowIsNeverReadAsOn() throws {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        try database.queue.write { db in try db.execute(sql: "DELETE FROM preferences") }
        let store = PreferencesStore(database: database)

        XCTAssertThrowsError(try store.readMessagePreviews()) { error in
            XCTAssertEqual(error as? MsgrStorageError, .corruptRecord)
        }
        XCTAssertThrowsError(try store.writeMessagePreviews(true)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .writeFailed)
        }
    }

    func testAPreferencesWriteKeepsTheUsernameAndFindByNumber() throws {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        let store = PreferencesStore(database: database)
        try store.writeUsername(Username("mara.42"))
        try store.write(changed)
        XCTAssertEqual(try store.readUsername()?.value, "mara.42")
        XCTAssertEqual(try store.read().findByNumber, .nobody)
    }

    // MARK: - Onboarding completion (MSGR-4.19-IOS)

    func testOnboardingCompletionStartsOffAndSurvivesReopening() throws {
        let root = try XCTUnwrap(directory)
        let keychain = Fixture.registeredKeychain()
        let first = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: keychain)
        let store = PreferencesStore(database: first)
        XCTAssertFalse(try store.readOnboardingComplete(), "a fresh install is not onboarded")
        try store.writeOnboardingComplete(true)
        try first.close()

        let reopened = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: keychain)
        XCTAssertTrue(try PreferencesStore(database: reopened).readOnboardingComplete(), "completion was not persisted")
    }

    func testOnboardingCompletionIsItsOwnColumnFamily() throws {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        let store = PreferencesStore(database: database)
        try store.writeOnboardingComplete(true)
        try store.writeUsername(Username("mara.42"))
        try store.write(changed)
        try store.writeMessagePreviews(false)
        XCTAssertTrue(try store.readOnboardingComplete(), "another write clobbered the onboarding flag")

        try store.writeOnboardingComplete(false)
        XCTAssertEqual(try store.readUsername()?.value, "mara.42", "the flag write touched the username")
        XCTAssertEqual(try store.read(), changed, "the flag write touched a Privacy preference")
        XCTAssertFalse(try store.readMessagePreviews())
    }

    func testAMissingRowFailsTheOnboardingFlagLoudly() throws {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        try database.queue.write { db in try db.execute(sql: "DELETE FROM preferences") }
        let store = PreferencesStore(database: database)

        XCTAssertThrowsError(try store.readOnboardingComplete()) { error in
            XCTAssertEqual(error as? MsgrStorageError, .corruptRecord)
        }
        XCTAssertThrowsError(try store.writeOnboardingComplete(true)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .writeFailed)
        }
    }
}
