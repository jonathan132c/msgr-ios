import Foundation
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-32.2-IOS: a linked iPad adopts the phone's profile key into `local_profile` (no migration), so the launch's
/// `ensureLocalProfileKey` finds it instead of minting a divergent one; a failed link removes it again.
final class ProfileStoreLinkedTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func store() throws -> ProfileStore {
        try ProfileStore(database: XCTUnwrap(database))
    }

    func testTheAdoptedKeyIsTheOneTheLaunchKeepsUsing() throws {
        let store = try store()
        let phone = Data(repeating: 0x5A, count: 32)

        try store.adoptLinkedProfileKey(phone)

        XCTAssertEqual(try store.localProfileKey(), phone)
        XCTAssertEqual(
            try store.ensureLocalProfileKey { Data(repeating: 0x01, count: 32) },
            phone,
            "the launch never replaces the phone's key with a random one"
        )
    }

    func testAdoptingReplacesAStaleKey() throws {
        let store = try store()
        try store.ensureLocalProfileKey { Data(repeating: 0x01, count: 32) }

        try store.adoptLinkedProfileKey(Data(repeating: 0x5A, count: 32))

        XCTAssertEqual(try store.localProfileKey(), Data(repeating: 0x5A, count: 32))
    }

    func testAKeyOfAnyOtherLengthIsRefusedAndNothingIsWritten() throws {
        let store = try store()
        for length in [0, 31, 33] {
            XCTAssertThrowsError(try store.adoptLinkedProfileKey(Data(count: length))) { error in
                XCTAssertEqual(error as? MsgrStorageError, .couldNotGenerateKey)
            }
        }
        XCTAssertNil(try store.localProfileKey())
    }

    func testRestoringWithNoEarlierKeyRemovesTheAdoptedRow() throws {
        let store = try store()
        let previous = try store.adoptLinkedProfileKey(Data(repeating: 0x5A, count: 32))
        XCTAssertNil(previous, "there was no row before the adoption")

        try store.restoreLinkedProfileKey(previous)

        XCTAssertNil(try store.localProfileKey())
    }

    /// The rollback restores the key the adoption replaced and keeps the rest of the row, never deleting it.
    func testRestoringPutsBackTheReplacedKeyAndKeepsTheRow() throws {
        let store = try store()
        let earlier = Data(repeating: 0x01, count: 32)
        try store.ensureLocalProfileKey { earlier }
        let previous = try store.adoptLinkedProfileKey(Data(repeating: 0x5A, count: 32))
        XCTAssertEqual(previous, earlier)

        try store.restoreLinkedProfileKey(previous)

        XCTAssertEqual(try store.localProfileKey(), earlier)
        XCTAssertNotNil(try store.localProfile(), "the row is restored, not removed")
    }
}
