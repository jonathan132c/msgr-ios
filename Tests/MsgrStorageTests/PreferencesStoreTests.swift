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
        registrationLockOn: true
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
}
