import Foundation
@testable import MsgrAppShell
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-11.17-IOS (review nit on MSGR-4.8-IOS): read receipts and typing indicators are opt-out privacy settings, so
/// while the stored choice cannot be read (the open failed, the row is corrupt) `current()` must answer the RESTRICTIVE
/// fallback — neither is sent — never the fresh-install `.defaults`, which would silently turn both back on.
final class PrivacyPreferencesCacheTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func openDatabase() throws -> MsgrDatabase {
        let root = try XCTUnwrap(directory)
        return try MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
    }

    func testAnUnreadableStoreSendsNeitherReadReceiptsNorTypingIndicators() {
        let cache = PrivacyPreferencesCache(
            database: LaunchDatabase { () throws(MsgrStorageError) -> MsgrDatabase in
                throw MsgrStorageError.couldNotOpenDatabase
            }
        )

        let current = cache.current()

        XCTAssertFalse(current.readReceipts, "an unreadable store turned read receipts on")
        XCTAssertFalse(current.typingIndicators, "an unreadable store turned typing indicators on")
        XCTAssertNil(cache.stored(), "stored() must stay nil on failure (the app lock relies on it)")
    }

    func testACorruptRowFailsClosed() throws {
        let database = try openDatabase()
        try database.queue.write { db in try db.execute(sql: "DELETE FROM preferences") }
        let cache = PrivacyPreferencesCache(database: LaunchDatabase { database })

        let current = cache.current()

        XCTAssertFalse(current.readReceipts, "a corrupt row turned read receipts on")
        XCTAssertFalse(current.typingIndicators, "a corrupt row turned typing indicators on")
        XCTAssertNil(cache.stored())
    }

    func testTheFallbackIsNotCachedSoTheNextReadRetries() throws {
        let database = try openDatabase()
        var stored = PrivacyPreferences.defaults
        stored.numberVisibility = .everyone
        try PreferencesStore(database: database).write(stored)
        let attempts = OpenAttempts()
        let cache = PrivacyPreferencesCache(
            database: LaunchDatabase { () throws(MsgrStorageError) -> MsgrDatabase in
                guard attempts.next() > 1 else { throw MsgrStorageError.keychainUnavailable }
                return database
            }
        )

        XCTAssertEqual(cache.current(), PrivacyPreferencesCache.unreadableFallback)
        XCTAssertEqual(cache.current(), stored, "the fallback was cached instead of retrying the store")
        XCTAssertEqual(attempts.count, 2)
    }

    func testAReadableRowIsObeyed() throws {
        let database = try openDatabase()
        let cache = PrivacyPreferencesCache(database: LaunchDatabase { database })
        XCTAssertEqual(cache.current(), .defaults, "a fresh store's defaults were not obeyed")

        var choice = PrivacyPreferences.defaults
        choice.readReceipts = false
        try cache.save(choice)

        XCTAssertFalse(cache.current().readReceipts)
        XCTAssertTrue(cache.current().typingIndicators)
    }

    /// MSGR-5.3-IOS: the default timer for new chats goes through the same cache into the store, so the next
    /// conversation the store creates starts with it.
    func testTheDefaultTimerIsSavedAndAppliedToNewConversations() throws {
        let database = try openDatabase()
        let cache = PrivacyPreferencesCache(database: LaunchDatabase { database })
        var choice = PrivacyPreferences.defaults
        choice.defaultTimerSeconds = 300

        try cache.save(choice)

        XCTAssertEqual(cache.current().defaultTimerSeconds, 300)
        XCTAssertEqual(try PreferencesStore(database: database).read().defaultTimerSeconds, 300)
        let conversation = try ConversationStore(database: database)
            .openOrCreateDirectConversation(aci: "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f")
        XCTAssertEqual(try MessageStore(database: database).timerSeconds(conversationID: conversation), 300)
    }

    func testTheFallbackOnlyTurnsOffWhatIsSent() {
        var expected = PrivacyPreferences.defaults
        expected.readReceipts = false
        expected.typingIndicators = false
        // MSGR-5.13-IOS: an unreadable store never lets Generate preview fetch.
        expected.linkPreviews = false
        expected.stories = false
        XCTAssertEqual(PrivacyPreferencesCache.unreadableFallback, expected)
    }

    func testStoriesPersistAndUnreadableFallbackHidesTheTab() throws {
        XCTAssertFalse(PrivacyPreferencesCache.unreadableFallback.stories)
        let database = try openDatabase()
        let cache = PrivacyPreferencesCache(database: LaunchDatabase { database })
        XCTAssertTrue(cache.current().stories)
        var choice = cache.current()
        choice.stories = false
        try cache.save(choice)
        let reopenedCache = PrivacyPreferencesCache(database: LaunchDatabase { database })
        XCTAssertFalse(reopenedCache.current().stories)
        XCTAssertFalse(try PreferencesStore(database: database).read().stories)
    }

    /// MSGR-5.13-IOS: "Generate link previews" fails CLOSED like the other opt-out switches; a stored Off is obeyed.
    func testLinkPreviewsFailClosedAndFollowTheStoredChoice() throws {
        let unreadable = PrivacyPreferencesCache(
            database: LaunchDatabase { () throws(MsgrStorageError) -> MsgrDatabase in
                throw MsgrStorageError.couldNotOpenDatabase
            }
        )
        XCTAssertFalse(unreadable.current().linkPreviews, "an unreadable store turned link previews on")

        let database = try openDatabase()
        let cache = PrivacyPreferencesCache(database: LaunchDatabase { database })
        XCTAssertTrue(cache.current().linkPreviews, "the stored default is on")
        var choice = PrivacyPreferences.defaults
        choice.linkPreviews = false
        try cache.save(choice)
        XCTAssertFalse(cache.current().linkPreviews)
        XCTAssertFalse(try PreferencesStore(database: database).read().linkPreviews, "the Off was not stored")
    }

    /// MSGR-20.5-IOS (review nits): the cue gate reads "In-app sounds" at every cue, so after the first read the choice
    /// is answered from memory — no cue (an accepted send, an admitted incoming cue) waits on the shared serial
    /// database queue — and a save updates that memory, so the next cue still follows the switch without a relaunch.
    func testInAppSoundsIsReadFromTheStoreOnceThenFromMemory() throws {
        let database = try openDatabase()
        let cache = PrivacyPreferencesCache(database: LaunchDatabase { database })
        // A write behind the cache's back (only the cache writes in production) shows whether a read went to the store.
        let behindTheCache = PreferencesStore(database: database)

        XCTAssertTrue(try cache.loadInAppSounds(), "a fresh store starts with In-app sounds on")
        try behindTheCache.writeInAppSounds(false)
        XCTAssertTrue(try cache.loadInAppSounds(), "a repeated In-app sounds read went back to the store")

        try cache.saveInAppSounds(false)
        try behindTheCache.writeInAppSounds(true)
        XCTAssertFalse(try cache.loadInAppSounds(), "the read after a save went back to the store")
        try cache.saveInAppSounds(true)
        XCTAssertTrue(try cache.loadInAppSounds(), "a save did not reach the remembered choice")
        XCTAssertTrue(try behindTheCache.readInAppSounds(), "the On was not stored")
    }

    /// An unreadable In-app sounds choice is never remembered: the next read retries the store.
    func testAnUnreadableInAppSoundsChoiceIsNotRemembered() throws {
        let database = try openDatabase()
        let attempts = OpenAttempts()
        let cache = PrivacyPreferencesCache(
            database: LaunchDatabase { () throws(MsgrStorageError) -> MsgrDatabase in
                guard attempts.next() > 1 else { throw MsgrStorageError.keychainUnavailable }
                return database
            }
        )

        XCTAssertThrowsError(try cache.loadInAppSounds())
        XCTAssertTrue(try cache.loadInAppSounds(), "the failure was remembered instead of retrying the store")
    }
}

/// Counts `LaunchDatabase.open` calls; lock-guarded because the closure is `@Sendable`.
private final class OpenAttempts: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    var count: Int {
        lock.withLock { calls }
    }

    func next() -> Int {
        lock.withLock {
            calls += 1
            return calls
        }
    }
}
