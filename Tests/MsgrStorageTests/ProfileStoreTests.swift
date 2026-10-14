import Foundation
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-2.9-IOS: the account's own profile — one key, ever, and an upload flag only the matching confirmation clears.
final class ProfileStoreTests: XCTestCase {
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

    func testTheKeyIsCreatedOnceFromTheRandomSourceAndThenOnlyReadBack() throws {
        let store = try store()
        XCTAssertNil(try store.localProfileKey())
        XCTAssertNil(try store.localProfile())
        let key = try store.ensureLocalProfileKey()
        XCTAssertEqual(key.count, 32)
        XCTAssertNotEqual(key, Data(count: 32))
        XCTAssertEqual(try store.ensureLocalProfileKey(), key)
        XCTAssertEqual(try store.localProfileKey(), key)
        XCTAssertNotEqual(try ProfileStore.randomKey(), try ProfileStore.randomKey())
    }

    func testAFailingOrWrongLengthGeneratorStoresNothing() throws {
        let store = try store()
        XCTAssertThrowsError(try store.ensureLocalProfileKey { throw MsgrStorageError.couldNotGenerateKey }) {
            XCTAssertEqual($0 as? MsgrStorageError, .couldNotGenerateKey)
        }
        XCTAssertThrowsError(try store.ensureLocalProfileKey { Data(count: 16) })
        XCTAssertNil(try store.localProfileKey())
    }

    func testASaveIsOwedUntilItsOwnUploadIsConfirmed() throws {
        let store = try store()
        try store.ensureLocalProfileKey()
        try store.saveLocalProfile(
            name: ProfileName("Mara"),
            about: XCTUnwrap(ProfileAbout("hi")),
            avatar: nil,
            now: 10
        )
        var profile = try XCTUnwrap(try store.localProfile())
        XCTAssertEqual(profile.name, "Mara")
        XCTAssertEqual(profile.about, "hi")
        XCTAssertTrue(profile.needsUpload)

        try store.saveLocalProfile(name: ProfileName("Mara L"), about: .empty, avatar: nil, now: 20)
        XCTAssertFalse(try store.markUploaded(savedAt: 10, avatarKey: nil), "an older upload confirmed a newer save")
        XCTAssertTrue(try XCTUnwrap(try store.localProfile()).needsUpload)
        XCTAssertTrue(try store.markUploaded(savedAt: 20, avatarKey: nil))
        profile = try XCTUnwrap(try store.localProfile())
        XCTAssertFalse(profile.needsUpload)
        XCTAssertEqual(profile.name, "Mara L")
    }

    func testAChangedAvatarDropsTheOldObjectKeyButAnUnchangedOneKeepsIt() throws {
        let store = try store()
        try store.ensureLocalProfileKey()
        try store.saveLocalProfile(name: nil, about: .empty, avatar: Data([1, 2, 3]), now: 1)
        try store.markUploaded(savedAt: 1, avatarKey: "avatars/a/key1")
        try store.saveLocalProfile(name: ProfileName("New name"), about: .empty, avatar: Data([1, 2, 3]), now: 2)
        XCTAssertEqual(try store.localProfile()?.avatarKey, "avatars/a/key1")
        try store.saveLocalProfile(name: nil, about: .empty, avatar: Data([9]), now: 3)
        XCTAssertNil(try store.localProfile()?.avatarKey)
    }

    func testSavingBeforeTheKeyExistsFails() throws {
        XCTAssertThrowsError(try store().saveLocalProfile(name: nil, about: .empty, avatar: nil, now: 1)) {
            XCTAssertEqual($0 as? MsgrStorageError, .writeFailed)
        }
    }
}
